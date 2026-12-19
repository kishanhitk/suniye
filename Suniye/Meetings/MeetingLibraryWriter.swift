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
        let questionTerms = MeetingTerms.terms(in: prompt.searchText, tagger: tagger)
        let searchWords = try await MeetingAnswerWriter.searchWords(for: prompt.searchText, model: model).joined(separator: " ")
        let wordTerms = MeetingTerms.terms(in: searchWords, tagger: tagger)
        let byID = Dictionary(uniqueKeysWithValues: meetings.map { ($0.id, $0) })
        let candidates = await index.candidates(question: questionTerms, searchWords: wordTerms, in: Set(byID.keys))
        let counts = candidates.counts
        let ranked = rank(candidates.found, meetings: byID, in: MeetingDateWords.interval(in: prompt.searchText, now: now, calendar: calendar))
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
                : MeetingAnswerRelevance(question: prompt.searchText, searchWords: searchWords, tagger: tagger)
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

    /// The found lines, best first: the lines of meetings in the time that
    /// the question names first, then by score.
    private func rank(_ found: [MeetingIndex.Candidates.Found], meetings: [UUID: MeetingLibraryMeeting], in interval: DateInterval?) -> [MeetingIndexLine] {
        func named(_ line: MeetingIndexLine) -> Bool {
            guard let interval, let startedAt = meetings[line.meetingID]?.startedAt else { return false }
            return interval.start <= startedAt && startedAt < interval.end
        }
        return found
            .map { (found: $0, named: named($0.line)) }
            .sorted { $0.named != $1.named ? $0.named : $0.found.score > $1.found.score }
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
enum MeetingDateWords {
    static func interval(in question: String, now: Date, calendar: Calendar) -> DateInterval? {
        let text = question.lowercased()
        func has(_ words: String) -> Bool {
            text.range(of: "\\b\(words)\\b", options: .regularExpression) != nil
        }
        func period(_ component: Calendar.Component, back: Int) -> DateInterval? {
            guard let date = calendar.date(byAdding: component, value: -back, to: now) else { return nil }
            return calendar.dateInterval(of: component, for: date)
        }
        if has("today") { return period(.day, back: 0) }
        if has("yesterday") { return period(.day, back: 1) }
        if has("this week") { return period(.weekOfYear, back: 0) }
        if has("last week") { return period(.weekOfYear, back: 1) }
        if has("this month") { return period(.month, back: 0) }
        if has("last month") { return period(.month, back: 1) }
        return nil
    }
}
