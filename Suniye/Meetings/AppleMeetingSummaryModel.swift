import Foundation

#if canImport(FoundationModels)
import FoundationModels

@available(macOS 26.0, *)
struct AppleMeetingSummaryModel: MeetingSummaryModel {
    var readsWholeTranscript: Bool { false }
    var addsToAnswers: Bool { true }
    var namesUser: Bool { false }
    var listsFactsByLine: Bool { false }
    var mixesUpMeetings: Bool { true }
    var learnsFromExamples: Bool { false }

    private var model: SystemLanguageModel {
        SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
    }

    func contextTokens() async -> Int {
        model.contextSize
    }

    func tokenCount(_ text: String) async -> Int? {
        guard #available(macOS 26.4, *) else { return nil }
        return try? await model.tokenCount(for: text)
    }

    /// One prompt with no separate instructions: in the Magic Format evals,
    /// single-turn prompts resisted commands inside the transcript.
    func generate(_ request: MeetingSummaryRequest) async throws -> String {
        let session = LanguageModelSession(model: model)
        do {
            // With no limit, an answer that repeats one kind of line runs until
            // the context is full and the request fails. The model cuts the
            // answer at the limit with no error.
            let response = try await session.respond(
                to: request.text,
                options: GenerationOptions(sampling: .greedy, temperature: 0, maximumResponseTokens: request.maxOutputTokens)
            )
            return response.content.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch let error as LanguageModelSession.GenerationError {
            if case .exceededContextWindowSize = error {
                throw LLMPostProcessorError.outputTruncated
            }
            throw error
        }
    }
}
#endif
