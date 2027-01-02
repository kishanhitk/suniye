import Foundation
import NaturalLanguage

/// A finished meeting that Ask your meetings may read, as it was when the
/// user asked.
struct MeetingLibraryMeeting: Equatable, Sendable {
    let id: UUID
    let title: String
    let startedAt: Date
    /// Nil while it records.
    let endedAt: Date?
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
        endedAt = record.endedAt
        speakerLabels = record.speakerLabels
        let attendees = record.event?.attendees ?? []
        let others = attendees.filter { !MeetingPeople.isMe($0, me: me) }
        self.attendees = others.map(\.name).filter { !$0.contains("@") }
        let own = Set((attendees.filter { MeetingPeople.isMe($0, me: me) }.compactMap(\.email) + me).compactMap { MeetingPeople.company(ofAddress: $0)?.name.lowercased() })
        companies = Set(others.compactMap(\.email).compactMap { MeetingPeople.company(ofAddress: $0)?.name.lowercased() }).subtracting(own)
    }

    /// The ones of `words` that are the first or the last name of an attendee,
    /// or in the name of a company of which `words` hold each word.
    func names(in words: Set<String>) -> Set<String> {
        let people = attendees.map(Self.nameWords).flatMap { [$0.first, $0.last].compactMap { $0 } }
        let named = companies.map(Self.nameWords).filter(words.isSuperset)
        return words.intersection(people + named.joined())
    }

    /// The lowercased words of `text`. A hyphen or an apostrophe inside a
    /// word keeps it one word: "Anne-Marie" is "anne-marie". A possessive
    /// "'s" goes: "Dana's" is "dana".
    static func nameWords(in text: String) -> [String] {
        text.lowercased()
            .split { !$0.isLetter && !$0.isNumber && $0 != "-" && $0 != "'" && $0 != "’" }
            .map { $0.replacing(/['’]s$/, with: "").trimmingCharacters(in: CharacterSet(charactersIn: "-'’")) }
            .filter { !$0.isEmpty }
    }
}

/// The checked answer of Ask your meetings, the meetings that the model
/// read, and each line that it read as "Speaker: text" by its ID.
struct MeetingLibraryResult: Sendable {
    let result: MeetingAnswerResult
    /// The meetings of the request in the order of their numbers; of the
    /// page's request, its one meeting. Then the later meeting that adds to
    /// the answer.
    var numbered: [UUID]
    var lines: [UUID: String] = [:]
    /// The time that the question names, when no meeting is from it.
    var noMeetingsFrom: String?
    /// "Covers 20 of 22 meetings.", when the question asks for everything and
    /// the answer leaves out some of its meetings.
    var coverage: String?
    /// The items of one or more kinds of the saved summaries: no model wrote
    /// the answer. A model can have picked the kinds.
    var listsSummaryItems = false

    var read: Set<UUID> {
        Set(numbered)
    }

    var cited: Set<UUID> {
        Set(result.sentences.compactMap { $0.cite?.meetingID ?? $0.summaryOf })
    }

    /// This answer with `next` below it, and `heading` between them.
    func followed(by next: MeetingLibraryResult, below heading: MeetingAnswerResult.Sentence? = nil) -> MeetingLibraryResult {
        MeetingLibraryResult(
            result: MeetingAnswerResult(
                sentences: result.sentences + [heading].compactMap(\.self) + next.result.sentences,
                unreadableTimes: result.unreadableTimes + next.result.unreadableTimes
            ),
            numbered: numbered + next.numbered,
            lines: lines.merging(next.lines) { first, _ in first }
        )
    }
}

/// Answers a question across the finished meetings. The model names the topic
/// of the question, and code keeps the meetings that hold it; without a topic,
/// those of the person that the question names, or the newest ones. The model
/// reads their saved summaries and the lines that share the words of the
/// question, of its topic or of a search that the model wrote, with the lines
/// around them. Each cite names its meeting by its number in the prompt.
actor MeetingLibraryWriter {
    /// Lines before and after a found line that the model also reads.
    static let linesBefore = 2
    static let linesAfter = 3
    /// The request holds at most this many tokens, also when the context
    /// holds more: the eval answered as well from this much.
    static let maximumRequestTokens = 9_000
    /// Of a recap by a hosted model, which has no limit for its answer: room
    /// for `summaryReads` summaries.
    static let maximumHostedRecapTokens = 18_000
    static let topicOutputTokens = 40
    static let wantedOutputTokens = 6
    /// The items of about 25 meetings.
    static let recapOutputTokens = 800
    /// A recap of at most this many meetings has room for the decisions, tasks
    /// and dates of each one.
    static let fewMeetings = 8
    /// Summaries fill at most this share of the room for meetings; the
    /// found lines get the rest.
    static let summaryShare = 0.6
    /// Each summary of a request costs a token count, so a library of hundreds
    /// of meetings counts only this many.
    static let summaryReads = 30
    /// A question that names no subject, such as "What should I focus on
    /// today?", reads the meetings of this many days, and at least this many
    /// of the newest ones: older ones make old items look current.
    static let recentDays = 14.0
    static let newestReads = 8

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
        let reportInQuestion = MeetingReportTime(in: MeetingLibraryPrompt.searchText(of: request), now: now, calendar: calendar)
        let english = reportInQuestion == nil ? try await MeetingForeignTime.english(of: MeetingLibraryPrompt.searchText(of: request), model: model, now: now, calendar: calendar) : nil
        let report = reportInQuestion ?? english?.report
        // The answer of a question in another language keeps its language.
        var prompt = english.map { MeetingLibraryPrompt(request: request, rules: $0.rules, now: now, calendar: calendar, namesAttendees: namesAttendees) }
            ?? MeetingLibraryPrompt(request: report.map { .question($0.question) } ?? request, now: now, calendar: calendar, namesAttendees: namesAttendees)
        let rules = prompt.rules
        var (budget, required) = try await limits(of: prompt)

        let tagger = MeetingTerms.tagger()
        let scope = MeetingQuestionScope(question: rules, meetings: meetings.filter { report?.holds($0.startedAt) ?? true }, dates: prompt.dates, tagger: tagger)
        // Nil when the model was not asked, and when it gave no reply.
        let topic = report == nil && scope.namesSubject && scope.all.count > 1 ? try await self.topic(of: prompt.searchText) : nil
        let subject = scope.subject(of: topic ?? "", in: prompt.searchText, tagger: tagger)
        let isGeneral = report != nil || subject == nil && scope.unnamed == nil && (topic != nil || !scope.namesSubject)
        let holders: MeetingQuestionScope.Holders? = if let subject { try await holders(of: subject, in: scope) } else { nil }
        var all = scope.all
        var about = holders?.meetings ?? scope.meetings
        var isOfTime = false
        if isGeneral {
            // Any meeting can answer "Any updates?": the title "Weekly update"
            // puts no meeting first.
            all.sort { $0.startedAt > $1.startedAt }
            var limited = MeetingQuestionScope.limited(all, by: prompt.dates, of: rules)
            var wantedReply: String?
            if limited.count > 1, let reply = try await wanted(rules) {
                // A larger model can repeat the label before the word.
                if reply.prefixMatch(of: /(?:answer:\s*)?(?:summary|yes)/.ignoresCase()) != nil {
                    prompt.isRecap = true
                    (budget, required) = try await limits(of: prompt)
                    limited = MeetingQuestionScope.limited(all, by: prompt.dates, of: rules, isRecap: true)
                } else {
                    wantedReply = reply
                }
            }
            all = limited
            isOfTime = report != nil || prompt.dates.map { MeetingQuestionScope.limits(rules, to: $0, isRecap: prompt.isRecap) } ?? false
            guard !all.isEmpty else {
                guard await selected([]) else { throw CancellationError() }
                return MeetingLibraryResult(result: MeetingAnswerResult(sentences: [], unreadableTimes: 0), numbered: [], noMeetingsFrom: report?.phrase ?? prompt.dates?.phrase)
            }
            // "Is anything open from October?" can mean older meetings, and
            // Suniye knows such words only in English: then the newest ones
            // can be the wrong ones.
            let otherWords = prompt.dates == nil ? rules : MeetingDateWords.removed(from: rules)
            let isRecent = report == nil && NLLanguageRecognizer.dominantLanguage(for: rules) == .english && !MeetingDateWords.namesOlderTime(otherWords)
            let recent = isRecent ? now.addingTimeInterval(-Self.recentDays * 86_400) : .distantPast
            // A meeting after last month can tell what became of its tasks.
            let start = min(recent, prompt.dates?.interval.start ?? recent)
            about = all.enumerated().filter { $0.offset < Self.newestReads || $0.element.startedAt >= start }.map(\.element)
            // A time that does not limit the question, as in "What do I need to
            // do this week?", and an older time that only the model can find,
            // as in "since October", are no time of a list.
            let timeLimits = report != nil || prompt.dates.map { MeetingQuestionScope.limits(rules, to: $0) } ?? isRecent
            if let wantedReply, model.learnsFromExamples, prompt.isEnglish, !MeetingLibraryPrompt.namesLength(rules), timeLimits,
               let tasks = MeetingReportKind(wanted: wantedReply, question: rules, interval: report?.interval ?? prompt.dates?.interval, phrase: report?.phrase ?? prompt.dates?.phrase) {
                let picked = tasks.interval == nil ? about : all
                guard await selected(Set(picked.map(\.id))) else { throw CancellationError() }
                // The action items of all people need no owner.
                if let listed = try await tasks.list(of: picked, selfNames: [], now: now, calendar: calendar, store: store) {
                    return listed
                }
            }
            // A model that mixes up meetings gives a task of one person to
            // another. The saved summaries name the right one, so they are the
            // recap when each of its meetings has an item.
            if isOfTime || prompt.dates == nil, prompt.listsMeetings, prompt.isEnglish, model.mixesUpMeetings, (2 ... Self.fewMeetings).contains(about.count),
               let recap = MeetingReportKind(recapOf: otherWords, interval: report?.interval ?? prompt.dates?.interval, phrase: report?.phrase ?? prompt.dates?.phrase),
               let listed = try await recap.list(of: about, selfNames: [], now: now, calendar: calendar, store: store), listed.cited.count == about.count {
                guard await selected(listed.cited) else { throw CancellationError() }
                return listed
            }
        }

        var asking = Asking(
            prompt: prompt,
            question: MeetingDateWords.removed(from: prompt.searchText),
            isGeneral: isGeneral,
            topic: MeetingDateWords.removed(from: topic ?? ""),
            searchesByTopic: holders != nil,
            tagger: tagger,
            budget: budget,
            required: required
        )
        // The page request does not say which day today is. So with the time
        // in the question, a small model refuses "What happened yesterday?"
        // and "¿De qué se habló anteayer?", or answers about another day.
        let withoutTime: String? = if !isOfTime {
            nil
        } else if let english {
            english.withoutTime
        } else if model.mixesUpMeetings {
            nil
        } else {
            prompt.dates?.withoutTime(scope.pageQuestion)
        }
        let pageQuestion = withoutTime ?? (english == nil ? scope.pageQuestion : prompt.searchText)
        var answer = try await answer(from: about, orAll: all, of: meetings.count, question: pageQuestion, asking: &asking, selected: selected)
        if prompt.listsMeetings, (1 ..< all.count).contains(answer.cited.count) {
            answer.coverage = MeetingLibraryPrompt.covers(answer.cited.count, of: all.count)
        }
        guard let holders else { return answer }
        return try await adding(laterThan: answer, from: holders.telling, of: all, asking: asking, selected: selected)
    }

    /// The answer of `about`. After a refusal, and after a reply that is not
    /// complete, that of the found lines of `all`. `question`: for the page
    /// of the only meeting in `about`. `count`: of the meetings of the
    /// library, for the log.
    private func answer(
        from about: [MeetingLibraryMeeting],
        orAll all: [MeetingLibraryMeeting],
        of count: Int,
        question: String,
        asking: inout Asking,
        selected: @Sendable (Set<UUID>) async -> Bool
    ) async throws -> MeetingLibraryResult {
        var first: MeetingLibraryResult?
        var failure: MeetingAnswerError?
        do {
            // The page of a meeting answers better than the parts of it that a
            // library request has room for.
            if let meeting = about.first, about.count == 1,
               let page = try await answerAsOnPage(meeting, question: question, prompt: asking.prompt, selected: selected) {
                first = page
            } else if asking.prompt.listsMeetings, model.mixesUpMeetings, about.count > Self.fewMeetings {
                first = try await answerInParts(about, of: count, asking: &asking, selected: selected)
            } else {
                first = try await answerFromSummariesAndLines(about, of: count, asking: &asking, selected: selected)
            }
        } catch let MeetingSummaryError.failed(cause) where all.count > 1 && [.truncated, .empty].contains(cause) {
            AppLogger.shared.log(.info, "meeting library ask asks again: its first answer is not complete")
            failure = .failed(cause)
        } catch MeetingAnswerError.meetingTooLong where all.count > 1 {
            // The notes of one meeting can leave no room for its transcript.
            AppLogger.shared.log(.info, "meeting library ask asks again: its first request is too long")
            failure = .meetingTooLong
        }
        if let first, !MeetingAnswerCheck.isRefusal(first.result) {
            return first
        }
        // The answer can stand in a meeting that was not chosen: one without
        // the person of the question, or one that says the subject in other
        // words, "contract" for "agreement". It can also stand in a line that
        // no summary holds: with summaries beside it, a small model can say
        // that the meetings do not answer the question.
        if all.count > 1 {
            asking.searchesByTopic = false
            do {
                if let again = try await answerFromLines(all, asking: &asking, read: first?.read ?? [], selected: selected), first == nil || !MeetingAnswerCheck.isRefusal(again.result) {
                    return again
                }
            } catch let MeetingSummaryError.failed(cause) where first != nil && [.truncated, .empty].contains(cause) {
                AppLogger.shared.log(.info, "meeting library ask keeps its first answer: the second one is not complete")
            }
        }
        if let first {
            return first
        }
        if let failure {
            throw failure
        }
        guard await selected([]) else { throw CancellationError() }
        AppLogger.shared.log(.info, "meeting library ask found nothing meetings=\(count) scope=\(about.count)")
        return MeetingLibraryResult(result: MeetingAnswerResult(sentences: [], unreadableTimes: 0), numbered: [])
    }

    /// The words that name what the question is about, as the model writes
    /// them. "" when it names nothing: any meeting can answer "What should I
    /// focus on today?". Nil when the model gives no reply.
    private func topic(of question: String) async throws -> String? {
        guard let reply = try await MeetingAnswerWriter.words(for: MeetingLibraryPrompt.topic(question), model: model) else { return nil }
        // The model can repeat the question before the topic, on a line of its
        // own or as "Who called: none".
        var topic = reply.split(whereSeparator: \.isNewline).last ?? ""
        for lead in [question, "Topic"] {
            if let range = topic.range(of: lead + ":", options: [.anchored, .caseInsensitive]) {
                topic = topic[range.upperBound...]
            }
        }
        return topic.split(separator: ",").filter { !MeetingReply.says("none", String($0)) }.joined(separator: ",")
    }

    /// What `question`, which names no subject, asks for: "summary" for
    /// everything that the meetings hold, "tasks", "decisions" and so on.
    private func wanted(_ question: String) async throws -> String? {
        let request = MeetingLibraryPrompt.wanted(question, byExamples: model.learnsFromExamples)
        return try await MeetingAnswerWriter.words(for: request, model: model)
    }

    /// The tokens that a request of `prompt` can hold, and those that it needs
    /// with no meeting.
    private func limits(of prompt: MeetingLibraryPrompt) async throws -> (budget: Int, required: Int) {
        let request = prompt.request([])
        let context = MeetingSummaryWriter.budget(context: await model.contextTokens(), output: request.maxOutputTokens)
        let budget = min(context, prompt.isRecap && model.readsWholeTranscript ? Self.maximumHostedRecapTokens : Self.maximumRequestTokens)
        let required = try await model.tokens(in: request.text)
        guard required <= budget else { throw MeetingAnswerError.questionTooLong }
        return (budget, required)
    }

    /// Nil when no meeting of `scope` holds a word of `subject`, and when
    /// Suniye cannot read the index.
    private func holders(of subject: MeetingQuestionScope.Subject, in scope: MeetingQuestionScope) async throws -> MeetingQuestionScope.Holders? {
        let lines: [String: [UUID: Int]]
        do {
            lines = try await index.lineCounts(of: subject.words, in: Set(scope.all.map(\.id)))
        } catch is MeetingIndex.SearchError {
            AppLogger.shared.log(.error, "meeting library ask chooses no meetings by the topic: no line counts")
            return nil
        }
        var summaries: [UUID: String] = [:]
        for meeting in scope.all {
            try Task.checkCancellation()
            summaries[meeting.id] = await savedSummary(of: meeting)
        }
        return scope.holding(subject, lines: lines, summaries: summaries)
    }

    /// Nil when `meeting` has none, and when Suniye cannot read it.
    private func savedSummary(of meeting: MeetingLibraryMeeting) async -> String? {
        do {
            return try await store.savedSummary(of: meeting.id).map(MeetingActionItems.withDoneInWords)
        } catch {
            AppLogger.shared.log(.error, "meeting library ask skips an unreadable summary: \(error.localizedDescription)")
            return nil
        }
    }

    /// The items of `meetings`, at most `summaryReads` of them, from a request
    /// for each `fewMeetings`.
    private func answerInParts(
        _ meetings: [MeetingLibraryMeeting],
        of count: Int,
        asking: inout Asking,
        selected: @Sendable (Set<UUID>) async -> Bool
    ) async throws -> MeetingLibraryResult? {
        asking.prompt.isPart = true
        var rest = meetings.prefix(Self.summaryReads)
        var parts: [MeetingLibraryResult] = []
        while !rest.isEmpty {
            let read = Set(parts.flatMap(\.numbered))
            if let part = try await answerFromSummariesAndLines(Array(rest.prefix(Self.fewMeetings)), of: count, asking: &asking, selected: { await selected(read.union($0)) }) {
                parts.append(part)
            }
            rest = rest.dropFirst(Self.fewMeetings)
        }
        // A part that refuses adds nothing to the items of the others, but the
        // model read its meetings.
        let answers = parts.filter { !MeetingAnswerCheck.isRefusal($0.result) }
        guard var answer = answers.first ?? parts.first else { return nil }
        answer = answers.dropFirst().reduce(answer) { $0.followed(by: $1) }
        answer.numbered = parts.flatMap(\.numbered)
        return answer
    }

    /// The request of the saved summaries of `meetings` with their found
    /// lines, as many as fit. Nil when nothing fits. `count`: of the
    /// meetings of the library, for the log.
    private func answerFromSummariesAndLines(
        _ meetings: [MeetingLibraryMeeting],
        of count: Int,
        asking: inout Asking,
        selected: @Sendable (Set<UUID>) async -> Bool
    ) async throws -> MeetingLibraryResult? {
        let prompt = asking.prompt
        let room = asking.budget - asking.required
        let share = prompt.isRecap ? 1 : Self.summaryShare
        var summaries: [MeetingLibraryPrompt.Group] = []
        var unsummarized: [MeetingLibraryMeeting] = []
        var used = 0
        var summariesRead = 0
        for meeting in meetings where prompt.isRecap || summariesRead < Self.summaryReads {
            try Task.checkCancellation()
            guard let text = await savedSummary(of: meeting), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                unsummarized.append(meeting)
                continue
            }
            guard summariesRead < Self.summaryReads else { continue }
            summariesRead += 1
            let group = MeetingLibraryPrompt.Group(meeting: meeting, summary: text, lines: [])
            let cost = try await model.tokens(in: prompt.summaryBlock(group, number: summaries.count + 1))
            guard Double(used + cost) <= Double(room) * share else { continue }
            summaries.append(group)
            used += cost
        }

        var windows: [[MeetingIndexLine]] = []
        do {
            let summarized = Set(summaries.map(\.meeting.id))
            // The lines that share the words of "What happened last week?" tell
            // nothing about a meeting whose summary does not fit.
            let searched = if prompt.isRecap {
                unsummarized
            } else {
                asking.isGeneral ? meetings.filter { !summarized.contains($0.id) } : meetings
            }
            let ranked = searched.isEmpty ? [] : try await search(searched, asking: &asking)
            if !ranked.isEmpty {
                let used = try await model.tokens(in: prompt.request(summaries).text) - asking.required
                windows = try await fit(ranked, room: room - used, prompt: prompt, meetings: meetings)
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
        guard !groups.isEmpty else { return nil }
        guard await selected(Set(groups.map(\.meeting.id))) else { throw CancellationError() }
        let result = try await answer(from: groups, asking: &asking)
        AppLogger.shared.log(.info, "meeting library ask answered meetings=\(groups.count) of=\(count) scope=\(meetings.count) summaries=\(summaries.count) windows=\(windows.count) kept=\(result.result.answer.sentences.count)")
        return result
    }

    /// What finds the lines of a question and checks a reply about them.
    private struct Asking {
        var prompt: MeetingLibraryPrompt
        /// Without its time words.
        let question: String
        /// The question names no subject: a saved summary answers it better
        /// than the lines that share its words.
        let isGeneral: Bool
        /// "" without one.
        let topic: String
        /// The topic chose the meetings, so its words find their lines. For
        /// any other search, the model writes more words.
        var searchesByTopic: Bool
        /// The words of the model, once a search needed them.
        var modelWords: String?
        /// The newest request for an answer.
        var sent: MeetingSummaryRequest?
        let tagger: NLTagger
        let budget: Int
        /// The tokens of the request with no meeting.
        let required: Int

        var searchWords: String {
            [topic, modelWords ?? ""].joined(separator: "\n")
        }

        var relevance: MeetingAnswerRelevance {
            MeetingAnswerRelevance(question: question, searchWords: searchWords, isBroad: isGeneral, tagger: tagger)
        }
    }

    /// The Ask of the page of `meeting`, with its whole transcript when it
    /// fits, its notes and its facts, and the page's check. Nil when Suniye
    /// cannot read the transcript: the saved summary can answer.
    private func answerAsOnPage(
        _ meeting: MeetingLibraryMeeting,
        question: String,
        prompt: MeetingLibraryPrompt,
        selected: @Sendable (Set<UUID>) async -> Bool
    ) async throws -> MeetingLibraryResult? {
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
            return nil
        }
        var input = MeetingAskInput(segments: segments, record: record, notes: notes).shown(namesAttendees: prompt.namesAttendees)
        input.asked = .init(now: prompt.now, calendar: prompt.calendar)
        guard await selected([meeting.id]) else { throw CancellationError() }
        let result = try await MeetingAnswerWriter(model: model).write(question, from: input)
        AppLogger.shared.log(.info, "meeting library ask answered as on the page lines=\(input.lines.count) kept=\(result.answer.sentences.count)")
        return MeetingLibraryResult(
            result: result,
            numbered: [meeting.id],
            lines: Dictionary(input.lines.map { ($0.id, $0.spoken) }, uniquingKeysWith: { first, _ in first })
        )
    }

    /// `answer`, and below it what a later meeting says now. That meeting can
    /// name less of the subject: "The lease starts in May now." And of two
    /// meetings in one request, a small model takes the one that says the words
    /// of the question. So the one of `telling` that is closest to the answer
    /// gets a request of its own.
    private func adding(
        laterThan answer: MeetingLibraryResult,
        from telling: [MeetingLibraryMeeting],
        of all: [MeetingLibraryMeeting],
        asking: Asking,
        selected: @Sendable (Set<UUID>) async -> Bool
    ) async throws -> MeetingLibraryResult {
        let cited = answer.cited
        guard !MeetingAnswerCheck.isRefusal(answer.result), let day = all.filter({ cited.contains($0.id) }).map(\.startedAt).max() else { return answer }
        let later = telling.filter { $0.startedAt > day && asking.prompt.dates?.holds($0.startedAt) ?? true }.sorted { $0.startedAt > $1.startedAt }
        guard !later.isEmpty else { return answer }
        let text = answer.result.sentences.map(\.text).joined(separator: " ")
        var asking = asking
        asking.prompt.earlier = (text, day)
        do {
            let found = try await index.closest(
                to: MeetingTerms.terms(in: [asking.question, asking.topic, text].joined(separator: "\n"), tagger: asking.tagger, keepsAuxiliaries: false),
                among: Dictionary(uniqueKeysWithValues: later.enumerated().map { ($0.element.id, $0.offset) }),
                of: Set(all.map(\.id))
            )
            let ranked = Self.rank(found, places: [:])
            let lines = try await linesOnly(ranked, prompt: asking.prompt, room: asking.budget - asking.required, budget: asking.budget, meetings: later)
            guard !lines.isEmpty else { return answer }
            guard await selected(answer.read.union(lines.map(\.meeting.id))) else { throw CancellationError() }
            let change = try await self.answer(from: lines, asking: &asking)
            AppLogger.shared.log(.info, "meeting library ask asked a later meeting kept=\(change.result.answer.sentences.count)")
            guard !MeetingAnswerCheck.isRefusal(change.result), !Self.repeats(answer.result, in: change.result) else { return answer }
            // With no link in the change, the heading says which meeting it is from.
            let isLinked = change.result.sentences.contains { $0.cite != nil }
            let closest = isLinked ? nil : lines.flatMap(\.askLines).first { $0.id == ranked.first?.segmentID }
            let heading = MeetingAnswerResult.Sentence(text: "Since then:", outcome: closest.map { .placedByWords(MeetingAnswer.Cite($0)) } ?? .noLine, start: .line)
            return answer.followed(by: change, below: heading)
        } catch where !(error is CancellationError) {
            // The answer holds without the later meeting.
            try Task.checkCancellation()
            AppLogger.shared.log(.info, "meeting library ask leaves out a later meeting: \(error)")
            return answer
        }
    }

    /// If `answer` holds each sentence of `change` word for word: a small
    /// model can copy the answer. A comparison of word sets would hide "It is
    /// approved" after "It is not approved".
    private static func repeats(_ answer: MeetingAnswerResult, in change: MeetingAnswerResult) -> Bool {
        let said = answer.sentences.map { MeetingTerms.words(in: $0.text) }
        return change.sentences.allSatisfy { sentence in
            let words = MeetingTerms.words(in: sentence.text)
            return said.contains { $0.contains(words) }
        }
    }

    private func search(_ meetings: [MeetingLibraryMeeting], asking: inout Asking) async throws -> [MeetingIndexLine] {
        if !asking.searchesByTopic, asking.modelWords == nil {
            let words = try await MeetingAnswerWriter.searchWords(for: asking.prompt.searchText, model: model).joined(separator: " ")
            asking.modelWords = MeetingDateWords.removed(from: words)
        }
        let places = Dictionary(uniqueKeysWithValues: meetings.enumerated().map { ($0.element.id, $0.offset) })
        let found = try await index.candidates(
            question: MeetingTerms.terms(in: asking.question, tagger: asking.tagger),
            searchWords: MeetingTerms.terms(in: asking.searchWords, tagger: asking.tagger),
            in: places
        )
        return Self.rank(found, places: places)
    }

    private func answer(from groups: [MeetingLibraryPrompt.Group], asking: inout Asking) async throws -> MeetingLibraryResult {
        let request = asking.prompt.request(groups)
        asking.sent = request
        let reply = try await model.reply(to: request)
        let result = try MeetingLibraryCheck(groups: groups, prompt: asking.prompt, relevance: asking.relevance, tagger: asking.tagger).result(of: reply)
        return MeetingLibraryResult(
            result: result,
            numbered: groups.map(\.meeting.id),
            lines: Dictionary(groups.flatMap(\.askLines).map { ($0.id, $0.spoken) }, uniquingKeysWith: { first, _ in first })
        )
    }

    /// The found lines of `meetings` alone. Nil when none fits, and when the
    /// model has just read the same ones.
    private func answerFromLines(
        _ meetings: [MeetingLibraryMeeting],
        asking: inout Asking,
        read: Set<UUID>,
        selected: @Sendable (Set<UUID>) async -> Bool
    ) async throws -> MeetingLibraryResult? {
        try Task.checkCancellation()
        let ranked: [MeetingIndexLine]
        do {
            ranked = try await search(meetings, asking: &asking)
        } catch is MeetingIndex.SearchError {
            AppLogger.shared.log(.error, "meeting library ask search of all meetings failed")
            return nil
        }
        let lines = try await linesOnly(ranked, prompt: asking.prompt, room: asking.budget - asking.required, budget: asking.budget, meetings: meetings)
        guard !lines.isEmpty, asking.prompt.request(lines) != asking.sent else { return nil }
        guard await selected(read.union(lines.map(\.meeting.id))) else { throw CancellationError() }
        let again = try await answer(from: lines, asking: &asking)
        AppLogger.shared.log(.info, "meeting library ask asked the lines alone meetings=\(lines.count) kept=\(again.result.answer.sentences.count)")
        return again
    }

    /// The found lines that score at least `MeetingLineSearch.cutoff` of the
    /// best one, best first: by score, then the meeting's place in the
    /// scope, then the earlier line.
    private static func rank(_ found: [MeetingIndex.Found], places: [UUID: Int]) -> [MeetingIndexLine] {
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
        var windows = try await fit(ranked, room: min(MeetingAnswerWriter.maximumFoundTokens, room), prompt: prompt, meetings: meetings)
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
    /// estimate of their text as `prompt` shows it fits `room`.
    private func fit(_ ranked: [MeetingIndexLine], room: Int, prompt: MeetingLibraryPrompt, meetings: [MeetingLibraryMeeting]) async throws -> [[MeetingIndexLine]] {
        let byID = Dictionary(uniqueKeysWithValues: meetings.map { ($0.id, $0) })
        let shown = { (line: MeetingIndexLine) in byID[line.meetingID].map { prompt.dated(line.text, of: $0) } ?? line.text }
        let sample = ranked.map(shown).joined(separator: "\n")
        let tokensPerCharacter = Double(try await model.tokens(in: sample)) / Double(max(1, sample.count))
        let windows = try await index.windows(around: ranked, before: Self.linesBefore, after: Self.linesAfter)
        return MeetingLineSearch.fit(windows, room: room) { Int((Double(shown($0).count + 12) * tokensPerCharacter).rounded(.up)) }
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

    /// "Covers 20 of 22 meetings."
    static func covers(_ count: Int, of all: Int) -> String {
        "Covers \(count) of \(all) meetings."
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
    }

    let request: MeetingAskRequest
    let now: Date
    let calendar: Calendar
    let namesAttendees: Bool
    /// The words of the question that the rules of Ask your meetings read:
    /// for a question in another language, its English text.
    let rules: String
    /// The time that the question names.
    let dates: MeetingDateWords?
    /// The answer of earlier meetings, and the day of the newest of them:
    /// the request asks what its meetings change.
    var earlier: (answer: String, day: Date)?
    /// The question asks for everything that the meetings hold.
    var isRecap = false
    /// The request holds only some of the meetings of a long recap.
    var isPart = false

    init(request: MeetingAskRequest, rules: String? = nil, now: Date, calendar: Calendar, namesAttendees: Bool) {
        self.request = request
        self.now = now
        self.calendar = calendar
        self.namesAttendees = namesAttendees
        self.rules = rules ?? Self.searchText(of: request)
        dates = MeetingDateWords(in: self.rules, now: now, calendar: calendar)
    }

    /// The words that find the lines.
    var searchText: String {
        Self.searchText(of: request)
    }

    static func searchText(of request: MeetingAskRequest) -> String {
        switch request {
        case let .question(question): question
        }
    }

    /// The answer has one list item for each meeting. A question that names
    /// its length gets that length.
    var listsMeetings: Bool {
        isRecap && !Self.namesLength(rules)
    }

    /// "in two sentences".
    static func namesLength(_ question: String) -> Bool {
        question.range(of: "\\b\(MeetingReportTime.length)\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The question is in English for sure: one in Hinglish can score highest
    /// for English.
    var isEnglish: Bool {
        MeetingLibraryCheck.languages(of: searchText)[.english] ?? 0 >= 0.9
    }

    /// The length and the form of an answer from `count` meetings. With six
    /// sentences for everything, a small model writes lines such as "The meeting
    /// discussed the pilot.". After "Meeting 2:", it goes on in English, so for
    /// another language an item starts with the number alone.
    private func lengthRule(for count: Int) -> String {
        guard isRecap else { return "Answer the question directly and stop. Write at most 6 short sentences. Use a list when the answer has more than 2 items." }
        guard listsMeetings else { return "Write the answer in exactly the length and the form that the question asks for. Write the most important facts, not the topics." }
        let facts = count <= MeetingLibraryWriter.fewMeetings && !isPart
            ? "its decisions, its tasks with who does them, and its important dates and amounts, in at most 6 short sentences."
            : "its 2 or 3 most important facts in short sentences. Write the facts, not the topics."
        return "Write one list item for each meeting, in the order above: its number, as in \"\(isEnglish ? "- Meeting 2:" : "- 2:")\", and then \(facts)"
            + (isEnglish ? "" : " Write each item in the language of the question, also when the meetings are in another language.")
    }

    /// A small model writes the items of a list in the language of the
    /// summaries when the rule does not repeat the question.
    private func languageRule(for question: String) -> String {
        listsMeetings && !isEnglish ? "Write every item in the language of this question: \"\(question)\"" : "Write the answer in the language of the question."
    }

    /// The examples name things that hardly any meeting holds: a small model
    /// can copy one, and a topic that no meeting holds keeps all meetings.
    static func topic(_ question: String) -> MeetingSummaryRequest {
        MeetingSummaryRequest(
            kind: .topic,
            instructions: "You write the topic of a question that a user asks about their recorded meetings: the things, projects, products, people or companies that it names, separated by commas. When the question is not in English, you write them in its language and in English. For a question that names none of them you write: none. Meetings, calls, tasks, decisions, questions, problems, deadlines and days are in every meeting, so they are no topic.",
            input: """
            Question: What did we decide?
            Topic: none

            Question: When does the trombone museum open?
            Topic: trombone museum

            Question: my todos for this week
            Topic: none

            Question: Did Oswin send the gondola to Brindlewick?
            Topic: Oswin, gondola, Brindlewick

            Question: Are there any problems or deadlines that I should know?
            Topic: none

            Question: marzipan recipe
            Topic: marzipan recipe

            Question: Who talked the most last week?
            Topic: none

            Question: What did Isolde say about the saffron harvest?
            Topic: Isolde, saffron harvest

            Question: Koi naya update hai kya?
            Topic: none

            Question: Patang kab udegi?
            Topic: patang, kite

            Question: ¿Qué me falta por hacer?
            Topic: none

            Question: ¿Cuándo abre el faro?
            Topic: faro, lighthouse

            Question: इस हफ़्ते क्या तय हुआ?
            Topic: none

            Question: सर्कस का तंबू किसके पास है?
            Topic: सर्कस, तंबू, circus tent

            Question: Was müssen wir noch klären?
            Topic: none

            Question: Wer kümmert sich um den Dudelsack?
            Topic: Dudelsack, bagpipes

            Question: \(question)
            Topic:
            """
        )
    }

    /// "summary" or "yes" for a question that asks for everything, else
    /// another word.
    static func wanted(_ question: String, byExamples: Bool) -> MeetingSummaryRequest {
        guard byExamples else {
            return MeetingSummaryRequest(
                kind: .wanted,
                instructions: "You read a question that a user asks about their recorded meetings. When the user wants a summary, an overview, a report or notes of the meetings, or asks what they were about, what was said or what happened in them, you write: yes. When the user wants only one kind of thing, such as decisions, tasks, promises, deadlines, open questions, changes, numbers, problems or names, or a fact about the calls, such as how many or how long, you write: no.",
                input: "Question: \(question)\nAnswer:"
            )
        }
        return MeetingSummaryRequest(
            kind: .wanted,
            instructions: "You write what a user wants to know about their recorded meetings: \"summary\" for a summary, or for everything that was discussed or that happened, \"decisions\", \"tasks\", \"dates\", \"numbers\", \"questions\", \"problems\", or \"other\" for all else, such as how many calls there were or who was in them.",
            input: """
            Question: What did we talk about on Friday?
            Wants: summary

            Question: What did we decide on Friday?
            Wants: decisions

            Question: quick recap for my team please
            Wants: summary

            Question: who still has to call somebody back
            Wants: tasks

            Question: I was away for a week, what happened?
            Wants: summary

            Question: How many meetings did I have in May?
            Wants: other

            Question: Which prices did they name?
            Wants: numbers

            Question: Koi naya update hai kya?
            Wants: summary

            Question: ¿Qué me falta por hacer?
            Wants: tasks

            Question: any open points?
            Wants: questions

            Question: What went wrong last month?
            Wants: problems

            Question: Who was in the last call?
            Wants: other

            Question: \(question)
            Wants:
            """
        )
    }

    /// Of `groups` in their order: the summary blocks, the headers of the
    /// meetings with lines only, then the lines of each meeting.
    func request(_ groups: [Group]) -> MeetingSummaryRequest {
        let numbered = groups.enumerated().map { (number: $0.offset + 1, group: $0.element) }
        let heads = numbered.map { $0.group.summary == nil ? header($0.group, number: $0.number) : summaryBlock($0.group, number: $0.number) }
        let lines = numbered.filter { !$0.group.lines.isEmpty }.map { self.lines($0.group, number: $0.number) }
        let block = heads.joined(separator: "\n\n") + (lines.isEmpty ? "" : "\n\n" + lines.joined(separator: "\n\n"))
        let summaryCite = groups.contains { $0.summary != nil } ? " For a fact from the summary of meeting 2, write [2]." : ""
        let inTime = groups.filter { timeMark($0) != nil }.count
        let timeRule = dates.flatMap { dates in
            inTime == 0 || inTime == groups.count ? nil : "\n- \"(\(dates.phrase))\" marks the meetings of \(dates.phrase). When the question asks what was said, decided or given as a task \(dates.phrase), answer only from them."
        } ?? ""
        let earlierAnswer = earlier.map { "\n\nThe answer from the earlier meetings, of \(Self.day($0.day, calendar: calendar)): \($0.answer)" } ?? ""
        let changeRule = earlier == nil ? "" : "\n- The meetings above are newer than this answer. Write what they say now about the same thing, when it changes or adds to the answer: the date, the price, the place or the person that holds now. They can name it in fewer words."
        switch request {
        case let .question(question):
            return MeetingSummaryRequest(
                kind: isRecap ? .recap : .answer,
                instructions: "You answer a question about the user's meetings.",
                input: """
                <meetings>
                \(block)
                </meetings>

                Today is \(Self.day(now, calendar: calendar)).

                Question: \(question)\(earlierAnswer)

                Rules:\(changeRule)
                - Answer only from the meetings. Do not guess.
                - \(lengthRule(for: groups.count))
                - When the meetings do not answer the question, write only: \(Self.notSaid)
                - After each fact, write the bracket of its line as the line shows it: the meeting's number and the time, such as [2 04:05], or [2 1:04:05] after one hour.\(summaryCite)
                - "User" is the user, who asks the question. In a line of "User", "I" is the user. In the lines of another speaker, "I" is that person. A summary calls the user "You". In the answer, write "you" for the user and the name for another person.
                - A meeting's "today", "yesterday" and "tomorrow" count from the day of that meeting, not from today.\(timeRule)
                - \(languageRule(for: question))
                """
            )
        }
    }

    /// "Meeting 2: 2.4 planning, Tue 23 Dec 2025. With Priya Nair."
    func header(_ group: Group, number: Int) -> String {
        "Meeting \(number): \(facts(group))"
    }

    /// The header after its number: "2.4 planning, Tue 23 Dec 2025
    /// (yesterday). With Priya Nair."
    func facts(_ group: Group) -> String {
        let with = namesAttendees && !group.meeting.attendees.isEmpty ? " With \(group.meeting.attendees.joined(separator: ", "))." : ""
        return "\(group.meeting.title), \(Self.day(group.meeting.startedAt, calendar: calendar))\(timeMark(group) ?? "").\(with)"
    }

    /// " (yesterday)" for a meeting of the time that the question names.
    private func timeMark(_ group: Group) -> String? {
        dates.flatMap { $0.holds(group.meeting.startedAt) ? " (\($0.phrase))" : nil }
    }

    func summaryBlock(_ group: Group, number: Int) -> String {
        "\(header(group, number: number))\nSummary:\n\(group.summary.map { dated($0, of: group.meeting) } ?? "")"
    }

    /// Each line as the prompt shows it after its time: "User: text".
    private func shownLines(of group: Group) -> [String] {
        group.askLines.map { MeetingAnswerPrompt.spoken($0, as: dated($0.text, of: group.meeting), speakerLabels: group.meeting.speakerLabels, user: nil) }
    }

    func dated(_ text: String, of meeting: MeetingLibraryMeeting) -> String {
        MeetingTime.dated(text, startedAt: meeting.startedAt, endedAt: meeting.endedAt, now: now, calendar: calendar)
    }

    /// "Lines of meeting 2:", then each line as "[2 04:05] User: text", with
    /// "…" where lines are left out.
    private func lines(_ group: Group, number: Int) -> String {
        var text = ["Lines of meeting \(number):"]
        var previous: Int?
        for (indexed, spoken) in zip(group.lines, shownLines(of: group)) {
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
        MeetingTime.format(date, "EEE d MMM yyyy", calendar: calendar)
    }
}
