import Foundation
@testable import Suniye

/// The model of the opt-in meeting evals, named by SUNIYE_SUMMARY_EVAL_MODEL.
enum MeetingEvalModel {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// The model, and what stops it after the run. The local model reads its
    /// files from SUNIYE_SUMMARY_EVAL_LLM_DIR and runs on the llama-server of
    /// SUNIYE_LLAMA_SERVER_PATH.
    static func named(_ name: String) throws -> (MeetingSummaryModel, () async -> Void) {
        switch name {
        case "local":
            guard let folder = ProcessInfo.processInfo.environment["SUNIYE_SUMMARY_EVAL_LLM_DIR"], !folder.isEmpty else {
                throw Failure(description: "Set SUNIYE_SUMMARY_EVAL_LLM_DIR to the folder of the local model files")
            }
            let server = LlamaServer()
            let manager = LocalLLMModelManager(rootDirectoryProvider: { URL(fileURLWithPath: folder, isDirectory: true) })
            let client = LocalGemmaLlamaCppClient(locator: LocalGemmaRuntimeLocator(modelManager: manager), server: server)
            guard client.availability == .available else {
                throw Failure(description: "The local model cannot run: \(client.availability)")
            }
            return (LocalGemmaMeetingSummaryModel(client: client), { await server.stop() })
        case "apple":
            guard #available(macOS 26.0, *) else {
                throw Failure(description: "Apple Intelligence needs macOS 26")
            }
            return (AppleMeetingSummaryModel(), {})
        default:
            throw Failure(description: "SUNIYE_SUMMARY_EVAL_MODEL is local or apple, not \(name)")
        }
    }
}

/// The model of the app, and each request and reply.
actor MeetingEvalRecordingModel: MeetingSummaryModel {
    let model: MeetingSummaryModel
    nonisolated let readsWholeTranscript: Bool
    nonisolated let addsToAnswers: Bool
    nonisolated let namesUser: Bool
    nonisolated let listsFactsByLine: Bool
    nonisolated let mixesUpMeetings: Bool
    nonisolated let learnsFromExamples: Bool
    private(set) var calls: [(request: MeetingSummaryRequest, reply: String?)] = []
    /// The reply to a search words request in place of the model's, so that
    /// a run can use the words of another run.
    private(set) var searchWords: String?

    init(model: MeetingSummaryModel) {
        self.model = model
        readsWholeTranscript = model.readsWholeTranscript
        addsToAnswers = model.addsToAnswers
        namesUser = model.namesUser
        listsFactsByLine = model.listsFactsByLine
        mixesUpMeetings = model.mixesUpMeetings
        learnsFromExamples = model.learnsFromExamples
    }

    /// At most SUNIYE_SUMMARY_EVAL_CONTEXT, when it is set.
    func contextTokens() async -> Int {
        let limit = ProcessInfo.processInfo.environment["SUNIYE_SUMMARY_EVAL_CONTEXT"].flatMap { Int($0) } ?? .max
        return min(limit, await model.contextTokens())
    }

    func tokenCount(_ text: String) async -> Int? {
        await model.tokenCount(text)
    }

    func generate(_ request: MeetingSummaryRequest) async throws -> String {
        if request.kind == .searchWords, let searchWords {
            calls.append((request, searchWords))
            return searchWords
        }
        do {
            let reply = try await model.generate(request)
            calls.append((request, reply))
            return reply
        } catch let cut as MeetingSummaryCutReply {
            calls.append((request, cut.text))
            throw cut
        } catch {
            calls.append((request, nil))
            throw error
        }
    }

    func clear() {
        calls = []
    }

    func setSearchWords(_ words: String?) {
        searchWords = words
    }
}
