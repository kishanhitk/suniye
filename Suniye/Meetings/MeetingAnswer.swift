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
    /// Nil when the meeting had no call track.
    let speaker: String?
    let text: String

    /// "[04:05] Them: text", as the model reads the line.
    var prompt: String {
        "[\(MeetingTranscript.clock(Double(seconds)))] " + spoken
    }

    /// "Them: text".
    var spoken: String {
        (speaker.map { "\($0): " } ?? "") + text
    }
}

struct MeetingAskInput: Sendable {
    /// In time order.
    let lines: [MeetingAskLine]
    /// The plain lines of the user's notes.
    let notes: [String]
    let speakerLabels: MeetingSpeakerLabels?
    /// What "Shorter summary" writes again; nil for every other request.
    var summary: MeetingAskSummary?
}

/// The summary that "Shorter summary" reads.
struct MeetingAskSummary: Sendable {
    let body: String
    /// The lines of the notes that the new summary keeps word for word, as
    /// `MeetingSummaryInput.noteLines` reads them.
    let noteLines: [String]
}

extension MeetingAskInput {
    /// The meeting as its page shows it: `segments` with the page's times and
    /// speakers, and `notes` as Markdown. `summary` is the summary's body for
    /// "Shorter summary".
    init(segments: [MeetingSegment], record: MeetingRecord, notes: String, summary: String? = nil) {
        let timeline = MeetingTimeline(pauses: record.pauses)
        let labels = record.speakerLabels
        self.init(
            lines: segments.map { segment in
                MeetingAskLine(
                    meetingID: record.id,
                    id: segment.id,
                    track: segment.track,
                    audioStart: segment.audioStart,
                    seconds: Int(timeline.wallSeconds(forSample: segment.audioStart).rounded(.down)),
                    speaker: labels?.label(segment.track),
                    text: segment.text
                )
            },
            notes: MarkdownPlainText.lines(of: notes, headings: true),
            speakerLabels: labels,
            summary: summary.map { MeetingAskSummary(body: $0, noteLines: MarkdownPlainText.lines(of: notes, headings: false)) }
        )
    }
}

/// A recipe as an Ask sends it, and as a saved answer keeps it for Ask
/// Again.
struct MeetingAskRecipe: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let instructions: String

    var rewritesSummary: Bool {
        id == MeetingRecipe.shorterSummary.id
    }
}

enum MeetingAskRequest: Codable, Equatable, Sendable {
    case question(String)
    case recipe(MeetingAskRecipe)

    /// The text that the answer shows above itself.
    var title: String {
        switch self {
        case let .question(question): question
        case let .recipe(recipe): recipe.name
        }
    }

    var rewritesSummary: Bool {
        if case let .recipe(recipe) = self {
            return recipe.rewritesSummary
        }
        return false
    }

    var isRecipe: Bool {
        if case .recipe = self {
            return true
        }
        return false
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
        /// Nil for a fact from the notes, or for the greeting or closing of
        /// a recipe.
        let cite: Cite?
        let start: Start
    }

    /// Empty when the meeting does not say.
    let sentences: [Sentence]
}

enum MeetingAnswerError: Error, Equatable {
    /// The question and the rules alone do not fit the model's context.
    case questionTooLong
    /// The notes, or the lines that the question is about, do not fit.
    case meetingTooLong
    case failed(MeetingSummaryFailure)
}

/// Answers a question about one meeting. A model writes search words for the
/// question, code keeps the transcript lines that share the most rare words
/// with both, and the model answers from those lines and the notes. Code
/// keeps only the sentences of the answer that a kept line or a note line
/// supports, and cites the line.
actor MeetingAnswerWriter {
    static let answerOutputTokens = 300
    static let searchWordsOutputTokens = 60
    /// The transcript lines of one request fill at most this many tokens,
    /// also when the context holds more: the eval answered better from fewer
    /// lines.
    static let maximumTranscriptTokens = 2_000

    /// The request that the model answers, and the transcript lines in it.
    private struct Selection {
        let request: MeetingSummaryRequest
        let lines: [Int]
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
        let prompt = Prompt(question: question, input: input)
        let budget = MeetingSummaryWriter.budget(context: await model.contextTokens(), output: Self.answerOutputTokens)
        guard try await model.tokens(in: prompt.request(lines: [], notes: false).text) <= budget else {
            throw MeetingAnswerError.questionTooLong
        }
        let required = try await model.tokens(in: prompt.request(lines: []).text)
        guard required <= budget else {
            throw MeetingAnswerError.meetingTooLong
        }
        let transcript = MeetingTerms(lines: input.lines.map(\.text))
        let notes = MeetingTerms(lines: input.notes)
        let tagger = MeetingTerms.tagger()
        let questionTerms = MeetingTerms.terms(in: question, tagger: tagger)
        let searchWords = try await Self.searchWords(for: question, model: model).joined(separator: " ")
        let wordTerms = MeetingTerms.terms(in: searchWords, tagger: tagger)
        let windows = MeetingLineSearch.windows(
            for: MeetingLineSearch.wanted(question: questionTerms, searchWords: wordTerms, in: transcript),
            in: transcript
        )
        let relevance = MeetingAnswerRelevance(question: question, searchWords: searchWords, tagger: tagger)
        let noteCandidates = relevance.lines(input.notes.indices, in: notes)
        guard !windows.isEmpty || !noteCandidates.isEmpty else {
            try Task.checkCancellation()
            AppLogger.shared.log(.info, "meeting ask found no lines lines=\(input.lines.count) notes=\(input.notes.count)")
            return MeetingAnswerResult(sentences: [], unreadableTimes: 0)
        }
        let selection = try await select(windows, prompt: prompt, room: min(Self.maximumTranscriptTokens, budget - required), budget: budget)
        guard !selection.lines.isEmpty || !noteCandidates.isEmpty else {
            throw MeetingAnswerError.meetingTooLong
        }
        let reply = try await model.reply(to: selection.request)
        let check = MeetingAnswerCheck(
            lines: input.lines,
            transcript: transcript,
            kept: selection.lines,
            candidates: relevance.lines(selection.lines, in: transcript),
            notes: notes,
            noteCandidates: noteCandidates
        )
        let result = check.result(of: reply)
        log(result, lines: selection.lines.count, of: input.lines.count)
        return result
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
            .filter { !$0.isEmpty && !MeetingReply.isRefusal($0) }
    }

    /// The best windows whose lines fit `room` by an estimate, or the best
    /// window when none does; then, by the model's count, the windows go
    /// from the lowest score up until the transcript fits
    /// `maximumTranscriptTokens` and the request fits `budget`.
    private func select(_ windows: [MeetingLineSearch.Window], prompt: Prompt, room: Int, budget: Int) async throws -> Selection {
        let all = prompt.lines.joined(separator: "\n")
        let tokensPerCharacter = Double(try await model.tokens(in: all)) / Double(max(1, all.count))
        var kept = MeetingLineSearch.fit(windows.map { Array($0.lines) }, room: room) { Int((Double(prompt.lines[$0].count + 1) * tokensPerCharacter).rounded(.up)) }
        while !kept.isEmpty {
            let lines = Set(kept.joined()).sorted()
            let request = prompt.request(lines: lines)
            if try await model.tokens(in: prompt.transcript(lines)) <= Self.maximumTranscriptTokens,
               try await model.tokens(in: request.text) <= budget {
                return Selection(request: request, lines: lines)
            }
            kept.removeLast()
        }
        return Selection(request: prompt.request(lines: []), lines: [])
    }

    /// The answer request of one question, from the lines that it keeps.
    private struct Prompt {
        let question: String
        let input: MeetingAskInput
        /// Each line as the model reads it.
        let lines: [String]

        init(question: String, input: MeetingAskInput) {
            self.question = question
            self.input = input
            lines = input.lines.map(\.prompt)
        }

        func transcript(_ kept: [Int]) -> String {
            MeetingAnswerPrompt.transcript(lines, kept: kept)
        }

        func request(lines kept: [Int], notes: Bool = true) -> MeetingSummaryRequest {
            MeetingAnswerPrompt.answer(
                transcript: transcript(kept),
                partial: kept.count < lines.count,
                notes: notes ? input.notes : [],
                question: question,
                speakerLabels: input.speakerLabels
            )
        }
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

enum MeetingAnswerPrompt {
    static let notSaid = "This meeting does not say."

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

    static func answer(transcript: String, partial: Bool, notes: [String], question: String, speakerLabels: MeetingSpeakerLabels?) -> MeetingSummaryRequest {
        let block = partial
            ? "<transcript_parts>\n\(transcript)\n</transcript_parts>\n\nThese are the parts of the transcript that share words with the question. \"…\" marks lines that are left out."
            : "<transcript>\n\(transcript)\n</transcript>"
        return MeetingSummaryRequest(
            kind: .answer,
            instructions: "You answer a question about a meeting from its transcript.",
            input: """
            \(block)

            <notes>
            \(notes.isEmpty ? "(none)" : notes.joined(separator: "\n"))
            </notes>

            Question: \(question)

            Rules:
            - Answer only from the transcript and the notes. Do not guess.
            - Answer in at most 3 short sentences.
            - When the transcript and the notes do not answer the question, write only: \(notSaid)
            - After each fact from the transcript, write the time of its line in square brackets as the line shows it: [mm:ss], or [h:mm:ss] after one hour. A fact from the notes gets no time.
            \(MeetingSummaryPrompt.speakerRule(speakerLabels))
            - Write the answer in the language of the question.
            """
        )
    }

    /// The kept lines in time order, with "…" where lines are left out.
    static func transcript(_ lines: [String], kept: [Int]) -> String {
        var text: [String] = []
        var previous: Int?
        for index in kept {
            if index != (previous.map { $0 + 1 } ?? 0) {
                text.append("…")
            }
            text.append(lines[index])
            previous = index
        }
        if let previous, previous != lines.count - 1 {
            text.append("…")
        }
        return text.joined(separator: "\n")
    }
}
