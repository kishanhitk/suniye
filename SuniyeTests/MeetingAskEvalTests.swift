import XCTest
@testable import Suniye

/// Opt-in driver for the Ask part of `evals/meeting-summary`. It skips unless
/// its folders are set; evals/README.md has the full run.
///
/// For each meeting in SUNIYE_SUMMARY_EVAL_DIR, it asks each question with the
/// model of SUNIYE_SUMMARY_EVAL_MODEL (`local` or `apple`), through the app's
/// MeetingAnswerWriter, and writes
/// `<SUNIYE_SUMMARY_EVAL_OUT>/ask-<meeting>-<model>.json`.
/// `testWhatDidIMiss` asks "What did I miss?" on the lines of the minutes
/// before 2 minutes after the meeting's last fact, and writes
/// `missed-<meeting>-<model>.json`.
/// SUNIYE_ASK_EVAL_MEETINGS can limit the meetings, for example A-45,B-45.
final class MeetingAskEvalTests: XCTestCase {
    private struct Meeting: Decodable {
        struct Segment: Decodable {
            let track: MeetingTrack
            let audioStart: Int
            let audioEnd: Int
            let text: String
        }

        struct Question: Decodable {
            let id: String
            let text: String
        }

        struct Fact: Decodable {
            let text: String
        }

        let name: String
        let notes: String
        let notSaid: String
        let questions: [Question]
        let facts: [Fact]
        let segments: [Segment]
    }

    private struct Sentence: Encodable {
        let text: String
        let outcome: String
        let cite: String?
        /// The start, in samples, of the cited line.
        let citeStart: Int?
    }

    private struct Answer: Encodable {
        let question: String
        /// The text that the user sees: each kept sentence with the time of
        /// its line, or the "does not say" line.
        let answer: String?
        let raw: String?
        let searchWords: String?
        let error: String?
        let seconds: Double
        /// The tokens of the answer request.
        let promptTokens: Int?
        /// The start, in samples, of each transcript line in the request.
        let keptStarts: [Int]
        let totalLines: Int
        /// The times of the lines that the kept sentences cite.
        let cites: [String]
        let sentences: [Sentence]
        let unreadableTimes: Int
    }

    private struct Run: Encodable {
        let meeting: String
        let model: String
        let mode = "writer"
        let answers: [Answer]
    }

    private struct EvalError: Error, CustomStringConvertible {
        let description: String
    }

    private static let environment = ProcessInfo.processInfo.environment

    /// The folders, the model name and the meetings of a run.
    private func setUp() throws -> (output: URL, modelName: String, meetings: [Meeting]) {
        guard let directory = Self.environment["SUNIYE_SUMMARY_EVAL_DIR"], !directory.isEmpty,
              let output = Self.environment["SUNIYE_SUMMARY_EVAL_OUT"], !output.isEmpty,
              let modelName = Self.environment["SUNIYE_SUMMARY_EVAL_MODEL"], !modelName.isEmpty else {
            throw XCTSkip("Set SUNIYE_SUMMARY_EVAL_DIR, SUNIYE_SUMMARY_EVAL_OUT and SUNIYE_SUMMARY_EVAL_MODEL")
        }
        let outputURL = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        let only = (Self.environment["SUNIYE_ASK_EVAL_MEETINGS"] ?? "").split(separator: ",").map(String.init)
        let meetings = try FileManager.default.contentsOfDirectory(atPath: directory)
            .filter { $0.hasSuffix(".json") }
            .sorted()
            .map { try JSONDecoder().decode(Meeting.self, from: Data(contentsOf: folder.appendingPathComponent($0))) }
            .filter { only.isEmpty || only.contains($0.name) }
        guard !meetings.isEmpty else {
            throw EvalError(description: "No meetings in \(directory)")
        }
        return (outputURL, modelName, meetings)
    }

    func testAskQuestions() async throws {
        let (outputURL, modelName, meetings) = try setUp()
        let (appModel, stop) = try MeetingEvalModel.named(modelName)
        // Starts the server and loads the model, so no answer time holds the load.
        _ = await appModel.tokenCount("Warm up.")
        let model = MeetingEvalRecordingModel(model: appModel)
        let writer = MeetingAnswerWriter(model: model)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        for meeting in meetings {
            let meetingID = UUID()
            let segments = meeting.segments.sorted { $0.audioStart < $1.audioStart }
            let lines = segments.map {
                MeetingAskLine(meetingID: meetingID, id: UUID(), track: $0.track, audioStart: $0.audioStart, seconds: $0.audioStart / MeetingAudioFormat.sampleRate, speaker: $0.track.speakerLabel, text: $0.text)
            }
            let input = MeetingAskInput(
                lines: lines,
                notes: MarkdownPlainText.lines(of: meeting.notes, headings: true),
                speakerLabels: MeetingSpeakerLabels(them: MeetingTrack.them.speakerLabel)
            )
            var answers: [Answer] = []
            for question in meeting.questions {
                await model.clear()
                let started = ContinuousClock.now
                let result: Result<MeetingAnswerResult, Error>
                do {
                    result = .success(try await writer.answer(question.text, from: input))
                } catch {
                    result = .failure(error)
                }
                let seconds = (ContinuousClock.now - started) / .seconds(1)
                let calls = await model.calls
                let request = calls.last { $0.request.kind == .answer }
                let keptStarts = zip(lines, segments).filter { request?.request.input.contains($0.0.prompt) == true }.map(\.1.audioStart)
                let searchWords = calls.first { $0.request.kind == .searchWords }?.reply
                var promptTokens: Int?
                if let request {
                    promptTokens = try await appModel.tokens(in: request.request.text)
                }
                switch result {
                case let .success(result):
                    answers.append(Answer(
                        question: question.id,
                        answer: result.answer.sentences.isEmpty ? meeting.notSaid : result.answer.sentences.map(Self.shown).joined(separator: " "),
                        raw: request?.reply,
                        searchWords: searchWords,
                        error: nil,
                        seconds: seconds,
                        promptTokens: promptTokens,
                        keptStarts: keptStarts,
                        totalLines: lines.count,
                        cites: result.answer.sentences.compactMap { $0.cite?.time },
                        sentences: result.sentences.map { sentence in
                            let cite = sentence.kept?.cite
                            return Sentence(text: sentence.text, outcome: sentence.outcome.logName, cite: cite?.time, citeStart: cite?.audioStart)
                        },
                        unreadableTimes: result.unreadableTimes
                    ))
                case let .failure(error):
                    answers.append(Answer(
                        question: question.id,
                        answer: nil,
                        raw: request?.reply,
                        searchWords: searchWords,
                        error: String(describing: error),
                        seconds: seconds,
                        promptTokens: promptTokens,
                        keptStarts: keptStarts,
                        totalLines: lines.count,
                        cites: [],
                        sentences: [],
                        unreadableTimes: 0
                    ))
                }
            }
            let run = Run(meeting: meeting.name, model: modelName, answers: answers)
            try encoder.encode(run).write(to: outputURL.appendingPathComponent("ask-\(meeting.name)-\(modelName).json"))
        }
        await stop()
    }

    func testWhatDidIMiss() async throws {
        let (outputURL, modelName, meetings) = try setUp()
        let (appModel, stop) = try MeetingEvalModel.named(modelName)
        _ = await appModel.tokenCount("Warm up.")
        let model = MeetingEvalRecordingModel(model: appModel)
        let writer = MeetingAnswerWriter(model: model)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        for meeting in meetings {
            let meetingID = UUID()
            let segments = meeting.segments.sorted { $0.audioStart < $1.audioStart }
            guard let last = meeting.facts.last, let factLine = segments.first(where: { $0.text == last.text }) else {
                throw EvalError(description: "\(meeting.name) has no line of its last fact")
            }
            let interval = MeetingAskInterval.missed(before: factLine.audioStart + 120 * MeetingAudioFormat.sampleRate)
            let window = segments.filter {
                interval.contains(MeetingSegment(id: UUID(), track: $0.track, audioStart: $0.audioStart, audioEnd: $0.audioEnd, text: $0.text))
            }
            let lines = window.map {
                MeetingAskLine(meetingID: meetingID, id: UUID(), track: $0.track, audioStart: $0.audioStart, seconds: $0.audioStart / MeetingAudioFormat.sampleRate, speaker: $0.track.speakerLabel, text: $0.text)
            }
            let input = MeetingAskInput(lines: lines, notes: [], speakerLabels: MeetingSpeakerLabels(them: MeetingTrack.them.speakerLabel))
            await model.clear()
            let started = ContinuousClock.now
            let result: Result<MeetingAnswerResult, Error>
            do {
                result = .success(try await writer.missed(from: input))
            } catch {
                result = .failure(error)
            }
            let seconds = (ContinuousClock.now - started) / .seconds(1)
            let request = await model.calls.last { $0.request.kind == .missed }
            var promptTokens: Int?
            if let request {
                promptTokens = try await appModel.tokens(in: request.request.text)
            }
            let answer: Answer
            switch result {
            case let .success(result):
                answer = Answer(
                    question: "missed",
                    answer: result.answer.sentences.isEmpty ? MeetingAnswerPrompt.nothingMissed : result.answer.sentences.map(Self.shown).joined(separator: " "),
                    raw: request?.reply,
                    searchWords: nil,
                    error: nil,
                    seconds: seconds,
                    promptTokens: promptTokens,
                    keptStarts: window.map(\.audioStart),
                    totalLines: segments.count,
                    cites: result.answer.sentences.compactMap { $0.cite?.time },
                    sentences: result.sentences.map { sentence in
                        let cite = sentence.kept?.cite
                        return Sentence(text: sentence.text, outcome: sentence.outcome.logName, cite: cite?.time, citeStart: cite?.audioStart)
                    },
                    unreadableTimes: result.unreadableTimes
                )
            case let .failure(error):
                answer = Answer(
                    question: "missed",
                    answer: nil,
                    raw: request?.reply,
                    searchWords: nil,
                    error: String(describing: error),
                    seconds: seconds,
                    promptTokens: promptTokens,
                    keptStarts: window.map(\.audioStart),
                    totalLines: segments.count,
                    cites: [],
                    sentences: [],
                    unreadableTimes: 0
                )
            }
            let run = Run(meeting: meeting.name, model: modelName, answers: [answer])
            try encoder.encode(run).write(to: outputURL.appendingPathComponent("missed-\(meeting.name)-\(modelName).json"))
        }
        await stop()
    }

    /// The sentence with its time before its end mark, as the page shows it.
    private static func shown(_ sentence: MeetingAnswer.Sentence) -> String {
        guard let cite = sentence.cite else { return sentence.text }
        let (words, end) = sentence.parts
        return "\(words) [\(cite.time)]\(end)"
    }
}
