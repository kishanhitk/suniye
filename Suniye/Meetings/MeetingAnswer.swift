import Foundation
import SuniyeAnalytics

/// One transcript line that an Ask reads.
struct MeetingAskLine: Equatable, Sendable {
    let meetingID: UUID
    let id: UUID
    let track: MeetingTrack
    let audioStart: Int
    /// The time that the page shows for the line.
    let seconds: Int
    /// Nil when the transcript does not say who speaks.
    let speaker: String?
    let text: String

    /// "Them: text".
    var spoken: String {
        (speaker.map { "\($0): " } ?? "") + text
    }
}

/// What the page shows about the meeting itself.
struct MeetingAskFacts: Equatable, Sendable {
    let title: String
    let startedAt: Date
    /// Nil while the meeting records.
    let length: TimeInterval?
    /// Nil while the meeting records.
    let endedAt: Date?
    /// The names of the event's people without the user. Only a model on the
    /// Mac may read them.
    var invited: [String]

    /// Sentences: a small model copies "Date: ..." lines as they are.
    var text: String {
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "EEEE, d MMMM yyyy, 'at' h:mm a"
        var text = "\(titleText) It started on \(date.string(from: startedAt))"
        if let length {
            text += ", and took \(MeetingDurationText.text(length))"
        }
        text += "."
        if !invited.isEmpty {
            let more = invited.count - Self.shownInvited
            text += " Invited: " + invited.prefix(Self.shownInvited).joined(separator: ", ") + (more > 0 ? " and \(more) more." : ".")
        }
        return text
    }

    var titleText: String {
        "The meeting is called \"\(title)\"."
    }

    private static let shownInvited = 20
}

struct MeetingAskInput: Sendable {
    var facts: MeetingAskFacts
    /// In time order.
    let lines: [MeetingAskLine]
    /// The plain lines of the user's notes.
    var notes: [String]
    let speakerLabels: MeetingSpeakerLabels?
    /// For Ask your meetings, the prompt shows the date in place of a day
    /// word of a line or of the notes (`MeetingTime.dated`). Nil on the
    /// meeting's page, which shows the day of the meeting.
    var asked: Asked?

    struct Asked: Sendable {
        let now: Date
        let calendar: Calendar
    }

    /// `text` of the meeting as the prompt shows it.
    func shown(_ text: String) -> String {
        asked.map { MeetingTime.dated(text, startedAt: facts.startedAt, endedAt: facts.endedAt, now: $0.now, calendar: $0.calendar) } ?? text
    }
}

extension MeetingAskInput {
    /// The meeting as its page shows it: `segments` with the page's times and
    /// speakers, and `notes` as Markdown.
    init(segments: [MeetingSegment], record: MeetingRecord, notes: String) {
        let timeline = MeetingTimeline(pauses: record.pauses)
        let labels = record.speakerLabels
        self.init(
            facts: MeetingAskFacts(
                title: record.title,
                startedAt: record.startedAt,
                length: record.meetingLength,
                endedAt: record.endedAt,
                invited: record.event?.others.map(\.name) ?? []
            ),
            lines: segments.map { segment in
                MeetingAskLine(
                    meetingID: record.id,
                    id: segment.id,
                    track: segment.track,
                    audioStart: segment.audioStart,
                    seconds: Int(timeline.wallSeconds(forSample: segment.audioStart).rounded(.down)),
                    speaker: labels?.label(segment),
                    text: segment.text
                )
            },
            notes: MarkdownPlainText.lines(of: notes, headings: true),
            speakerLabels: labels
        )
    }

    /// The lines that start at most this much before the last line are what
    /// somebody "just said".
    private static let justNowSeconds = 30

    /// What was said just now, in a meeting that still records: the last
    /// lines, with the last line of the others.
    var justNow: [Int] {
        guard facts.length == nil, let last = lines.last?.seconds else { return [] }
        let lastOfOthers = lines.lastIndex { $0.track == .them }
        return lines.indices.filter { lines[$0].seconds >= last - Self.justNowSeconds || $0 == lastOfOthers }
    }

    /// The lines that start at most `seconds` before the last line, without the
    /// notes: no note has a time.
    func last(seconds: Int) -> MeetingAskInput {
        let start = (lines.last?.seconds ?? 0) - seconds
        return MeetingAskInput(facts: facts, lines: lines.filter { $0.seconds >= start }, notes: [], speakerLabels: speakerLabels, asked: asked)
    }

    /// The input that a model gets: a hosted model gets no attendee names.
    func shown(namesAttendees: Bool) -> MeetingAskInput {
        guard !namesAttendees else { return self }
        var input = self
        input.facts.invited = []
        return input
    }
}

enum MeetingAskRequest: Codable, Equatable, Sendable {
    case question(String)

    /// The text that the answer shows above itself.
    var title: String {
        switch self {
        case let .question(question): question
        }
    }
}

struct MeetingAnswer: Codable, Equatable, Sendable {
    struct Cite: Codable, Equatable, Sendable {
        let meetingID: UUID
        let line: UUID
        /// The line's time as the page showed it.
        let seconds: Int
        /// A line that "Transcribe Again" gave a new ID is the line with the
        /// same track, start and text.
        let track: MeetingTrack
        let audioStart: Int
        let textDigest: String

        init(_ line: MeetingAskLine) {
            meetingID = line.meetingID
            self.line = line.id
            seconds = line.seconds
            track = line.track
            audioStart = line.audioStart
            textDigest = MeetingTextDigest.text(line.text)
        }

        /// The line in `segments`, also after a new transcript; nil when the
        /// line is not there any more.
        func segment(in segments: [MeetingSegment]) -> MeetingSegment? {
            segments.first { $0.id == line }
                ?? segments.first { $0.track == track && $0.audioStart == audioStart && MeetingTextDigest.text($0.text) == textDigest }
        }
    }

    struct Sentence: Codable, Equatable, Sendable {
        /// Where a sentence starts, as the model wrote it.
        enum Start: String, Codable, Sendable {
            case sameLine
            case line
            /// A list item.
            case item
            /// The title of a meeting above its items; its link opens the
            /// meeting's summary.
            case meeting
            /// One kind of item of the meeting above: "Decisions".
            case section
        }

        /// What a link of a sentence opens.
        enum Target: Equatable {
            case line(Cite)
            /// The Summary tab of the meeting.
            case summary(UUID)

            var meetingID: UUID {
                switch self {
                case let .line(cite): cite.meetingID
                case let .summary(meeting): meeting
                }
            }

            /// "00:47", or "Summary".
            var label: String {
                switch self {
                case let .line(cite): cite.time
                case .summary: "Summary"
                }
            }
        }

        /// The model's words, without its time.
        let text: String
        /// Nil when no transcript line is behind the sentence, such as a fact
        /// from the notes.
        let cite: Cite?
        /// Of Ask your meetings: the meeting whose summary holds the fact.
        /// Nil when `cite` is set.
        let summaryOf: UUID?
        let start: Start

        init(text: String, cite: Cite?, summaryOf: UUID? = nil, start: Start) {
            self.text = text
            self.cite = cite
            self.summaryOf = summaryOf
            self.start = start
        }

        var target: Target? {
            cite.map(Target.line) ?? summaryOf.map(Target.summary)
        }
    }

    /// Empty when the model found no answer.
    let sentences: [Sentence]
    /// The model read only some lines of the transcript. Nil in an answer of
    /// an earlier version.
    var isFromPart: Bool?
}

enum MeetingAnswerError: Error, Equatable {
    /// The question and the rules alone do not fit the model's context.
    case questionTooLong
    /// The notes, or the lines that the question is about, do not fit.
    case meetingTooLong
    /// Ask your meetings could not read the search index.
    case searchFailed
    case failed(MeetingSummaryFailure)
}

/// Answers a question about one meeting. The model alone decides if the
/// meeting answers it. A small model misses facts in a long text, so of a
/// long transcript it reads the lines that share words with the question.
/// A question that names no subject, such as "What did we decide?", is about
/// the whole meeting: it reads the whole transcript, in parts when it does not
/// fit one request. "What did I miss?" and "Summarize this meeting" get the
/// main points of each part.
actor MeetingAnswerWriter {
    static let answerOutputTokens = 400
    static let searchWordsOutputTokens = 60
    /// The found lines of one request fill at most this many tokens, also
    /// when the context holds more: the eval answered better from fewer
    /// lines.
    static let maximumFoundTokens = 2_000
    /// With less room than this, a request holds too few lines to answer.
    private static let minimumFoundTokens = 500
    /// A small model reads a transcript of at most this size as a whole.
    private static let maximumWholeTokens = 7_000
    /// Of a longer transcript, one list of points holds mostly the first half.
    private static let maximumOneListTokens = 1_200
    /// The points of more parts take too long.
    private static let maximumLists = 6
    /// The minutes of a call that "What did I miss?" shows first.
    private static let newestSeconds = 5 * 60
    /// With less talk before them, one list tells the call.
    private static let minimumSecondsBeforeNewest = 2 * 60

    /// What an Ask reads: one request, or the transcript in parts.
    private enum Reading {
        case one(Selection)
        /// The question is about the whole meeting, and the whole
        /// transcript does not fit one request.
        case sections([MeetingAnswerPrompt.Part], transcriptTokens: Int)
    }

    /// What one request reads.
    private struct Selection {
        let part: MeetingAnswerPrompt.Part
        /// The found lines that did not fit into `part`.
        var rest: MeetingAnswerPrompt.Part?
        /// The model's words that helped to find the lines.
        var searchWords = ""
    }

    private let model: MeetingSummaryModel

    init(model: MeetingSummaryModel) {
        self.model = model
    }

    func answer(_ question: String, from input: MeetingAskInput) async throws -> MeetingAnswerResult {
        do {
            return try await write(question, from: input)
        } catch let MeetingSummaryError.failed(failure) {
            throw MeetingAnswerError.failed(failure)
        }
    }

    /// As `answer`, with the errors of the model as the model gives them.
    func write(_ question: String, from input: MeetingAskInput) async throws -> MeetingAnswerResult {
        // An Ask before the first words of a recording.
        guard !input.lines.isEmpty || !input.notes.isEmpty else {
            return MeetingAnswerResult(sentences: [], unreadableTimes: 0)
        }
        guard !model.readsWholeTranscript else {
            return try await answerFromMeeting(question, input: input)
        }
        let justNow = input.justNow
        switch MeetingAskMoment(question) {
        case .now:
            if let result = try await answer(question, fromJustNow: justNow, of: input) {
                return result
            }
            // A question about this moment of a recording keeps the last lines.
            return try await answerFromMeeting(question, input: input, justNow: justNow, readsParts: justNow.isEmpty)
        case let .last(seconds):
            return try await mainPoints(of: input.last(seconds: seconds))
        case .soFar:
            if input.facts.length == nil, let result = try await newestPointsFirst(of: input) {
                return result
            }
            return try await mainPoints(of: input)
        case .all:
            return try await mainPoints(of: input)
        case nil:
            return try await answerFromMeeting(question, input: input, justNow: justNow)
        }
    }

    /// The points of the whole transcript, in time order.
    private func mainPoints(of input: MeetingAskInput) async throws -> MeetingAnswerResult {
        let question = "What are the main points\(input.facts.length == nil ? " so far" : "")?"
        let prompt = MeetingAnswerPrompt(question: question, input: input, user: nil, addsToAnswers: model.addsToAnswers)
        let transcriptTokens = try await model.tokens(in: prompt.transcript)
        let counts = (transcriptTokens <= Self.maximumOneListTokens ? 1 : 2) ... Self.maximumLists
        if let parts = try await sections(of: prompt, counts: counts, transcriptTokens: transcriptTokens, budget: await budget(), request: prompt.points),
           let result = try await points(of: parts.map { (nil, $0) }, prompt: prompt) {
            return result
        }
        return try await answerFromMeeting(question, input: input)
    }

    /// The user missed the end of a call that still records, and a list of
    /// the whole call has few points of it. So the newest minutes come first,
    /// then as much of the talk before them as one request holds. Nil when
    /// one list tells the call, or when a reply fails.
    private func newestPointsFirst(of input: MeetingAskInput) async throws -> MeetingAnswerResult? {
        let start = input.lines.count - input.last(seconds: Self.newestSeconds).lines.count
        guard start > 0, input.lines[start].seconds - input.lines[0].seconds >= Self.minimumSecondsBeforeNewest else { return nil }
        let prompt = MeetingAnswerPrompt(question: "What are the main points so far?", input: input, user: nil, addsToAnswers: model.addsToAnswers).withoutNotes
        let budget = await budget()
        let newest = MeetingAnswerPrompt.Part.section(Array(start ..< input.lines.count), number: 2, of: 2)
        guard try await model.tokens(in: prompt.points(of: newest).text) <= budget else { return nil }
        let cost = Self.lineCost(prompt, transcriptTokens: try await model.tokens(in: prompt.transcript))
        var room = budget - (try await model.tokens(in: prompt.points(of: .section([], number: 1, of: 2)).text))
        var before = Self.lastLines(of: start, room: room, cost: cost)
        while !before.isEmpty, try await model.tokens(in: prompt.points(of: .section(before, number: 1, of: 2)).text) > budget {
            room = room * 9 / 10
            before = Self.lastLines(of: start, room: room, cost: cost)
        }
        guard let first = before.first else { return nil }
        let from = first == 0 ? "" : ", from \(MeetingTranscript.clock(Double(input.lines[first].seconds)))"
        return try await points(of: [("Last \(Self.newestSeconds / 60) minutes", newest), ("Before that\(from)", .section(before, number: 1, of: 2))], prompt: prompt)
    }

    /// The points of each part, below its heading when more than one part has
    /// points. No request joins them: a small model keeps mostly the points of
    /// the first part. Nil when a reply holds no complete sentence.
    private func points(of parts: [(heading: String?, part: MeetingAnswerPrompt.Part)], prompt: MeetingAnswerPrompt) async throws -> MeetingAnswerResult? {
        let check = MeetingAnswerCheck(prompt.input, question: prompt.question, searchWords: "", facts: prompt.input.facts.titleText)
        var lists: [(heading: String?, points: [MeetingAnswerResult.Sentence])] = []
        var unreadableTimes = 0
        do {
            for (heading, part) in parts {
                let result = try await checkedReply(to: prompt.points(of: part), reading: part, of: prompt, check: check).points(MeetingAnswerPrompt.pointCount(of: part))
                unreadableTimes += result.unreadableTimes
                if !MeetingAnswerCheck.isRefusal(result) {
                    lists.append((heading, result.sentences))
                }
            }
        } catch let MeetingSummaryError.failed(failure) where [.truncated, .empty].contains(failure) {
            AppLogger.shared.log(.info, "meeting ask lists no points: the reply of a part failed (\(failure))")
            return nil
        }
        var sentences: [MeetingAnswerResult.Sentence] = []
        for (heading, points) in lists {
            if let heading, lists.count > 1 {
                sentences.append(MeetingAnswerResult.Sentence(text: heading, outcome: .noLine, start: .section))
            }
            sentences += points
        }
        return MeetingAnswerResult(sentences: sentences, unreadableTimes: unreadableTimes)
    }

    /// Nil when what was said just now does not answer the question.
    private func answer(_ question: String, fromJustNow justNow: [Int], of input: MeetingAskInput) async throws -> MeetingAnswerResult? {
        let prompt = MeetingAnswerPrompt(question: question, input: input, user: nil, addsToAnswers: model.addsToAnswers).withoutNotes
        let part = MeetingAnswerPrompt.Part.end(justNow)
        guard !justNow.isEmpty, try await model.tokens(in: prompt.answer(from: part).text) <= budget() else { return nil }
        let result = try await checkedReply(to: prompt.answer(from: part), reading: part, of: prompt, check: MeetingAnswerCheck(prompt.input, question: question, searchWords: ""))
        return MeetingAnswerCheck.isRefusal(result) ? nil : result
    }

    private func answerFromMeeting(_ question: String, input: MeetingAskInput, justNow: [Int] = [], readsParts: Bool = true) async throws -> MeetingAnswerResult {
        let user = model.namesUser ? MeetingAskUser(question: question, input: input) : nil
        let prompt = MeetingAnswerPrompt(question: question, input: input, user: user, addsToAnswers: model.addsToAnswers, justNow: justNow)
        let budget = await budget()
        let selection: Selection
        switch try await select(prompt, budget: budget, readsParts: readsParts) {
        case let .one(one):
            selection = one
        case let .sections(parts, transcriptTokens):
            if let result = try await answerFromSections(parts, prompt: prompt, budget: budget) {
                return result
            }
            selection = try await selectFound(prompt, transcriptTokens: transcriptTokens, budget: budget)
        }
        let check = MeetingAnswerCheck(input, question: question, searchWords: selection.searchWords)
        let first = try await checkedReply(to: prompt.answer(from: selection.part), reading: selection.part, of: prompt, check: check)
        // A refusal of a large model is right too often for one more request.
        guard MeetingAnswerCheck.isRefusal(first), !model.readsWholeTranscript, check.asksAgain(about: selection.part) else { return first }
        return try await answerAfterRefusal(selection, prompt: prompt, check: check, budget: budget) ?? first
    }

    /// The tokens that a request may have.
    private func budget() async -> Int {
        MeetingSummaryWriter.budget(context: await model.contextTokens(), output: Self.answerOutputTokens)
    }

    private func checkedReply(to request: MeetingSummaryRequest, reading part: MeetingAnswerPrompt.Part, of prompt: MeetingAnswerPrompt, check: MeetingAnswerCheck) async throws -> MeetingAnswerResult {
        let lines = prompt.lines(of: part)
        let reply = try await model.reply(to: request)
        let result = try check.result(of: prompt.shown(reply), read: lines)
        log(result, lines: lines.count, of: prompt.lines.count)
        return result
    }

    /// Reads the same lines once more, then the found lines that did not fit.
    /// Nil when the model refuses again.
    private func answerAfterRefusal(_ selection: Selection, prompt: MeetingAnswerPrompt, check: MeetingAnswerCheck, budget: Int) async throws -> MeetingAnswerResult? {
        for part in [selection.part, selection.rest].compactMap({ $0 }) {
            let lines = prompt.lines(of: part)
            let request = prompt.answerAfterRefusal(from: part)
            guard try await model.tokens(in: request.text) <= budget else { continue }
            AppLogger.shared.log(.info, "meeting ask runs again after a refusal lines=\(lines.count)")
            do {
                let answers = MeetingAnswerPrompt.answers(in: try await model.reply(to: request))
                if let result = try check.resultAfterRefusal(of: prompt.shown(answers), read: lines) {
                    log(result, lines: lines.count, of: prompt.lines.count)
                    return result
                }
            } catch let MeetingSummaryError.failed(failure) where [.truncated, .empty].contains(failure) {
                continue
            }
        }
        return nil
    }

    /// The whole transcript when it fits and the model reads it well or the
    /// question names no subject, else a part of it, or all parts when the
    /// question is about the whole meeting.
    private func select(_ prompt: MeetingAnswerPrompt, budget: Int, readsParts: Bool) async throws -> Reading {
        let transcriptTokens = try await model.tokens(in: prompt.transcript)
        let isAboutWholeMeeting = MeetingQuestionScope.namesNoSubject(prompt.question, tagger: MeetingTerms.tagger())
        if model.readsWholeTranscript || isAboutWholeMeeting || transcriptTokens <= Self.maximumWholeTokens {
            // Near the budget, the whole transcript is worth more than a
            // repeat of its last lines.
            for repeatsJustNow in prompt.justNow.isEmpty ? [false] : [true, false] {
                let part = MeetingAnswerPrompt.Part.whole(repeatsJustNow: repeatsJustNow)
                if try await model.tokens(in: prompt.answer(from: part).text) <= budget {
                    return .one(Selection(part: part))
                }
            }
            // More parts take too long for an answer with a join.
            if isAboutWholeMeeting, readsParts, let parts = try await sections(of: prompt, counts: 2 ... 2, transcriptTokens: transcriptTokens, budget: budget, request: prompt.answer) {
                return .sections(parts, transcriptTokens: transcriptTokens)
            }
        }
        return .one(try await selectFound(prompt, transcriptTokens: transcriptTokens, budget: budget))
    }

    /// The found lines, in the room that a request has for them.
    private func selectFound(_ prompt: MeetingAnswerPrompt, transcriptTokens: Int, budget: Int) async throws -> Selection {
        guard try await model.tokens(in: prompt.withoutNotes.answer(from: .found([])).text) + Self.minimumFoundTokens <= budget else {
            throw MeetingAnswerError.questionTooLong
        }
        let cost = Self.lineCost(prompt, transcriptTokens: transcriptTokens)
        let maximumTokens = Self.maximumFoundTokens + prompt.justNow.map(cost).reduce(0, +)
        let room = min(maximumTokens, budget - (try await model.tokens(in: prompt.answer(from: .found([])).text)))
        return try await selectPart(of: prompt, room: room, budget: budget, cost: cost)
    }

    /// The tokens of a line, estimated from the tokens of the whole
    /// transcript.
    private static func lineCost(_ prompt: MeetingAnswerPrompt, transcriptTokens: Int) -> (Int) -> Int {
        let tokensPerCharacter = Double(transcriptTokens) / Double(max(1, prompt.transcript.count))
        return { line in Int((Double(prompt.lines[line].count + 1) * tokensPerCharacter).rounded(.up)) }
    }

    /// The question about each part of the transcript, in time order, then
    /// one answer from the answers of the parts. Nil when the reply of a part
    /// or of the join holds no complete sentence, or the join does not fit.
    private func answerFromSections(_ sections: [MeetingAnswerPrompt.Part], prompt: MeetingAnswerPrompt, budget: Int) async throws -> MeetingAnswerResult? {
        let check = MeetingAnswerCheck(prompt.input, question: prompt.question, searchWords: "")
        do {
            var answers: [MeetingAnswerResult] = []
            var unreadableTimes = 0
            for part in sections {
                let result = try await checkedReply(to: prompt.answer(from: part), reading: part, of: prompt, check: check)
                unreadableTimes += result.unreadableTimes
                if !MeetingAnswerCheck.isRefusal(result) {
                    answers.append(result)
                }
            }
            guard answers.count > 1 else {
                return MeetingAnswerResult(sentences: answers.first?.sentences ?? [], unreadableTimes: unreadableTimes)
            }
            guard let joined = try await join(answers, prompt: prompt, check: check, budget: budget) else {
                AppLogger.shared.log(.info, "meeting ask reads found lines: the join of the parts does not fit")
                return nil
            }
            return MeetingAnswerResult(sentences: joined.sentences, unreadableTimes: unreadableTimes + joined.unreadableTimes)
        } catch let MeetingSummaryError.failed(failure) where [.truncated, .empty].contains(failure) {
            AppLogger.shared.log(.info, "meeting ask reads found lines: a reply of the parts failed (\(failure))")
            return nil
        }
    }

    /// The transcript in the fewest of `counts` consecutive parts of about the
    /// same size whose `request` fits, with the notes in the last part. Nil
    /// when none of them fit.
    private func sections(
        of prompt: MeetingAnswerPrompt,
        counts: ClosedRange<Int>,
        transcriptTokens: Int,
        budget: Int,
        request: (MeetingAnswerPrompt.Part) -> MeetingSummaryRequest
    ) async throws -> [MeetingAnswerPrompt.Part]? {
        let empty = try await model.tokens(in: request(.section([], number: 1, of: 2)).text)
        let notes = max(0, try await model.tokens(in: request(.section([], number: 2, of: 2)).text) - empty)
        let costs = prompt.lines.indices.map(Self.lineCost(prompt, transcriptTokens: transcriptTokens))
        for count in counts where count <= costs.count && transcriptTokens + notes <= count * (budget - empty) {
            let sections = Self.sections(count, costs: costs, notes: notes)
            var fit = true
            for section in sections where fit {
                fit = try await model.tokens(in: request(section).text) <= budget
            }
            if fit { return sections }
        }
        return nil
    }

    /// Each of the `count` parts holds at least one line.
    private static func sections(_ count: Int, costs: [Int], notes: Int) -> [MeetingAnswerPrompt.Part] {
        let total = costs.reduce(notes, +)
        var starts = [0]
        var used = 0
        for number in 1 ..< count {
            var line = starts[number - 1]
            repeat {
                used += costs[line]
                line += 1
            } while line < costs.count - (count - number) && used < total * number / count
            starts.append(line)
        }
        return zip(starts, starts.dropFirst() + [costs.count]).enumerated().map { index, lines in
            .section(Array(lines.0 ..< lines.1), number: index + 1, of: count)
        }
    }

    /// One answer from the answers of the parts. It can cite only the lines
    /// that those answers cite. Nil when the request does not fit.
    private func join(_ answers: [MeetingAnswerResult], prompt: MeetingAnswerPrompt, check: MeetingAnswerCheck, budget: Int) async throws -> MeetingAnswerResult? {
        let request = prompt.join(answers)
        guard try await model.tokens(in: request.text) <= budget else { return nil }
        let cited = Set(answers.flatMap { $0.sentences.compactMap(\.cite?.line) })
        let read = prompt.input.lines.indices.filter { cited.contains(prompt.input.lines[$0].id) }
        let result = try check.result(of: prompt.shown(try await model.reply(to: request)), read: read)
        log(result, lines: read.count, of: prompt.lines.count)
        return result
    }

    /// The lines that share words with the question, or the end of the
    /// transcript when no line does. `cost` estimates the tokens of a line,
    /// so the model's own count decides if they fit.
    private func selectPart(of prompt: MeetingAnswerPrompt, room: Int, budget: Int, cost: (Int) -> Int) async throws -> Selection {
        guard room >= Self.minimumFoundTokens else {
            throw MeetingAnswerError.meetingTooLong
        }
        let searchWords = try await Self.searchWords(for: prompt.question, model: model).joined(separator: " ")
        let windows = Self.windows(for: prompt, searchWords: searchWords)
        var room = room
        while room >= Self.minimumFoundTokens {
            let found = Set(MeetingLineSearch.fit(windows, room: room, cost: cost).joined())
            let part = found.isEmpty ? .end(Self.lastLines(of: prompt.lines.count, room: room, cost: cost)) : MeetingAnswerPrompt.Part.found(found.sorted())
            if try await model.tokens(in: prompt.answer(from: part).text) <= budget {
                let others = windows.map { $0.filter { !found.contains($0) } }
                let rest = Set(MeetingLineSearch.fit(others, room: room, cost: cost).joined()).sorted()
                return Selection(part: part, rest: rest.isEmpty ? nil : .found(rest), searchWords: searchWords)
            }
            room = room * 3 / 4
        }
        throw MeetingAnswerError.meetingTooLong
    }

    /// The windows of lines that share words with the question or with the
    /// model's search words, best first, after what was said just now.
    private static func windows(for prompt: MeetingAnswerPrompt, searchWords: String) -> [[Int]] {
        let tagger = MeetingTerms.tagger()
        let transcript = MeetingTerms(lines: prompt.input.lines.map(\.text))
        let wanted = MeetingLineSearch.wanted(
            question: MeetingTerms.terms(in: prompt.question, tagger: tagger),
            searchWords: MeetingTerms.terms(in: searchWords, tagger: tagger),
            in: transcript
        )
        let found = MeetingLineSearch.windows(for: wanted, in: transcript).map { Array($0.lines) }
        return found.isEmpty || prompt.justNow.isEmpty ? found : [prompt.justNow] + found
    }

    /// As many of the last lines as `room` holds.
    private static func lastLines(of count: Int, room: Int, cost: (Int) -> Int) -> [Int] {
        var used = 0
        let lines = (0 ..< count).reversed().prefix { line in
            used += cost(line)
            return used <= room
        }
        return lines.reversed()
    }

    /// The search words of the model. Without them, the question's own words
    /// search.
    static func searchWords(for question: String, model: MeetingSummaryModel) async throws -> [String] {
        guard let reply = try await words(for: MeetingAnswerPrompt.searchWords(question), model: model) else { return [] }
        return reply
            .components(separatedBy: CharacterSet(charactersIn: ",\n"))
            .map { $0.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "-*•.\"'"))) }
            .filter { !$0.isEmpty && !$0.lowercased().contains(refusal) }
    }

    /// The reply to a request for words that only help an Ask. Nil when the
    /// model did not finish it, did not write it, or refused it, as Apple's
    /// model can: that does not stop the Ask.
    static func words(for request: MeetingSummaryRequest, model: MeetingSummaryModel) async throws -> String? {
        do {
            let reply = try await model.reply(to: request)
            guard !reply.isEmpty else { throw MeetingSummaryError.failed(.empty) }
            return reply
        } catch let MeetingSummaryError.failed(failure) where [.timeout, .truncated, .empty, .modelError].contains(failure) {
            AppLogger.shared.log(.info, "meeting ask goes on without words kind=\(request.kind) failure=\(failure.rawValue)")
            return nil
        }
    }

    /// A model that finds no search words can write "The transcript does not
    /// say who owns it." in their place.
    private static let refusal = /\b(?:(?:transcript|meetings?|notes|conversation|text|it|they)\s+(?:does|do|did)(?: not|n't)(?: \w+ly)? (?:say|mention|contain|include|specify|state|have|tell|answer|indicate|provide)|i (?:cannot|can't|could not|couldn't|do not|don't) (?:find|answer|tell|determine|have|see|know)|no (?:information|mention|details?)|(?:is|are|was|were)(?: not|n't)(?: \w+ly)? (?:mentioned|discussed|stated|specified|said|given))\b/

    /// Kinds and counts only: app.log goes into diagnostic reports.
    private func log(_ result: MeetingAnswerResult, lines: Int, of total: Int) {
        var counts: [String: Int] = [:]
        for sentence in result.sentences {
            counts[sentence.outcome.logName, default: 0] += 1
        }
        let outcomes = counts.keys.sorted().map { "\($0)=\(counts[$0] ?? 0)" }.joined(separator: " ")
        AppLogger.shared.log(.info, "meeting ask answered lines=\(lines) of=\(total) unreadable_times=\(result.unreadableTimes) \(outcomes)")
    }
}

/// The requests of an Ask about one meeting. The sources come before the
/// question, so that a model that keeps its last prompt reads only what
/// follows the transcript of the next Ask, and the rules come last: a small
/// model follows what it read last. The last rule is the one about a question
/// that the meeting does not answer: when other rules follow it, the local
/// model often writes another fact in place of the phrase.
struct MeetingAnswerPrompt {
    /// What a request holds of the transcript.
    enum Part {
        /// `repeatsJustNow`: what was said just now stands next to the
        /// question too, because a small model does not find it.
        case whole(repeatsJustNow: Bool)
        /// Lines that share words with the question.
        case found([Int])
        /// The last lines.
        case end([Int])
        /// Part `number` of the `count` consecutive parts of the transcript.
        /// Only the last part shows the notes, so that a fact of the notes
        /// shows once.
        case section([Int], number: Int, of: Int)
    }

    static let notSaid = "This meeting does not say."

    let question: String
    let input: MeetingAskInput
    let user: MeetingAskUser?
    /// Of the model that answers.
    let addsToAnswers: Bool
    /// The lines that were said just now.
    let justNow: [Int]
    /// Each line as the model reads it.
    let lines: [String]

    init(question: String, input: MeetingAskInput, user: MeetingAskUser?, addsToAnswers: Bool, justNow: [Int] = []) {
        self.question = question
        self.input = input
        self.user = user
        self.addsToAnswers = addsToAnswers
        self.justNow = justNow
        lines = input.lines.map { Self.line($0, of: input, user: user) }
    }

    var withoutNotes: MeetingAnswerPrompt {
        var input = input
        input.notes = []
        return MeetingAnswerPrompt(question: question, input: input, user: user, addsToAnswers: addsToAnswers, justNow: justNow)
    }

    var transcript: String {
        lines.joined(separator: "\n")
    }

    /// One answer from the checked answers of the parts of the transcript.
    /// Each fact keeps the time of its line, so the check finds the line.
    func join(_ answers: [MeetingAnswerResult]) -> MeetingSummaryRequest {
        let parts = answers.enumerated().map { index, answer in
            "Part \(index + 1):\n" + answer.sentences.map { sentence in
                sentence.text + (sentence.cite.map { " " + Self.time($0.seconds) } ?? "")
            }.joined(separator: "\n")
        }
        return MeetingSummaryRequest(
            kind: .answer,
            instructions: "You join the answers about the parts of a meeting into one answer.",
            input: """
            <meeting>
            \(input.facts.text)
            </meeting>

            <answers>
            \(parts.joined(separator: "\n\n"))
            </answers>

            Each answer above answers the question about one part of the transcript, in time order. In <answers>, "you" is the person who asks the question.

            Question: \(question)

            Rules:
            - Answer only from the facts in <answers>. Do not add facts.
            - Answer the question directly and stop. Write at most 5 short sentences. Use a list when the answer has more than 2 items.
            - Leave out a fact that repeats another one. When a later part changes a fact, keep the later one.
            - After each fact, write its time in square brackets as <answers> shows it: [mm:ss].
            - Write the answer in the language of the question.
            """
        )
    }

    static func searchWords(_ question: String) -> MeetingSummaryRequest {
        MeetingSummaryRequest(
            kind: .searchWords,
            instructions: "You write search words for a question about a meeting transcript.",
            input: """
            Question: \(question)

            Write up to 8 words that a speaker in the meeting could have said about this: the question's key words and other words with the same meaning. Write them on one line, separated by commas. Write nothing else.
            """
        )
    }

    func lines(of part: Part) -> [Int] {
        switch part {
        case .whole: Array(lines.indices)
        case let .found(kept), let .end(kept), let .section(kept, _, _): kept
        }
    }

    func answer(from part: Part) -> MeetingSummaryRequest {
        request(part, question: user?.question ?? question, facts: input.facts.text, lastRules: Self.notSaidRule)
    }

    /// The main points of a part. A small model counts the day and the invited
    /// people among them, so this request holds only the title.
    func points(of part: Part) -> MeetingSummaryRequest {
        request(part, question: "What are the \(Self.pointCount(of: part)) most important points?", facts: input.facts.titleText, lastRules: Self.notSaidRule)
    }

    /// About 10 points for the whole transcript, but 2 to 5 for each part.
    static func pointCount(of part: Part) -> Int {
        guard case let .section(_, _, count) = part else { return 5 }
        return min(5, max(2, (10 + count - 1) / count))
    }

    private static let notSaidRule = "- When the meeting does not answer the question, write only: \(notSaid)"

    /// A small model often refuses when the question has other words than the
    /// line with its answer. Here it copies the closest line first. Broad
    /// questions get worse answers from this form, so `answer(from:)` runs
    /// before it.
    func answerAfterRefusal(from part: Part) -> MeetingSummaryRequest {
        request(part, question: user?.question ?? question, facts: input.facts.text, lastRules: """
        - First write "Line:" and copy the line of the transcript\(input.notes.isEmpty ? "" : " or the notes") that comes closest to an answer. Then write "Answer:" and the answer.
        - When the meeting does not answer the question, write only this as the answer: \(Self.notSaid)
        """)
    }

    /// The answers of a reply to `answerAfterRefusal`, without the lines that
    /// the model copied. It can write more than one line and answer, and a
    /// line can hold "Answer:" too.
    static func answers(in reply: String) -> String {
        reply.components(separatedBy: "Line:")
            .compactMap { part in part.range(of: "Answer:", options: .backwards).map { String(part[$0.upperBound...]) } }
            .joined(separator: "\n")
    }

    /// A reply with "you" for the user.
    func shown(_ reply: String) -> String {
        user?.answer(reply) ?? reply
    }

    private func text(of part: Part) -> String {
        let what: String
        switch part {
        case .whole, .section(_, _, of: 1):
            return "<transcript>\n\(transcript)\n</transcript>"
        case let .found(kept):
            let hasLastLines = !justNow.isEmpty && kept.last == lines.indices.last
            what = "These are the parts of the transcript that share words with the question\(hasLastLines ? ", and the last lines" : "")."
        case .end:
            what = "This is the end of the transcript."
        case let .section(_, number, count):
            what = "This is part \(number) of the \(count) parts of the transcript."
        }
        let kept = lines(of: part)
        return """
        <transcript_parts>
        \(kept.isEmpty ? "(none)" : excerpt(kept))
        </transcript_parts>

        \(what) "…" marks lines that are left out.
        """
    }

    private func request(_ part: Part, question: String, facts: String, lastRules: String) -> MeetingSummaryRequest {
        let isEarlierSection = if case let .section(_, number, count) = part { number < count } else { false }
        let shownNotes = isEarlierSection ? [] : input.notes.map(input.shown)
        let hasNotes = !shownNotes.isEmpty
        let notes = hasNotes ? "\n\n<notes>\n\(shownNotes.joined(separator: "\n"))\n</notes>" : ""
        let repeatsJustNow = if case .whole(repeatsJustNow: true) = part { true } else { false }
        let lastLines = repeatsJustNow ? "\n\nThe meeting is still going on. This was said just now:\n<just_now>\n\(justNow.map { lines[$0] }.joined(separator: "\n"))\n</just_now>" : ""
        let liveRule = repeatsJustNow ? "\n- When the question is about what was just said, asks to repeat something, or asks what the talk is about now, answer only from <just_now>. When the user missed a part of the meeting and wants to catch up, give the main points of the whole transcript." : ""
        let length = addsToAnswers
            ? "A question about one fact needs one sentence. Other questions need at most 5 short sentences."
            : "Write at most 5 short sentences."
        let sources = hasNotes ? "the transcript, the facts in <meeting> and \(user.map { "\($0.name)'s" } ?? "the user's") notes" : "the transcript and the facts in <meeting>"
        return MeetingSummaryRequest(
            kind: .answer,
            instructions: "You answer a question about a meeting.",
            input: """
            <meeting>
            \(facts)
            </meeting>

            \(text(of: part))\(notes)\(lastLines)

            Question: \(question)

            Rules:
            - Answer only from \(sources). Do not guess.
            - Answer the question directly and stop. \(length) Use a list when the answer has more than 2 items.
            - When the question asks for advice, your view or a text such as an email, write it from what was said in the meeting.
            - After each fact, write the time of its transcript line in square brackets, as the line shows it: [mm:ss]. A fact from <meeting>\(hasNotes ? " or the notes" : "") gets no brackets.
            \(speakerRules)\(liveRule)
            - Write the answer in the language of the question.
            \(lastRules)
            """
        )
    }

    /// The lines of `kept` in time order, with "…" where lines are left out.
    private func excerpt(_ kept: [Int]) -> String {
        var rows: [String] = []
        var next = 0
        for index in kept {
            if index != next {
                rows.append("…")
            }
            rows.append(lines[index])
            next = index + 1
        }
        if next != lines.count {
            rows.append("…")
        }
        return rows.joined(separator: "\n")
    }

    /// "[04:05] User: text", and "[63:14]" after one hour: a small model
    /// copies "1:03:14" as "103:14".
    private static func line(_ line: MeetingAskLine, of input: MeetingAskInput, user: MeetingAskUser?) -> String {
        time(line.seconds) + " " + spoken(line, as: input.shown(line.text), speakerLabels: input.speakerLabels, user: user)
    }

    private static func time(_ seconds: Int) -> String {
        String(format: "[%02d:%02d]", seconds / 60, seconds % 60)
    }

    /// "User: text" for a line of a call, "Priya Shah: text" for an imported
    /// transcript, and the text alone for a meeting with no labels.
    static func spoken(_ line: MeetingAskLine, as text: String, speakerLabels: MeetingSpeakerLabels?, user: MeetingAskUser?) -> String {
        speaker(of: line, speakerLabels: speakerLabels, user: user).map { "\($0): " + text } ?? text
    }

    /// The label before the line's text; nil for a meeting with no labels.
    static func speaker(of line: MeetingAskLine, speakerLabels: MeetingSpeakerLabels?, user: MeetingAskUser?) -> String? {
        switch speakerLabels {
        case nil: nil
        case .named: line.speaker ?? MeetingSpeakerLabels.unknownSpeaker
        case .call: line.track == .you ? user?.name ?? Self.userLabel : others(speakerLabels)
        }
    }

    /// The labels of a call in the prompt. With the page's "You" and "Them",
    /// a small model gives the user's tasks to the wrong person and writes
    /// "Them will".
    static let userLabel = "User"
    static func others(_ speakerLabels: MeetingSpeakerLabels?) -> String {
        otherPerson(speakerLabels) ?? "Others"
    }

    /// The name of the one other person of a call; nil when the call's
    /// track shows as "Others".
    static func otherPerson(_ speakerLabels: MeetingSpeakerLabels?) -> String? {
        guard let them = speakerLabels?.them, them != MeetingTrack.them.speakerLabel else { return nil }
        return them
    }

    private var speakerRules: String {
        guard case .call = input.speakerLabels else {
            return MeetingSummaryPrompt.speakerRule(input.speakerLabels)
        }
        if let name = user?.name {
            return """
            - In a line of "\(name)", "I" is \(name) and "you" is another person. In a line of "Others", "I" is another person and "you" can be \(name).
            - When the question asks for the tasks of \(name), give only what \(name) said that \(name) will do and what another person asked \(name) to do. When there is no such task, say so. When the question asks for all tasks, give each task with the person who does it.
            - In the answer, write "\(name)" for \(name), and "they" or the name for another person. Never write "I", "you" or "Others". Never write "he", "she", "they", "him", "them", "his", "her" or "their" for \(name): write "\(name)" or "\(name)'s" again.
            """
        }
        let others = Self.others(input.speakerLabels)
        let (other, naming) = Self.otherPerson(input.speakerLabels).map { ($0, "\"\($0)\" for the other person. Never write \"the user\" or \"User\".") }
            ?? ("another person", "\"they\" or the name for another person. Never write \"the user\", \"User\" or \"Others\".")
        return """
        - "\(Self.userLabel)" asks the question. In a line of "\(Self.userLabel)", "I" is the user and "you" is \(other). In a line of "\(others)", "I" is \(other).
        - When the user asks for their own tasks, as in "What do I have to do?", give only what the user said that they will do and what \(other) asked the user to do. When there is no such task, say so. When the user asks for all tasks, give each task with the person who does it.
        - In the answer, write "you" for the user, and \(naming)
        """
    }
}
