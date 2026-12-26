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
    /// The names of the event's people without the user. Only a model on the
    /// Mac may read them.
    var invited: [String]

    /// Sentences: a small model copies "Date: ..." lines as they are.
    var text: String {
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "EEEE, d MMMM yyyy, 'at' h:mm a"
        var text = "The meeting is called \"\(title)\". It started on \(date.string(from: startedAt))"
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

    private static let shownInvited = 20
}

struct MeetingAskInput: Sendable {
    var facts: MeetingAskFacts
    /// In time order.
    let lines: [MeetingAskLine]
    /// The plain lines of the user's notes.
    var notes: [String]
    let speakerLabels: MeetingSpeakerLabels?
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
        }

        /// The model's words, without its time.
        let text: String
        /// Nil when no transcript line is behind the sentence, such as a fact
        /// from the notes.
        let cite: Cite?
        let start: Start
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

    /// What an Ask reads.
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

    private func write(_ question: String, from input: MeetingAskInput) async throws -> MeetingAnswerResult {
        // An Ask before the first words of a recording.
        guard !input.lines.isEmpty || !input.notes.isEmpty else {
            return MeetingAnswerResult(sentences: [], unreadableTimes: 0)
        }
        guard !model.readsWholeTranscript else {
            return try await answer(question, fromMeeting: input, justNow: [])
        }
        let isRecording = input.facts.length == nil
        switch MeetingAskMoment(question, isRecording: isRecording) {
        case .now:
            if let result = try await answer(question, fromLastLinesOf: input) {
                return result
            }
        case .soFar:
            return try await answer("What are the main points\(isRecording ? " so far" : "")?", fromMeeting: input, justNow: [])
        case nil:
            break
        }
        return try await answer(question, fromMeeting: input, justNow: input.justNow)
    }

    /// Nil when the last lines do not answer the question.
    private func answer(_ question: String, fromLastLinesOf input: MeetingAskInput) async throws -> MeetingAnswerResult? {
        let part = MeetingAnswerPrompt.Part.end(input.justNow)
        let prompt = MeetingAnswerPrompt(question: question, input: input, user: nil, addsToAnswers: model.addsToAnswers).withoutNotes
        let request = prompt.answer(from: part)
        guard try await model.tokens(in: request.text) <= MeetingSummaryWriter.budget(context: await model.contextTokens(), output: Self.answerOutputTokens) else { return nil }
        let check = MeetingAnswerCheck(input, question: question, searchWords: "")
        let result = try check.result(of: try await model.reply(to: request), read: prompt.lines(of: part))
        log(result, lines: prompt.lines(of: part).count, of: input.lines.count)
        return MeetingAnswerCheck.isRefusal(result) ? nil : result
    }

    private func answer(_ question: String, fromMeeting input: MeetingAskInput, justNow: [Int]) async throws -> MeetingAnswerResult {
        let user = model.namesUser ? MeetingAskUser(question: question, input: input) : nil
        let prompt = MeetingAnswerPrompt(question: question, input: input, user: user, addsToAnswers: model.addsToAnswers, justNow: justNow)
        let budget = MeetingSummaryWriter.budget(context: await model.contextTokens(), output: Self.answerOutputTokens)
        let selection = try await select(prompt, budget: budget)
        let check = MeetingAnswerCheck(input, question: question, searchWords: selection.searchWords)
        let reply = try await model.reply(to: prompt.answer(from: selection.part))
        let first = try check.result(of: prompt.shown(reply), read: prompt.lines(of: selection.part))
        log(first, lines: prompt.lines(of: selection.part).count, of: input.lines.count)
        // A refusal of a large model is right too often for one more request.
        guard MeetingAnswerCheck.isRefusal(first), !model.readsWholeTranscript, check.asksAgain(about: selection.part) else { return first }
        return try await answerAfterRefusal(selection, prompt: prompt, check: check, budget: budget) ?? first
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

    /// The whole transcript when the model reads it well, else a part of it.
    private func select(_ prompt: MeetingAnswerPrompt, budget: Int) async throws -> Selection {
        let transcriptTokens = try await model.tokens(in: prompt.transcript)
        if model.readsWholeTranscript || transcriptTokens <= Self.maximumWholeTokens,
           try await model.tokens(in: prompt.answer(from: .whole).text) <= budget {
            return Selection(part: .whole)
        }
        guard try await model.tokens(in: prompt.withoutNotes.answer(from: .found([])).text) + Self.minimumFoundTokens <= budget else {
            throw MeetingAnswerError.questionTooLong
        }
        let room = min(Self.maximumFoundTokens, budget - (try await model.tokens(in: prompt.answer(from: .found([])).text)))
        let tokensPerCharacter = Double(transcriptTokens) / Double(max(1, prompt.transcript.count))
        return try await selectPart(of: prompt, room: room, budget: budget) { line in
            Int((Double(prompt.lines[line].count + 1) * tokensPerCharacter).rounded(.up))
        }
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
    /// model's search words, best first.
    private static func windows(for prompt: MeetingAnswerPrompt, searchWords: String) -> [[Int]] {
        let tagger = MeetingTerms.tagger()
        let transcript = MeetingTerms(lines: prompt.input.lines.map(\.text))
        let wanted = MeetingLineSearch.wanted(
            question: MeetingTerms.terms(in: prompt.question, tagger: tagger),
            searchWords: MeetingTerms.terms(in: searchWords, tagger: tagger),
            in: transcript
        )
        return MeetingLineSearch.windows(for: wanted, in: transcript).map { Array($0.lines) }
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
    /// search: a reply that the model did not finish or did not write does
    /// not stop the Ask.
    static func searchWords(for question: String, model: MeetingSummaryModel) async throws -> [String] {
        let reply: String
        do {
            reply = try await model.reply(to: MeetingAnswerPrompt.searchWords(question))
        } catch let MeetingSummaryError.failed(failure) where [.timeout, .truncated, .empty].contains(failure) {
            AppLogger.shared.log(.info, "meeting ask search words failed failure=\(failure.rawValue)")
            return []
        }
        return reply
            .components(separatedBy: CharacterSet(charactersIn: ",\n"))
            .map { $0.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "-*•.\"'"))) }
            .filter { !$0.isEmpty && !MeetingLibraryCheck.isRefusal($0) }
    }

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
        case whole
        /// Lines that share words with the question.
        case found([Int])
        /// The last lines.
        case end([Int])
    }

    static let notSaid = "This meeting does not say."

    let question: String
    let input: MeetingAskInput
    let user: MeetingAskUser?
    /// Of the model that answers.
    let addsToAnswers: Bool
    /// Lines that stand a second time, next to the question. In a long text, a
    /// small model does not find what was said last.
    let justNow: [Int]
    /// Each line as the model reads it.
    let lines: [String]

    init(question: String, input: MeetingAskInput, user: MeetingAskUser?, addsToAnswers: Bool, justNow: [Int] = []) {
        self.question = question
        self.input = input
        self.user = user
        self.addsToAnswers = addsToAnswers
        self.justNow = justNow
        lines = input.lines.map { Self.line($0, speakerLabels: input.speakerLabels, user: user) }
    }

    var withoutNotes: MeetingAnswerPrompt {
        var input = input
        input.notes = []
        return MeetingAnswerPrompt(question: question, input: input, user: user, addsToAnswers: addsToAnswers, justNow: justNow)
    }

    var transcript: String {
        lines.joined(separator: "\n")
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

    /// The lines that a request with `part` holds.
    func lines(of part: Part) -> [Int] {
        switch part {
        case .whole: Array(lines.indices)
        case let .found(kept), let .end(kept): Set(kept).union(justNow).sorted()
        }
    }

    func answer(from part: Part) -> MeetingSummaryRequest {
        request(part, lastRules: "- When the meeting does not answer the question, write only: \(Self.notSaid)")
    }

    /// A small model often refuses when the question has other words than the
    /// line with its answer. Here it copies the closest line first. Broad
    /// questions get worse answers from this form, so `answer(from:)` runs
    /// before it.
    func answerAfterRefusal(from part: Part) -> MeetingSummaryRequest {
        request(part, lastRules: """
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
        let kept: [Int]
        switch part {
        case .whole:
            return "<transcript>\n\(transcript)\n</transcript>"
        case let .found(lines):
            what = "These are the parts of the transcript that share words with the question."
            kept = lines
        case let .end(lines):
            what = "This is the end of the transcript."
            kept = lines
        }
        return """
        <transcript_parts>
        \(kept.isEmpty ? "(none)" : excerpt(kept))
        </transcript_parts>

        \(what) "…" marks lines that are left out.
        """
    }

    private func request(_ part: Part, lastRules: String) -> MeetingSummaryRequest {
        let hasNotes = !input.notes.isEmpty
        let notes = hasNotes ? "\n\n<notes>\n\(input.notes.joined(separator: "\n"))\n</notes>" : ""
        let isLive = !justNow.isEmpty
        let lastLines = isLive ? "\n\nThe meeting is still going on. This was said just now:\n<just_now>\n\(justNow.map { lines[$0] }.joined(separator: "\n"))\n</just_now>" : ""
        let liveRule = "\n- When the question is about what was just said, asks to repeat something, or asks what the talk is about now, answer only from <just_now>. When the user missed a part of the meeting and wants to catch up, give the main points of the whole transcript."
        let length = addsToAnswers
            ? "A question about one fact needs one sentence. Other questions need at most 5 short sentences."
            : "Write at most 5 short sentences."
        let sources = hasNotes ? "the transcript, the facts in <meeting> and \(user.map { "\($0.name)'s" } ?? "the user's") notes" : "the transcript and the facts in <meeting>"
        return MeetingSummaryRequest(
            kind: .answer,
            instructions: "You answer a question about a meeting.",
            input: """
            <meeting>
            \(input.facts.text)
            </meeting>

            \(text(of: part))\(notes)\(lastLines)

            Question: \(user?.question ?? question)

            Rules:
            - Answer only from \(sources). Do not guess.
            - Answer the question directly and stop. \(length) Use a list when the answer has more than 2 items.
            - When the question asks for advice, your view or a text such as an email, write it from what was said in the meeting.
            - After each fact, write the time of its transcript line in square brackets, as the line shows it: [mm:ss]. A fact from <meeting>\(hasNotes ? " or the notes" : "") gets no brackets.
            \(speakerRules)\(isLive ? liveRule : "")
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
    private static func line(_ line: MeetingAskLine, speakerLabels: MeetingSpeakerLabels?, user: MeetingAskUser?) -> String {
        let speaker = switch speakerLabels {
        case nil: ""
        case .named: (line.speaker ?? MeetingSpeakerLabels.unknownSpeaker) + ": "
        case .call: (line.track == .you ? user?.name ?? Self.userLabel : others(speakerLabels)) + ": "
        }
        return String(format: "[%02d:%02d] ", line.seconds / 60, line.seconds % 60) + speaker + line.text
    }

    /// The labels of a call in the prompt. With the page's "You" and "Them",
    /// a small model gives the user's tasks to the wrong person and writes
    /// "Them will".
    private static let userLabel = "User"
    private static func others(_ speakerLabels: MeetingSpeakerLabels?) -> String {
        guard let them = speakerLabels?.them, them != MeetingTrack.them.speakerLabel else { return "Others" }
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
        let (other, naming) = others == "Others"
            ? ("another person", "\"they\" or the name for another person. Never write \"the user\", \"User\" or \"Others\".")
            : (others, "\"\(others)\" for the other person. Never write \"the user\" or \"User\".")
        return """
        - "\(Self.userLabel)" asks the question. In a line of "\(Self.userLabel)", "I" is the user and "you" is \(other). In a line of "\(others)", "I" is \(other).
        - When the user asks for their own tasks, as in "What do I have to do?", give only what the user said that they will do and what \(other) asked the user to do. When there is no such task, say so. When the user asks for all tasks, give each task with the person who does it.
        - In the answer, write "you" for the user, and \(naming)
        """
    }
}
