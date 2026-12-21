import XCTest
@testable import Suniye

/// Opt-in driver for `evals/meeting-summary`. It skips unless its folders are
/// set; evals/README.md has the full run.
///
/// It writes the summary of each meeting in SUNIYE_SUMMARY_EVAL_DIR with the
/// General template and the model of SUNIYE_SUMMARY_EVAL_MODEL (`local` or
/// `apple`), through the app's MeetingSummaryWriter, and writes
/// `<SUNIYE_SUMMARY_EVAL_OUT>/<meeting>-<model>.json`, with each request and
/// raw reply of the model. The local model reads
/// its files from SUNIYE_SUMMARY_EVAL_LLM_DIR and runs on the llama-server of
/// SUNIYE_LLAMA_SERVER_PATH. With SUNIYE_SUMMARY_EVAL_NAMED=1 each meeting
/// reads as an imported transcript: "You" lines get `namedYou`, "Them" lines
/// `namedThem`, every line is on the call track, and the prompt takes the
/// named speaker rule. Write that run to its own output folder. A meeting
/// with `screens` gives their text to the writer as snapshot text.
final class MeetingSummaryEvalTests: XCTestCase {
    private struct Meeting: Decodable {
        struct Segment: Decodable {
            let track: MeetingTrack
            let audioStart: Int
            let audioEnd: Int
            let text: String
        }

        struct Screen: Decodable {
            let position: Int
            let text: String
        }

        let name: String
        let notes: String
        let segments: [Segment]
        /// Text of the meeting's snapshots; most meetings have none.
        let screens: [Screen]?
    }

    private struct Call: Encodable {
        let kind: String
        let instructions: String
        let input: String
        let reply: String?
    }

    private struct Run: Encodable {
        let meeting: String
        let model: String
        let seconds: Double
        let parts: Int?
        let title: String?
        let summary: String?
        let error: String?
        let calls: [Call]
    }

    private struct EvalError: Error, CustomStringConvertible {
        let description: String
    }

    private static let environment = ProcessInfo.processInfo.environment
    private static let named = environment["SUNIYE_SUMMARY_EVAL_NAMED"] == "1"
    private static let namedYou = "Priya Shah"
    private static let namedThem = "Arjun Rao"

    func testWriteSummaries() async throws {
        guard let directory = Self.environment["SUNIYE_SUMMARY_EVAL_DIR"], !directory.isEmpty,
              let output = Self.environment["SUNIYE_SUMMARY_EVAL_OUT"], !output.isEmpty,
              let modelName = Self.environment["SUNIYE_SUMMARY_EVAL_MODEL"], !modelName.isEmpty else {
            throw XCTSkip("Set SUNIYE_SUMMARY_EVAL_DIR, SUNIYE_SUMMARY_EVAL_OUT and SUNIYE_SUMMARY_EVAL_MODEL")
        }
        let outputURL = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        let meetings = try FileManager.default.contentsOfDirectory(atPath: directory)
            .filter { $0.hasSuffix(".json") }
            .sorted()
            .map { try JSONDecoder().decode(Meeting.self, from: Data(contentsOf: folder.appendingPathComponent($0))) }
        guard !meetings.isEmpty else {
            throw EvalError(description: "No meetings in \(directory)")
        }

        let (appModel, stop) = try MeetingEvalModel.named(modelName)
        let model = MeetingEvalRecordingModel(model: appModel)
        // Starts the server and loads the model, so no summary time holds the load.
        _ = await model.tokenCount("Warm up.")
        var runs: [Run] = []
        for meeting in meetings {
            runs.append(await Self.summarize(meeting, with: model, named: modelName))
        }
        await stop()

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        for run in runs {
            try encoder.encode(run).write(to: outputURL.appendingPathComponent("\(run.meeting)-\(modelName).json"))
        }
    }

    private static func summarize(_ meeting: Meeting, with model: MeetingEvalRecordingModel, named modelName: String) async -> Run {
        await model.clear()
        let segments = meeting.segments.map {
            named
                ? MeetingSegment(id: UUID(), track: .them, audioStart: $0.audioStart, audioEnd: $0.audioEnd, text: $0.text, speaker: $0.track == .you ? namedYou : namedThem)
                : MeetingSegment(id: UUID(), track: $0.track, audioStart: $0.audioStart, audioEnd: $0.audioEnd, text: $0.text)
        }
        let speakerLabels: MeetingSpeakerLabels = named ? .named : .call(them: MeetingTrack.them.speakerLabel)
        let input = MeetingSummaryInput(
            segments: segments,
            notes: meeting.notes,
            template: .general,
            speakerLabels: speakerLabels,
            screens: (meeting.screens ?? []).map { MeetingScreenText(position: $0.position, text: $0.text) }
        )
        let started = ContinuousClock.now
        let result: Result<MeetingSummary, Error>
        do {
            result = .success(try await MeetingSummaryWriter(model: model).write(input))
        } catch {
            result = .failure(error)
        }
        let seconds = (.now - started) / .seconds(1)
        let calls = await model.calls.map { Call(kind: String(describing: $0.request.kind), instructions: $0.request.instructions, input: $0.request.input, reply: $0.reply) }
        switch result {
        case let .success(summary):
            return Run(meeting: meeting.name, model: modelName, seconds: seconds, parts: summary.parts, title: summary.title, summary: summary.body, error: nil, calls: calls)
        case let .failure(error):
            return Run(meeting: meeting.name, model: modelName, seconds: seconds, parts: nil, title: nil, summary: nil, error: String(describing: error), calls: calls)
        }
    }
}
