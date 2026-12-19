import Foundation

/// A finished meeting that Ask your meetings may read, as it was when the
/// user asked.
struct MeetingLibraryMeeting: Equatable, Sendable {
    let id: UUID
    let title: String
    let startedAt: Date
    let speakerLabels: MeetingSpeakerLabels?

    init(_ record: MeetingRecord) {
        id = record.id
        title = record.title
        startedAt = record.startedAt
        speakerLabels = record.speakerLabels
    }
}

/// The checked answer of Ask your meetings, the meetings whose lines the
/// model read, and each of those lines as "Speaker: text" by its ID.
struct MeetingLibraryResult: Sendable {
    let result: MeetingAnswerResult
    let read: Set<UUID>
    var lines: [UUID: String] = [:]
}

/// Answers a question, or runs an "All meetings" recipe, across the
/// finished meetings: the index finds the lines that share the question's
/// terms or its search words, code keeps the best ones with the lines
/// around them, and the model answers from them. Each cite names its
/// meeting by its number in the prompt.
actor MeetingLibraryWriter {
    /// Lines before and after a found line that the model also reads.
    static let linesBefore = 2
    static let linesAfter = 3

    private let model: MeetingSummaryModel
    private let index: MeetingIndex

    init(model: MeetingSummaryModel, index: MeetingIndex) {
        self.model = model
        self.index = index
    }

    /// The Ask reads the index once its write `indexWrite` has ended.
    /// `selected` gets the meetings of the lines that the model will read,
    /// before the model reads them; false stops the Ask.
    func answer(
        _ request: MeetingLibraryRequest,
        meetings: [MeetingLibraryMeeting],
        indexWrite: Int,
        now: Date,
        calendar: Calendar = .current,
        selected: @Sendable (Set<UUID>) async -> Bool
    ) async throws -> MeetingLibraryResult {
        do {
            return try await write(request, meetings: meetings, indexWrite: indexWrite, now: now, calendar: calendar, selected: selected)
        } catch let MeetingSummaryError.failed(failure) {
            throw MeetingAnswerError.failed(failure)
        }
    }

    private func write(
        _ request: MeetingLibraryRequest,
        meetings: [MeetingLibraryMeeting],
        indexWrite: Int,
        now: Date,
        calendar: Calendar,
        selected: @Sendable (Set<UUID>) async -> Bool
    ) async throws -> MeetingLibraryResult {
        await index.wait(through: indexWrite)
        try Task.checkCancellation()
        let prompt = MeetingLibraryPrompt(request: request, now: now, calendar: calendar)
        let output = request.isRecipe ? MeetingRecipeWriter.recipeOutputTokens : MeetingAnswerWriter.answerOutputTokens
        let budget = MeetingSummaryWriter.budget(context: await model.contextTokens(), output: output)
        let required = try await model.tokens(in: prompt.request(meetings: []).text)
        guard required <= budget else { throw MeetingAnswerError.questionTooLong }

        let tagger = MeetingTerms.tagger()
        let dates = MeetingDateWords(in: prompt.searchText, now: now, calendar: calendar)
        let question = dates?.removed(from: prompt.searchText) ?? prompt.searchText
        let modelWords = try await MeetingAnswerWriter.searchWords(for: prompt.searchText, model: model).joined(separator: " ")
        let searchWords = dates?.removed(from: modelWords) ?? modelWords
        let byID = Dictionary(uniqueKeysWithValues: meetings.map { ($0.id, $0) })
        let candidates = await index.candidates(
            question: MeetingTerms.terms(in: question, tagger: tagger),
            searchWords: MeetingTerms.terms(in: searchWords, tagger: tagger),
            in: Set(byID.keys)
        )
        let counts = candidates.counts
        let ranked = rank(candidates.found, meetings: byID, in: dates?.interval)
        guard !ranked.isEmpty else {
            guard await selected([]) else { throw CancellationError() }
            AppLogger.shared.log(.info, "meeting library ask found no lines meetings=\(meetings.count)")
            return MeetingLibraryResult(result: MeetingAnswerResult(sentences: [], unreadableTimes: 0), read: [])
        }
        let groups = try await select(ranked, prompt: prompt, meetings: byID, room: min(MeetingAnswerWriter.maximumTranscriptTokens, budget - required), budget: budget)
        guard !groups.isEmpty else { throw MeetingAnswerError.meetingTooLong }
        let read = Set(groups.map(\.meeting.id))
        guard await selected(read) else { throw CancellationError() }

        let reply = try await model.reply(to: prompt.request(meetings: groups))
        let lines = groups.flatMap(\.askLines)
        let transcript = MeetingTerms(lines: lines.map(\.text))
        let all = Array(lines.indices)
        let check = MeetingAnswerCheck(
            lines: lines,
            transcript: transcript,
            kept: all,
            candidates: request.isRecipe
                ? all
                : MeetingAnswerRelevance(question: question, searchWords: searchWords, tagger: tagger)
                    .lines(all, of: transcript.lines, counts: counts),
            notes: MeetingTerms(lines: []),
            noteCandidates: [],
            meetings: Dictionary(uniqueKeysWithValues: groups.enumerated().map { ($0.offset + 1, $0.element.meeting.id) })
        )
        let result = check.result(of: reply)
        AppLogger.shared.log(.info, "meeting library ask answered meetings=\(groups.count) of=\(meetings.count) lines=\(lines.count) kept=\(result.answer.sentences.count)")
        return MeetingLibraryResult(
            result: result,
            read: read,
            lines: Dictionary(lines.map { ($0.id, $0.spoken) }, uniquingKeysWith: { first, _ in first })
        )
    }

    /// The found lines that score at least `MeetingLineSearch.cutoff` of the
    /// best one, as the windows of a meeting Ask, best first: by score, then
    /// the lines of meetings in the time that the question names, then in
    /// the index's order.
    private func rank(_ found: [MeetingIndex.Candidates.Found], meetings: [UUID: MeetingLibraryMeeting], in interval: DateInterval?) -> [MeetingIndexLine] {
        func named(_ line: MeetingIndexLine) -> Bool {
            guard let interval, let startedAt = meetings[line.meetingID]?.startedAt else { return false }
            return interval.start <= startedAt && startedAt < interval.end
        }
        let best = found.map(\.score).max() ?? 0
        return found.enumerated()
            .filter { $0.element.score >= MeetingLineSearch.cutoff * best }
            .map { (found: $0.element, named: named($0.element.line), order: $0.offset) }
            .sorted {
                if $0.found.score != $1.found.score { return $0.found.score > $1.found.score }
                if $0.named != $1.named { return $0.named }
                return $0.order < $1.order
            }
            .map(\.found.line)
    }

    /// Each ranked line with the lines around it, best first, while the
    /// estimate fits `room`; then, by the model's count, the last ones go
    /// until the transcript and the request fit. The meetings are in time
    /// order.
    private func select(_ ranked: [MeetingIndexLine], prompt: MeetingLibraryPrompt, meetings: [UUID: MeetingLibraryMeeting], room: Int, budget: Int) async throws -> [MeetingLibraryPrompt.Group] {
        let sample = ranked.map(\.text).joined(separator: "\n")
        let tokensPerCharacter = Double(try await model.tokens(in: sample)) / Double(max(1, sample.count))
        let windows = await index.windows(around: ranked, before: Self.linesBefore, after: Self.linesAfter)
        var kept = MeetingLineSearch.fit(windows, room: room) { Int((Double($0.text.count + 12) * tokensPerCharacter).rounded(.up)) }
        while !kept.isEmpty {
            let groups = Self.groups(Set(kept.joined()), meetings: meetings)
            if try await model.tokens(in: MeetingLibraryPrompt.transcript(groups, now: prompt.now, calendar: prompt.calendar)) <= MeetingAnswerWriter.maximumTranscriptTokens,
               try await model.tokens(in: prompt.request(meetings: groups).text) <= budget {
                return groups
            }
            kept.removeLast()
        }
        return []
    }

    private static func groups(_ lines: Set<MeetingIndexLine>, meetings: [UUID: MeetingLibraryMeeting]) -> [MeetingLibraryPrompt.Group] {
        Dictionary(grouping: lines, by: \.meetingID)
            .compactMap { id, lines in meetings[id].map { MeetingLibraryPrompt.Group(meeting: $0, lines: lines.sorted { $0.position < $1.position }) } }
            .sorted { $0.meeting.startedAt != $1.meeting.startedAt ? $0.meeting.startedAt < $1.meeting.startedAt : $0.meeting.id.uuidString < $1.meeting.id.uuidString }
    }
}

/// The request of Ask your meetings.
struct MeetingLibraryPrompt {
    static let notSaid = "Your meetings do not say."
    static let noMeetings = "No meetings to ask yet."

    /// The lines of one meeting that the model reads, in order.
    struct Group {
        let meeting: MeetingLibraryMeeting
        let lines: [MeetingIndexLine]

        var askLines: [MeetingAskLine] {
            lines.map { line in
                MeetingAskLine(
                    meetingID: line.meetingID,
                    id: line.segmentID,
                    track: line.track,
                    audioStart: line.audioStart,
                    seconds: line.seconds,
                    speaker: meeting.speakerLabels?.label(line.track),
                    text: line.text
                )
            }
        }
    }

    let request: MeetingLibraryRequest
    let now: Date
    let calendar: Calendar

    /// The words that find the lines: the question, or the recipe's
    /// instructions.
    var searchText: String {
        switch request {
        case let .question(question): question
        case let .recipe(recipe): recipe.instructions
        }
    }

    func request(meetings groups: [Group]) -> MeetingSummaryRequest {
        let block = """
        <meetings>
        \(Self.transcript(groups, now: now, calendar: calendar))
        </meetings>

        These are the parts of your meetings that share words with the request. "…" marks lines that are left out.
        Today is \(Self.date(now, calendar: calendar, year: true)).
        """
        let cite = "- After each fact, write the bracket of its line as the line shows it: the meeting's number and the time, such as [2 04:05], or [2 1:04:05] after one hour."
        switch request {
        case let .question(question):
            return MeetingSummaryRequest(
                kind: .answer,
                instructions: "You answer a question about the user's meetings from parts of their transcripts.",
                input: """
                \(block)

                Question: \(question)

                Rules:
                - Answer only from the meetings. Do not guess.
                - Answer in at most 3 short sentences.
                - When the meetings do not answer the question, write only: \(Self.notSaid)
                \(cite)
                - Write the answer in the language of the question.
                """
            )
        case let .recipe(recipe):
            return MeetingSummaryRequest(
                kind: .recipe,
                instructions: "You follow the user's instructions on parts of their meetings' transcripts.",
                input: """
                \(block)

                <instructions>
                \(recipe.instructions)
                </instructions>

                Rules:
                - Use only the meetings. Do not guess.
                - Write one fact on each line.
                - When the meetings have nothing for the instructions, write only: \(Self.notSaid)
                \(cite)
                """
            )
        }
    }

    /// Each meeting as "Meeting 2: Weekly product sync, 18 Dec" (with the
    /// year when it is not the year of `now`), then its lines as "[2 04:05]
    /// Them: text", with "…" where lines are left out. The model copies the
    /// bracket of a line as its cite.
    static func transcript(_ groups: [Group], now: Date, calendar: Calendar) -> String {
        groups.enumerated().map { number, group in
            let startedAt = group.meeting.startedAt
            var text = ["Meeting \(number + 1): \(group.meeting.title), \(date(startedAt, calendar: calendar, year: !calendar.isDate(startedAt, equalTo: now, toGranularity: .year)))"]
            var previous: Int?
            for (indexed, line) in zip(group.lines, group.askLines) {
                if indexed.position != (previous.map { $0 + 1 } ?? 0) {
                    text.append("…")
                }
                text.append("[\(number + 1) \(MeetingTranscript.clock(Double(line.seconds)))] " + line.spoken)
                previous = indexed.position
            }
            return text.joined(separator: "\n")
        }
        .joined(separator: "\n\n")
    }

    private static func date(_ date: Date, calendar: Calendar, year: Bool) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = year ? "d MMM yyyy" : "d MMM"
        return formatter.string(from: date)
    }
}

/// The time that the date words of a question name: "today", "yesterday",
/// "this week", "last week", "this month", "last month". English only.
struct MeetingDateWords {
    let interval: DateInterval

    /// The time of the first date words of the list that the question holds.
    init?(in question: String, now: Date, calendar: Calendar) {
        guard let (_, component, back) = Self.phrases.first(where: { question.range(of: Self.pattern($0.words), options: [.regularExpression, .caseInsensitive]) != nil }),
              let date = calendar.date(byAdding: component, value: -back, to: now),
              let interval = calendar.dateInterval(of: component, for: date)
        else { return nil }
        self.interval = interval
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
