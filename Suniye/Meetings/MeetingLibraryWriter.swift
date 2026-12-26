import Foundation
import NaturalLanguage

/// A finished meeting that Ask your meetings may read, as it was when the
/// user asked.
struct MeetingLibraryMeeting: Equatable, Sendable {
    let id: UUID
    let title: String
    let startedAt: Date
    let speakerLabels: MeetingSpeakerLabels?
    /// The names of the event's attendees who are not the user. An attendee
    /// whose name is an email address has none.
    let attendees: [String]
    /// The lowercased company names of the attendees' addresses, without
    /// the user's own companies.
    let companies: Set<String>

    /// `me`: the user's email addresses, lowercased.
    init(_ record: MeetingRecord, me: Set<String>) {
        id = record.id
        title = record.title
        startedAt = record.startedAt
        speakerLabels = record.speakerLabels
        let attendees = record.event?.attendees ?? []
        let others = attendees.filter { !MeetingPeople.isMe($0, me: me) }
        self.attendees = others.map(\.name).filter { !$0.contains("@") }
        let own = Set((attendees.filter { MeetingPeople.isMe($0, me: me) }.compactMap(\.email) + me).compactMap { MeetingPeople.company(ofAddress: $0)?.name.lowercased() })
        companies = Set(others.compactMap(\.email).compactMap { MeetingPeople.company(ofAddress: $0)?.name.lowercased() }).subtracting(own)
    }

    /// The lowercased words of `text`. A hyphen or an apostrophe inside a
    /// word keeps it one word: "Anne-Marie" is "anne-marie". A possessive
    /// "'s" goes: "Dana's" is "dana".
    static func words(in text: String) -> [String] {
        text.lowercased()
            .split { !$0.isLetter && !$0.isNumber && $0 != "-" && $0 != "'" && $0 != "’" }
            .map { $0.replacing(/['’]s$/, with: "").trimmingCharacters(in: CharacterSet(charactersIn: "-'’")) }
            .filter { !$0.isEmpty }
    }
}

/// The checked answer of Ask your meetings, the meetings that the model
/// read in the order of their numbers, and each line that it read as
/// "Speaker: text" by its ID.
struct MeetingLibraryResult: Sendable {
    let result: MeetingAnswerResult
    let numbered: [UUID]
    var lines: [UUID: String] = [:]

    var read: Set<UUID> {
        Set(numbered)
    }
}

/// Answers a question across the finished meetings. Code keeps the meetings
/// that the question names by time or person, and puts the meetings whose
/// title it names first. The model reads their saved summaries, newest
/// first, and the lines that share the question's terms or its search
/// words, with the lines around them. Each cite names its meeting by its
/// number in the prompt.
actor MeetingLibraryWriter {
    /// Lines before and after a found line that the model also reads.
    static let linesBefore = 2
    static let linesAfter = 3
    /// The request holds at most this many tokens, also when the context
    /// holds more: the eval answered as well from this much.
    static let maximumRequestTokens = 9_000
    /// Summaries fill at most this share of the room for meetings; the
    /// found lines get the rest.
    static let summaryShare = 0.6
    /// Each summary that the loop reads costs a token count, so a library of
    /// hundreds of meetings reads only this many.
    static let summaryReads = 30

    private let model: MeetingSummaryModel
    private let index: MeetingIndex
    private let store: MeetingStore

    init(model: MeetingSummaryModel, index: MeetingIndex, store: MeetingStore) {
        self.model = model
        self.index = index
        self.store = store
    }

    /// The Ask reads the index once its write `indexWrite` has ended.
    /// `namesAttendees` false: the prompt holds no attendee names, for a
    /// hosted model. `selected` gets the meetings that the model will read,
    /// before the model reads them; false stops the Ask.
    func answer(
        _ request: MeetingAskRequest,
        meetings: [MeetingLibraryMeeting],
        indexWrite: Int,
        now: Date,
        calendar: Calendar = .current,
        namesAttendees: Bool,
        selected: @Sendable (Set<UUID>) async -> Bool
    ) async throws -> MeetingLibraryResult {
        do {
            return try await write(request, meetings: meetings, indexWrite: indexWrite, now: now, calendar: calendar, namesAttendees: namesAttendees, selected: selected)
        } catch let MeetingSummaryError.failed(failure) {
            throw MeetingAnswerError.failed(failure)
        } catch is MeetingIndex.SearchError {
            throw MeetingAnswerError.searchFailed
        }
    }

    private func write(
        _ request: MeetingAskRequest,
        meetings: [MeetingLibraryMeeting],
        indexWrite: Int,
        now: Date,
        calendar: Calendar,
        namesAttendees: Bool,
        selected: @Sendable (Set<UUID>) async -> Bool
    ) async throws -> MeetingLibraryResult {
        await index.wait(through: indexWrite)
        try Task.checkCancellation()
        let prompt = MeetingLibraryPrompt(request: request, now: now, calendar: calendar, namesAttendees: namesAttendees)
        let context = MeetingSummaryWriter.budget(context: await model.contextTokens(), output: MeetingAnswerWriter.answerOutputTokens)
        let budget = min(context, Self.maximumRequestTokens)
        let required = try await model.tokens(in: prompt.request([]).text)
        guard required <= budget else { throw MeetingAnswerError.questionTooLong }

        let tagger = MeetingTerms.tagger()
        let dates = MeetingDateWords(in: prompt.searchText, now: now, calendar: calendar)
        let question = dates?.removed(from: prompt.searchText) ?? prompt.searchText
        let scope = MeetingQuestionScope(question: prompt.searchText, meetings: meetings, dates: dates, tagger: tagger)
        var asking: Asking?
        func searching() async throws -> Asking {
            if let asking { return asking }
            let modelWords = try await MeetingAnswerWriter.searchWords(for: prompt.searchText, model: model).joined(separator: " ")
            let searchWords = dates?.removed(from: modelWords) ?? modelWords
            let relevance = MeetingQuestionScope.namesNoSubject(question, tagger: tagger) ? nil : MeetingAnswerRelevance(question: question, searchWords: searchWords, tagger: tagger)
            let made = Asking(prompt: prompt, question: question, searchWords: searchWords, relevance: relevance, tagger: tagger, budget: budget, required: required)
            asking = made
            return made
        }

        var first: MeetingLibraryResult?
        var summariesBesideLines = false
        for attempt in Self.attempts(for: scope) {
            let result: MeetingLibraryResult?
            switch attempt {
            case let .page(meeting):
                result = try await answerAsOnPage(meeting, question: prompt.searchText, namesAttendees: namesAttendees, selected: selected)
            case let .summariesAndLines(scoped):
                (result, summariesBesideLines) = try await answerFromSummariesAndLines(scoped, of: meetings.count, asking: try await searching(), selected: selected)
            case let .lines(scoped, onlyAfterSummaries):
                guard !onlyAfterSummaries || summariesBesideLines else { continue }
                result = try await answerFromLines(scoped, asking: try await searching(), read: first?.read ?? [], selected: selected)
            }
            guard let result else { continue }
            guard result.result.sentences.isEmpty else { return result }
            first = first ?? result
        }
        if let first {
            return first
        }
        guard await selected([]) else { throw CancellationError() }
        AppLogger.shared.log(.info, "meeting library ask found nothing meetings=\(meetings.count) scope=\(scope.meetings.count)")
        return MeetingLibraryResult(result: MeetingAnswerResult(sentences: [], unreadableTimes: 0), numbered: [])
    }

    /// One request of an Ask, and its check.
    private enum Attempt {
        /// The request of the meeting's page.
        case page(MeetingLibraryMeeting)
        /// The saved summaries of the meetings beside their found lines.
        case summariesAndLines([MeetingLibraryMeeting])
        /// The found lines of the meetings alone. `onlyAfterSummaries`: only
        /// when the request before held summaries beside found lines.
        case lines([MeetingLibraryMeeting], onlyAfterSummaries: Bool)
    }

    /// In their order; the Ask shows the first answer that keeps a sentence,
    /// else the first answer. The page of the meeting answers better than
    /// the parts of it that a library request has room for. With summaries
    /// beside the lines, a small model can say that the meetings do not
    /// answer a fact that a line holds. A question about a person can have
    /// its answer in a meeting without that person.
    private static func attempts(for scope: MeetingQuestionScope) -> [Attempt] {
        let first: Attempt = if let meeting = scope.meetings.first, scope.meetings.count == 1 { .page(meeting) } else { .summariesAndLines(scope.meetings) }
        if let unnamed = scope.unnamed {
            return [first, .lines(unnamed, onlyAfterSummaries: false)]
        }
        if case .summariesAndLines = first {
            return [first, .lines(scope.meetings, onlyAfterSummaries: true)]
        }
        return [first]
    }

    /// The request of the saved summaries of `meetings` with their found
    /// lines, as many as fit. Nil when nothing fits. `count`: of the
    /// meetings of the library, for the log. `summariesBesideLines`: the
    /// request held both.
    private func answerFromSummariesAndLines(
        _ meetings: [MeetingLibraryMeeting],
        of count: Int,
        asking: Asking,
        selected: @Sendable (Set<UUID>) async -> Bool
    ) async throws -> (result: MeetingLibraryResult?, summariesBesideLines: Bool) {
        let prompt = asking.prompt
        let room = asking.budget - asking.required
        var summaries: [MeetingLibraryPrompt.Group] = []
        var used = 0
        var summariesRead = 0
        for meeting in meetings where summariesRead < Self.summaryReads {
            try Task.checkCancellation()
            let text: String
            do {
                guard let saved = try await store.savedSummary(of: meeting.id), !saved.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                text = saved
                summariesRead += 1
            } catch {
                AppLogger.shared.log(.error, "meeting library ask skips an unreadable summary: \(error.localizedDescription)")
                continue
            }
            let group = MeetingLibraryPrompt.Group(meeting: meeting, summary: text, lines: [])
            let cost = try await model.tokens(in: prompt.summaryBlock(group, number: summaries.count + 1))
            guard Double(used + cost) <= Double(room) * Self.summaryShare else { continue }
            summaries.append(group)
            used += cost
        }

        var windows: [[MeetingIndexLine]] = []
        do {
            let ranked = try await search(meetings, asking: asking)
            if !ranked.isEmpty {
                let used = try await model.tokens(in: prompt.request(summaries).text) - asking.required
                windows = try await fit(ranked, room: room - used)
            }
        } catch is MeetingIndex.SearchError where !summaries.isEmpty {
            AppLogger.shared.log(.error, "meeting library ask search failed, summaries only")
        }

        let found = !windows.isEmpty
        var groups = Self.groups(summaries, windows: windows, meetings: meetings)
        while try await model.tokens(in: prompt.request(groups).text) > asking.budget {
            if !windows.isEmpty {
                windows.removeLast()
            } else if !summaries.isEmpty {
                summaries.removeLast()
            } else {
                break
            }
            groups = Self.groups(summaries, windows: windows, meetings: meetings)
        }
        if groups.isEmpty, found { throw MeetingAnswerError.meetingTooLong }
        let summariesBesideLines = groups.contains { $0.summary != nil } && groups.contains { !$0.lines.isEmpty }
        guard !groups.isEmpty else { return (nil, summariesBesideLines) }
        guard await selected(Set(groups.map(\.meeting.id))) else { throw CancellationError() }
        let result = try await answer(from: groups, asking: asking)
        AppLogger.shared.log(.info, "meeting library ask answered meetings=\(groups.count) of=\(count) scope=\(meetings.count) summaries=\(summaries.count) windows=\(windows.count) kept=\(result.result.answer.sentences.count)")
        return (result, summariesBesideLines)
    }

    /// What finds the lines of a question and checks a reply about them.
    private struct Asking {
        let prompt: MeetingLibraryPrompt
        /// Without its time words.
        let question: String
        let searchWords: String
        let relevance: MeetingAnswerRelevance?
        let tagger: NLTagger
        let budget: Int
        /// The tokens of the request with no meeting.
        let required: Int
    }

    /// The Ask of the page of `meeting`, with its whole transcript when it
    /// fits, its notes and its facts, and the page's check.
    private func answerAsOnPage(
        _ meeting: MeetingLibraryMeeting,
        question: String,
        namesAttendees: Bool,
        selected: @Sendable (Set<UUID>) async -> Bool
    ) async throws -> MeetingLibraryResult {
        guard let record = await store.record(meeting.id) else {
            guard await selected([]) else { throw CancellationError() }
            return MeetingLibraryResult(result: MeetingAnswerResult(sentences: [], unreadableTimes: 0), numbered: [])
        }
        let notes: String
        do {
            notes = try await store.savedNotes(of: meeting.id)
        } catch {
            AppLogger.shared.log(.error, "meeting library ask reads no notes: \(error.localizedDescription)")
            notes = ""
        }
        let segments: [MeetingSegment]
        do {
            segments = MeetingTranscript.final(try await store.savedSegments(of: meeting.id), of: record)
        } catch {
            AppLogger.shared.log(.error, "meeting library ask reads no transcript: \(error.localizedDescription)")
            throw MeetingAnswerError.searchFailed
        }
        let input = MeetingAskInput(segments: segments, record: record, notes: notes).shown(namesAttendees: namesAttendees)
        guard await selected([meeting.id]) else { throw CancellationError() }
        let result = try await MeetingAnswerWriter(model: model).answer(question, from: input)
        AppLogger.shared.log(.info, "meeting library ask answered as on the page lines=\(input.lines.count) kept=\(result.answer.sentences.count)")
        return MeetingLibraryResult(
            result: result,
            numbered: [meeting.id],
            lines: Dictionary(input.lines.map { ($0.id, $0.spoken) }, uniquingKeysWith: { first, _ in first })
        )
    }

    private func search(_ meetings: [MeetingLibraryMeeting], asking: Asking) async throws -> [MeetingIndexLine] {
        let places = Dictionary(uniqueKeysWithValues: meetings.enumerated().map { ($0.element.id, $0.offset) })
        let candidates = try await index.candidates(
            question: MeetingTerms.terms(in: asking.question, tagger: asking.tagger),
            searchWords: MeetingTerms.terms(in: asking.searchWords, tagger: asking.tagger),
            in: places
        )
        return Self.rank(candidates.found, places: places)
    }

    private func answer(from groups: [MeetingLibraryPrompt.Group], asking: Asking) async throws -> MeetingLibraryResult {
        let reply = try await model.reply(to: asking.prompt.request(groups))
        let result = try MeetingLibraryCheck(groups: groups, prompt: asking.prompt, relevance: asking.relevance, tagger: asking.tagger).result(of: reply)
        return MeetingLibraryResult(
            result: result,
            numbered: groups.map(\.meeting.id),
            lines: Dictionary(groups.flatMap(\.askLines).map { ($0.id, $0.spoken) }, uniquingKeysWith: { first, _ in first })
        )
    }

    /// The found lines of `meetings` alone. Nil when none fits.
    private func answerFromLines(
        _ meetings: [MeetingLibraryMeeting],
        asking: Asking,
        read: Set<UUID>,
        selected: @Sendable (Set<UUID>) async -> Bool
    ) async throws -> MeetingLibraryResult? {
        try Task.checkCancellation()
        let ranked: [MeetingIndexLine]
        do {
            ranked = try await search(meetings, asking: asking)
        } catch is MeetingIndex.SearchError {
            AppLogger.shared.log(.error, "meeting library ask search of all meetings failed")
            return nil
        }
        let lines = try await linesOnly(ranked, prompt: asking.prompt, room: asking.budget - asking.required, budget: asking.budget, meetings: meetings)
        guard !lines.isEmpty else { return nil }
        guard await selected(read.union(lines.map(\.meeting.id))) else { throw CancellationError() }
        let again = try await answer(from: lines, asking: asking)
        AppLogger.shared.log(.info, "meeting library ask asked the lines alone meetings=\(lines.count) kept=\(again.result.answer.sentences.count)")
        return again
    }

    /// The found lines that score at least `MeetingLineSearch.cutoff` of the
    /// best one, best first: by score, then the meeting's place in the
    /// scope, then the earlier line.
    private static func rank(_ found: [MeetingIndex.Candidates.Found], places: [UUID: Int]) -> [MeetingIndexLine] {
        let best = found.map(\.score).max() ?? 0
        return found
            .filter { $0.score >= MeetingLineSearch.cutoff * best }
            .sorted {
                if $0.score != $1.score { return $0.score > $1.score }
                let first = places[$0.line.meetingID] ?? Int.max
                let second = places[$1.line.meetingID] ?? Int.max
                if first != second { return first < second }
                return $0.line.position < $1.line.position
            }
            .map(\.line)
    }

    /// The found lines alone, at most `MeetingAnswerWriter.maximumFoundTokens`
    /// of them: the request of the second try.
    private func linesOnly(_ ranked: [MeetingIndexLine], prompt: MeetingLibraryPrompt, room: Int, budget: Int, meetings: [MeetingLibraryMeeting]) async throws -> [MeetingLibraryPrompt.Group] {
        var windows = try await fit(ranked, room: min(MeetingAnswerWriter.maximumFoundTokens, room))
        while !windows.isEmpty {
            let groups = Self.groups([], windows: windows, meetings: meetings)
            if try await model.tokens(in: prompt.request(groups).text) <= budget {
                return groups
            }
            windows.removeLast()
        }
        return []
    }

    /// Each ranked line with the lines around it, best first, while the
    /// estimate fits `room`.
    private func fit(_ ranked: [MeetingIndexLine], room: Int) async throws -> [[MeetingIndexLine]] {
        let sample = ranked.map(\.text).joined(separator: "\n")
        let tokensPerCharacter = Double(try await model.tokens(in: sample)) / Double(max(1, sample.count))
        let windows = try await index.windows(around: ranked, before: Self.linesBefore, after: Self.linesAfter)
        return MeetingLineSearch.fit(windows, room: room) { Int((Double($0.text.count + 12) * tokensPerCharacter).rounded(.up)) }
    }

    /// The summaries in their order, then the meetings of the windows that
    /// have no summary, in the order of the windows. Each group gets the
    /// lines of its windows in transcript order.
    private static func groups(_ summaries: [MeetingLibraryPrompt.Group], windows: [[MeetingIndexLine]], meetings: [MeetingLibraryMeeting]) -> [MeetingLibraryPrompt.Group] {
        let byID = Dictionary(uniqueKeysWithValues: meetings.map { ($0.id, $0) })
        var groups = summaries
        var grouped = Set(summaries.map(\.meeting.id))
        var lines: [UUID: Set<MeetingIndexLine>] = [:]
        for line in windows.joined() {
            if let meeting = byID[line.meetingID], grouped.insert(meeting.id).inserted {
                groups.append(MeetingLibraryPrompt.Group(meeting: meeting, summary: nil, lines: []))
            }
            lines[line.meetingID, default: []].insert(line)
        }
        return groups.map { group in
            MeetingLibraryPrompt.Group(meeting: group.meeting, summary: group.summary, lines: (lines[group.meeting.id] ?? []).sorted { $0.position < $1.position })
        }
    }
}

/// The meetings that a question of Ask your meetings is about, in the order
/// that the prompt reads them.
struct MeetingQuestionScope {
    let meetings: [MeetingLibraryMeeting]
    /// `meetings` before the filter by the people and companies that the
    /// question names, in the same order; nil when it names none.
    let unnamed: [MeetingLibraryMeeting]?

    /// `meetings`, only those with a start in the time of `dates` when the
    /// time limits them; then those with an attendee whose first or last
    /// name the question holds, or a company whose words it holds, when
    /// there is one.
    /// The meetings whose title terms are at least half in the question come
    /// first, then the meetings in the time of `dates`, then the others;
    /// newest first in each.
    init(question: String, meetings: [MeetingLibraryMeeting], dates: MeetingDateWords?, tagger: NLTagger) {
        var scope = meetings.sorted { $0.startedAt > $1.startedAt }
        if let dates, Self.limits(question, to: dates, tagger: tagger) {
            scope = scope.filter { dates.holds($0.startedAt) }
        }
        let words = Set(MeetingLibraryMeeting.words(in: question)).subtracting(MeetingTerms.plainWords(in: question, tagger: tagger))
        let named = scope.filter { meeting in
            meeting.attendees.contains { name in
                let parts = MeetingLibraryMeeting.words(in: name)
                return [parts.first, parts.last].compactMap { $0 }.contains(where: words.contains)
            } || meeting.companies.contains { company in
                let parts = MeetingLibraryMeeting.words(in: company)
                return !parts.isEmpty && words.isSuperset(of: parts)
            }
        }
        let asked = MeetingTerms.terms(in: question, tagger: tagger)
        let order = { (scope: [MeetingLibraryMeeting]) -> [MeetingLibraryMeeting] in
            let titled = scope.filter { meeting in
                let title = MeetingTerms.terms(in: meeting.title, tagger: tagger)
                return !title.isEmpty && title.intersection(asked).count * 2 >= title.count
            }
            let titledIDs = Set(titled.map(\.id))
            let inTime = { (meeting: MeetingLibraryMeeting) in dates?.holds(meeting.startedAt) ?? false }
            let rest = scope.filter { !titledIDs.contains($0.id) }
            return titled.filter(inTime) + titled.filter { !inTime($0) } + rest.filter(inTime) + rest.filter { !inTime($0) }
        }
        self.meetings = order(named.isEmpty ? scope : named)
        unnamed = named.isEmpty ? nil : order(scope)
    }

    /// The time words keep only the meetings of their time when the question
    /// names no subject, as "What did we decide last week?" and "Give me a
    /// summary of last week." do. "What was the churn last month?" can have
    /// its answer in a meeting of this month. A time that holds now limits
    /// only a question about the past or a report: "What do I have to do
    /// this week?" can ask for work that a meeting of last week set.
    static func limits(_ question: String, to dates: MeetingDateWords, tagger: NLTagger) -> Bool {
        let rest = dates.removed(from: question)
        guard namesNoSubject(rest, tagger: tagger) else { return false }
        return !dates.holdsNow || !Set(MeetingLibraryMeeting.words(in: rest)).isDisjoint(with: pastWords)
    }

    /// `question`, with no time words, holds only words that frame it or ask
    /// for a report of the meetings. English only.
    static func namesNoSubject(_ question: String, tagger: NLTagger) -> Bool {
        MeetingTerms.terms(in: question, tagger: tagger, keepsAuxiliaries: false)
            .subtracting(MeetingAnswerRelevance.frameWords)
            .subtracting(reportWords)
            .isSubset(of: ["meeting", "call"])
    }

    /// Words that ask about the past or for a report.
    private static let pastWords: Set<String> = [
        "did", "was", "were", "happened", "decided", "agreed", "discussed", "talked", "said", "covered", "came", "met", "missed",
        "summary", "summarize", "recap", "overview", "highlights",
    ]

    /// Words that ask for a report of the meetings, not about a subject.
    private static let reportWords: Set<String> = ["summary", "summarize", "recap", "update", "happen", "give", "tell", "overview", "highlight", "cover"]
}

/// The request of Ask your meetings.
struct MeetingLibraryPrompt {
    static let notSaid = "Your meetings do not say."
    /// The page text of an answer with no kept sentence.
    static let notFound = "No answer found in your meetings. Try other words."
    static let noMeetings = "No meetings to ask yet."

    /// "You have no meetings from last week."
    static func noMeetings(from time: String) -> String {
        "You have no meetings from \(time)."
    }

    /// One meeting of the prompt: its saved summary, and the lines that the
    /// model reads, in order.
    struct Group {
        let meeting: MeetingLibraryMeeting
        let summary: String?
        let lines: [MeetingIndexLine]

        var askLines: [MeetingAskLine] {
            lines.map { line in
                MeetingAskLine(
                    meetingID: line.meetingID,
                    id: line.segmentID,
                    track: line.track,
                    audioStart: line.audioStart,
                    seconds: line.seconds,
                    speaker: meeting.speakerLabels?.label(track: line.track, speaker: line.speaker),
                    text: line.text
                )
            }
        }

        /// Each line as the prompt shows it after its time: "User: text".
        var spokenLines: [String] {
            askLines.map { MeetingAnswerPrompt.spoken($0, speakerLabels: meeting.speakerLabels, user: nil) }
        }
    }

    let request: MeetingAskRequest
    let now: Date
    let calendar: Calendar
    let namesAttendees: Bool

    /// The words that find the lines.
    var searchText: String {
        switch request {
        case let .question(question): question
        }
    }

    /// Of `groups` in their order: the summary blocks, the headers of the
    /// meetings with lines only, then the lines of each meeting.
    func request(_ groups: [Group]) -> MeetingSummaryRequest {
        let numbered = groups.enumerated().map { (number: $0.offset + 1, group: $0.element) }
        let heads = numbered.map { $0.group.summary == nil ? header($0.group, number: $0.number) : summaryBlock($0.group, number: $0.number) }
        let lines = numbered.filter { !$0.group.lines.isEmpty }.map { Self.lines($0.group, number: $0.number) }
        let block = heads.joined(separator: "\n\n") + (lines.isEmpty ? "" : "\n\n" + lines.joined(separator: "\n\n"))
        let summaryCite = groups.contains { $0.summary != nil } ? " For a fact from the summary of meeting 2, write [2]." : ""
        switch request {
        case let .question(question):
            return MeetingSummaryRequest(
                kind: .answer,
                instructions: "You answer a question about the user's meetings.",
                input: """
                <meetings>
                \(block)
                </meetings>

                Today is \(Self.day(now, calendar: calendar)).

                Question: \(question)

                Rules:
                - Answer only from the meetings. Do not guess.
                - Answer the question directly and stop. Write at most 6 short sentences. Use a list when the answer has more than 2 items.
                - When the meetings do not answer the question, write only: \(Self.notSaid)
                - After each fact, write the bracket of its line as the line shows it: the meeting's number and the time, such as [2 04:05], or [2 1:04:05] after one hour.\(summaryCite)
                - "User" is the user, who asks the question. In a line of "User", "I" is the user. In the lines of another speaker, "I" is that person. A summary calls the user "You". In the answer, write "you" for the user and the name for another person.
                - A meeting's "today", "yesterday" and "tomorrow" count from the day of that meeting, not from today.
                - Write the answer in the language of the question.
                """
            )
        }
    }

    /// "Meeting 2: 2.4 planning, Tue 23 Dec 2025. With Priya Nair."
    func header(_ group: Group, number: Int) -> String {
        "Meeting \(number): \(facts(group))"
    }

    /// The header after its number: "2.4 planning, Tue 23 Dec 2025. With
    /// Priya Nair."
    func facts(_ group: Group) -> String {
        let with = namesAttendees && !group.meeting.attendees.isEmpty ? " With \(group.meeting.attendees.joined(separator: ", "))." : ""
        return "\(group.meeting.title), \(Self.day(group.meeting.startedAt, calendar: calendar)).\(with)"
    }

    func summaryBlock(_ group: Group, number: Int) -> String {
        "\(header(group, number: number))\nSummary:\n\(group.summary ?? "")"
    }

    /// "Lines of meeting 2:", then each line as "[2 04:05] User: text", with
    /// "…" where lines are left out.
    private static func lines(_ group: Group, number: Int) -> String {
        var text = ["Lines of meeting \(number):"]
        var previous: Int?
        for (indexed, spoken) in zip(group.lines, group.spokenLines) {
            if indexed.position != (previous.map { $0 + 1 } ?? 0) {
                text.append("…")
            }
            text.append("[\(number) \(MeetingTranscript.clock(Double(indexed.seconds)))] " + spoken)
            previous = indexed.position
        }
        return text.joined(separator: "\n")
    }

    /// "Tue 23 Dec 2025".
    static func day(_ date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "EEE d MMM yyyy"
        return formatter.string(from: date)
    }
}

/// The time that the date words of a question name: "today", "yesterday",
/// "this week", "last week", "this month", "last month". English only.
struct MeetingDateWords {
    let interval: DateInterval
    /// The date words of the question, lowercased.
    let phrase: String
    /// "today", "this week" or "this month".
    let holdsNow: Bool

    /// The time of the first date words of the list that the question holds.
    init?(in question: String, now: Date, calendar: Calendar) {
        guard let (range, component, back) = Self.phrases.lazy.compactMap({ phrase in
            question.range(of: Self.pattern(phrase.words), options: [.regularExpression, .caseInsensitive]).map { ($0, phrase.component, phrase.back) }
        }).first,
            let date = calendar.date(byAdding: component, value: -back, to: now),
            let interval = calendar.dateInterval(of: component, for: date)
        else { return nil }
        self.interval = interval
        phrase = question[range].lowercased()
        holdsNow = back == 0
    }

    /// The time holds `date`: it starts in the time, not at its end.
    func holds(_ date: Date) -> Bool {
        interval.start <= date && date < interval.end
    }

    /// `text` without any date words: they set the time, and a line that
    /// only shares them is no match.
    func removed(from text: String) -> String {
        Self.phrases.reduce(text) { $0.replacingOccurrences(of: Self.pattern($1.words), with: " ", options: [.regularExpression, .caseInsensitive]) }
    }

    private static func pattern(_ words: String) -> String {
        "\\b\(words)\\b"
    }

    private static let phrases: [(words: String, component: Calendar.Component, back: Int)] = [
        ("today", .day, 0),
        ("yesterday", .day, 1),
        ("this week", .weekOfYear, 0),
        ("last week", .weekOfYear, 1),
        ("this month", .month, 0),
        ("last month", .month, 1),
    ]
}
