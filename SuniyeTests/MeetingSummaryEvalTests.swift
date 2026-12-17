import XCTest
@testable import Suniye

/// Opt-in driver for `evals/meeting-summary`. It skips unless its folders are
/// set; evals/README.md has the full run.
///
/// It writes the summary of each meeting in SUNIYE_SUMMARY_EVAL_DIR with the
/// General template and the model of SUNIYE_SUMMARY_EVAL_MODEL (`local` or
/// `apple`), through the app's MeetingSummaryWriter, and writes
/// `<SUNIYE_SUMMARY_EVAL_OUT>/<meeting>-<model>.json`. The local model reads
/// its files from SUNIYE_SUMMARY_EVAL_LLM_DIR and runs on the llama-server of
/// SUNIYE_LLAMA_SERVER_PATH.
final class MeetingSummaryEvalTests: XCTestCase {
    private struct Meeting: Decodable {
        struct Segment: Decodable {
            let track: MeetingTrack
            let audioStart: Int
            let audioEnd: Int
            let text: String
        }

        let name: String
        let notes: String
        let segments: [Segment]
    }

    private struct Run: Encodable {
        let meeting: String
        let model: String
        let seconds: Double
        let parts: Int?
        let title: String?
        let summary: String?
        let error: String?
    }

    private struct EvalError: Error, CustomStringConvertible {
        let description: String
    }

    private static let environment = ProcessInfo.processInfo.environment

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

        let (model, stop) = try Self.model(named: modelName)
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

    private static func summarize(_ meeting: Meeting, with model: MeetingSummaryModel, named modelName: String) async -> Run {
        let segments = meeting.segments.map {
            MeetingSegment(id: UUID(), track: $0.track, audioStart: $0.audioStart, audioEnd: $0.audioEnd, text: $0.text)
        }
        let input = MeetingSummaryInput(segments: segments, notes: meeting.notes, template: .general, speakerLabels: MeetingSpeakerLabels(them: MeetingTrack.them.speakerLabel))
        let started = ContinuousClock.now
        do {
            let summary = try await MeetingSummaryWriter(model: model).write(input)
            return Run(meeting: meeting.name, model: modelName, seconds: (.now - started) / .seconds(1), parts: summary.parts, title: summary.title, summary: summary.body, error: nil)
        } catch {
            return Run(meeting: meeting.name, model: modelName, seconds: (.now - started) / .seconds(1), parts: nil, title: nil, summary: nil, error: String(describing: error))
        }
    }

    /// The model, and what stops it after the run.
    private static func model(named name: String) throws -> (MeetingSummaryModel, () async -> Void) {
        switch name {
        case "local":
            guard let folder = environment["SUNIYE_SUMMARY_EVAL_LLM_DIR"], !folder.isEmpty else {
                throw EvalError(description: "Set SUNIYE_SUMMARY_EVAL_LLM_DIR to the folder of the local model files")
            }
            let server = LlamaServer()
            let manager = LocalLLMModelManager(rootDirectoryProvider: { URL(fileURLWithPath: folder, isDirectory: true) })
            let client = LocalGemmaLlamaCppClient(locator: LocalGemmaRuntimeLocator(modelManager: manager), server: server)
            guard client.availability == .available else {
                throw EvalError(description: "The local model cannot run: \(client.availability)")
            }
            return (LocalGemmaMeetingSummaryModel(client: client), { await server.stop() })
        case "apple":
            guard #available(macOS 26.0, *) else {
                throw EvalError(description: "Apple Intelligence needs macOS 26")
            }
            return (AppleMeetingSummaryModel(), {})
        default:
            throw EvalError(description: "SUNIYE_SUMMARY_EVAL_MODEL is local or apple, not \(name)")
        }
    }
}
