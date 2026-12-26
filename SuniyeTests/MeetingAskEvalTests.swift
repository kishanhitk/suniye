import XCTest
@testable import Suniye

/// Opt-in driver for the Ask part of `evals/meeting-summary`. It skips unless
/// its folders are set; evals/README.md has the full run.
///
/// For each meeting in SUNIYE_SUMMARY_EVAL_DIR, it asks each question with the
/// model of SUNIYE_SUMMARY_EVAL_MODEL (`local` or `apple`), through the app's
/// MeetingAnswerWriter, and writes
/// `<SUNIYE_SUMMARY_EVAL_OUT>/ask-<meeting>-<model>.json`.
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

        let name: String
        let notes: String
        let title: String?
        /// "2025-12-19 15:00", in the time zone of the Mac.
        let start: String?
        let invited: [String]?
        let notSaid: String
        let questions: [Question]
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
        let error: String?
        let seconds: Double
        /// How many requests the answer took, without the search words.
        let requests: Int
        /// The tokens of the last answer request.
        let promptTokens: Int?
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

    func testAskQuestions() async throws {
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

        let (appModel, stop) = try MeetingEvalModel.named(modelName)
        // Starts the server and loads the model, so no answer time holds the load.
        _ = await appModel.tokenCount("Warm up.")
        let model = MeetingEvalRecordingModel(model: appModel)
        let writer = MeetingAnswerWriter(model: model)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var runs: [Run] = []
        do {
            for meeting in meetings {
                let segments = MeetingTranscript.ordered(meeting.segments.map {
                    MeetingSegment(id: UUID(), track: $0.track, audioStart: $0.audioStart, audioEnd: $0.audioEnd, text: $0.text)
                })
                let input = MeetingAskInput(segments: segments, record: try Self.record(of: meeting, segments: segments), notes: meeting.notes)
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
                    let requests = calls.filter { $0.request.kind == .answer }
                    let request = requests.last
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
                            error: nil,
                            seconds: seconds,
                            requests: requests.count,
                            promptTokens: promptTokens,
                            cites: result.answer.sentences.compactMap { $0.cite?.time },
                            sentences: result.sentences.map { sentence in
                                Sentence(text: sentence.text, outcome: sentence.outcome.logName, cite: sentence.cite?.time, citeStart: sentence.cite?.audioStart)
                            },
                            unreadableTimes: result.unreadableTimes
                        ))
                    case let .failure(error):
                        answers.append(Answer(
                            question: question.id,
                            answer: nil,
                            raw: request?.reply,
                            error: String(describing: error),
                            seconds: seconds,
                            requests: requests.count,
                            promptTokens: promptTokens,
                            cites: [],
                            sentences: [],
                            unreadableTimes: 0
                        ))
                    }
                }
                runs.append(Run(meeting: meeting.name, model: modelName, answers: answers))
            }
        } catch {
            await stop()
            throw error
        }
        await stop()
        for run in runs {
            try encoder.encode(run).write(to: outputURL.appendingPathComponent("ask-\(run.meeting)-\(modelName).json"))
        }
    }

    /// The meeting as the app records it. With `invited`, it has a calendar
    /// event, so the other person of a call of two speaks with their name.
    private static func record(of meeting: Meeting, segments: [MeetingSegment]) throws -> MeetingRecord {
        let title = meeting.title ?? MeetingRecord.defaultTitle
        let start = try date(meeting.start ?? "2025-12-11 10:00")
        let end = segments.map(\.audioEnd).max().map { start.addingTimeInterval(Double($0) / Double(MeetingAudioFormat.sampleRate)) }
        var record = MeetingRecord(
            title: title,
            startedAt: start,
            tracks: segments.contains { $0.track == .them } ? [.you, .them] : [.you],
            endedAt: end,
            status: .done,
            templateID: "general"
        )
        if let invited = meeting.invited, !invited.isEmpty {
            record.event = MeetingEvent(
                id: MeetingEventID(identifier: meeting.name, start: start),
                seriesID: nil,
                calendarID: "eval",
                title: title,
                end: end ?? start,
                isAllDay: false,
                isDeclined: false,
                attendees: invited.map { MeetingAttendee(name: $0, email: nil, isMe: false) },
                location: nil,
                callLink: nil
            )
        }
        return record
    }

    private static func date(_ text: String) throws -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        guard let date = formatter.date(from: text) else { throw EvalError(description: "\(text) is no start") }
        return date
    }

    /// The sentence with its time before its end mark, as the page shows it.
    private static func shown(_ sentence: MeetingAnswer.Sentence) -> String {
        guard let cite = sentence.cite else { return sentence.text }
        let (words, end) = sentence.parts
        return "\(words) [\(cite.time)]\(end)"
    }
}
