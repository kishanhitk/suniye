import XCTest
@testable import Suniye

/// Opt-in driver for the recipe part of `evals/meeting-summary`. It skips
/// unless its folders are set; evals/README.md has the full run.
///
/// For each meeting in SUNIYE_SUMMARY_EVAL_DIR (the summary meetings, with
/// their planted facts), it runs each recipe of SUNIYE_RECIPE_EVAL_RECIPES
/// (IDs, default: action items, decisions and the follow-up email) with the
/// model of SUNIYE_SUMMARY_EVAL_MODEL, through the app's
/// MeetingRecipeWriter, and writes
/// `<SUNIYE_SUMMARY_EVAL_OUT>/recipe-<meeting>-<model>.json`.
final class MeetingRecipeEvalTests: XCTestCase {
    private struct Meeting: Decodable {
        struct Segment: Decodable {
            let track: MeetingTrack
            let audioStart: Int
            let text: String
        }

        let name: String
        let notes: String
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
        let recipe: String
        /// The text that the user sees, or nil after an error.
        let answer: String?
        /// Each request kind with its reply, in order.
        let calls: [Call]
        let error: String?
        let seconds: Double
        let sentences: [Sentence]
    }

    private struct Call: Encodable {
        let kind: String
        let reply: String?
    }

    private struct Run: Encodable {
        let meeting: String
        let model: String
        let answers: [Answer]
    }

    private struct EvalError: Error, CustomStringConvertible {
        let description: String
    }

    private static let environment = ProcessInfo.processInfo.environment

    func testRunRecipes() async throws {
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
        let ids = (Self.environment["SUNIYE_RECIPE_EVAL_RECIPES"] ?? "").split(separator: ",").map(String.init)
        let recipes = ids.isEmpty
            ? [MeetingRecipe.actionItems, MeetingRecipe.decisions, MeetingRecipe.followUpEmail]
            : try ids.map { id in
                guard let recipe = MeetingRecipe.builtIn.first(where: { $0.id == id }), !recipe.rewritesSummary else {
                    throw EvalError(description: "No transcript recipe \(id)")
                }
                return recipe
            }
        guard !meetings.isEmpty else {
            throw EvalError(description: "No meetings in \(directory)")
        }

        let (appModel, stop) = try MeetingEvalModel.named(modelName)
        _ = await appModel.tokenCount("Warm up.")
        let model = MeetingEvalRecordingModel(model: appModel)
        let writer = MeetingRecipeWriter(model: model)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        for meeting in meetings {
            let meetingID = UUID()
            let lines = meeting.segments.sorted { $0.audioStart < $1.audioStart }.map {
                MeetingAskLine(meetingID: meetingID, id: UUID(), track: $0.track, audioStart: $0.audioStart, seconds: $0.audioStart / MeetingAudioFormat.sampleRate, speaker: $0.track.speakerLabel, text: $0.text)
            }
            let input = MeetingAskInput(
                lines: lines,
                notes: MarkdownPlainText.lines(of: meeting.notes, headings: true),
                speakerLabels: MeetingSpeakerLabels(them: MeetingTrack.them.speakerLabel)
            )
            var answers: [Answer] = []
            for recipe in recipes {
                await model.clear()
                let started = ContinuousClock.now
                let result: Result<MeetingAnswerResult, Error>
                do {
                    result = .success(try await writer.run(recipe.request, on: input))
                } catch {
                    result = .failure(error)
                }
                let seconds = (ContinuousClock.now - started) / .seconds(1)
                let calls = await model.calls.map { Call(kind: String(describing: $0.request.kind), reply: $0.reply) }
                switch result {
                case let .success(result):
                    answers.append(Answer(
                        recipe: recipe.id,
                        answer: result.answer.sentences.isEmpty ? MeetingRecipePrompt.nothing : result.answer.plainText,
                        calls: calls,
                        error: nil,
                        seconds: seconds,
                        sentences: result.sentences.map { sentence in
                            let cite = sentence.kept?.cite
                            return Sentence(text: sentence.text, outcome: sentence.outcome.logName, cite: cite?.time, citeStart: cite?.audioStart)
                        }
                    ))
                case let .failure(error):
                    answers.append(Answer(recipe: recipe.id, answer: nil, calls: calls, error: String(describing: error), seconds: seconds, sentences: []))
                }
            }
            let run = Run(meeting: meeting.name, model: modelName, answers: answers)
            try encoder.encode(run).write(to: outputURL.appendingPathComponent("recipe-\(meeting.name)-\(modelName).json"))
        }
        await stop()
    }
}
