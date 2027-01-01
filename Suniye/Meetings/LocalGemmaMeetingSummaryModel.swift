import Foundation
import NaturalLanguage

/// The local model as a summary model. It takes the client that Magic Format
/// uses, so both run on one llama-server.
struct LocalGemmaMeetingSummaryModel: MeetingSummaryModel {
    /// A summary request can take minutes on a slow Mac: a long prefill, then
    /// up to `MeetingSummaryWriter.summaryOutputTokens` of output.
    static let generationFloorSeconds = 120.0

    let client: LocalGemmaLlamaCppClient

    var readsWholeTranscript: Bool { false }
    var addsToAnswers: Bool { false }
    var namesUser: Bool { true }
    var listsFactsByLine: Bool { true }
    var mixesUpMeetings: Bool { false }
    var learnsFromExamples: Bool { true }

    func contextTokens() async -> Int {
        LocalGemmaDefaults.contextSize
    }

    /// Nil when the server cannot count; the writer then estimates.
    func tokenCount(_ text: String) async -> Int? {
        try? await client.tokenCount(
            text,
            startupTimeoutSeconds: LocalGemmaDefaults.startupTimeoutSeconds,
            idleTimeoutSeconds: LocalGemmaDefaults.idleTimeoutSeconds
        )
    }

    func generate(_ request: MeetingSummaryRequest) async throws -> String {
        let result = try await client.generate(
            instructions: request.instructions,
            prompt: request.input,
            maxTokens: request.maxOutputTokens,
            sampling: Self.sampling(of: request.kind),
            stop: Self.stop(of: request.kind),
            startupTimeoutSeconds: LocalGemmaDefaults.startupTimeoutSeconds,
            idleTimeoutSeconds: LocalGemmaDefaults.idleTimeoutSeconds,
            timeoutSeconds: MagicFormatGenerationBudget.timeoutSeconds(
                floor: Self.generationFloorSeconds,
                inputCharacterCount: request.text.count
            )
        )
        let reply = switch request.kind {
        // A list of words that the output limit cut is still a list of words.
        case .searchWords, .topic, .wanted: result.text
        case .answer, .recap: try result.wholeSentences
        case .part: try result.completeItems(of: request)
        default: try result.untruncatedText
        }
        let text = LocalGemmaPostProcessor.sanitize(reply)
        guard !text.isEmpty else {
            throw LLMPostProcessorError.emptyOutput
        }
        return text
    }

    /// After its notes, the model can write the rules of the request again
    /// until the output limit, and that fails the summary.
    private static func stop(of kind: MeetingSummaryRequest.Kind) -> [String]? {
        switch kind {
        case .part:
            return ["\n" + MeetingSummaryPrompt.rulesStart, "\n" + MeetingSummaryPrompt.factRulesStart]
        case .join, .userNotes:
            return ["\n" + MeetingSummaryPrompt.rulesStart]
        case .summary, .overview, .answer, .recap, .searchWords, .topic, .wanted, .inEnglish, .followUpEmail:
            return nil
        }
    }

    /// The repeat penalty also counts the prompt's tokens, so a reply that
    /// copies text from the prompt loses the spaces between words.
    private static func sampling(of kind: MeetingSummaryRequest.Kind) -> LocalGemmaSampling {
        switch kind {
        case .answer, .recap, .searchWords, .topic, .wanted, .inEnglish, .followUpEmail:
            return .greedy
        case .summary, .part, .join, .userNotes, .overview:
            return .greedyWithoutRepeats
        }
    }
}

private extension ChatCompletionResult {
    /// `text`, or a cut reply of its complete items when the output limit
    /// cut it. Throws `outputTruncated` when no item is complete.
    func completeItems(of request: MeetingSummaryRequest) throws -> String {
        guard finishReason == Self.lengthStop else { return text }
        guard let complete = MeetingSummaryCutReply.complete(text, of: request) else {
            return try untruncatedText
        }
        throw MeetingSummaryCutReply(text: LocalGemmaPostProcessor.sanitize(complete))
    }

    /// `text` without the sentence that the output limit cut. Throws when
    /// the text has no other sentence.
    var wholeSentences: String {
        get throws {
            guard finishReason == Self.lengthStop else { return text }
            let tokenizer = NLTokenizer(unit: .sentence)
            tokenizer.string = text
            guard let last = tokenizer.tokens(for: text.startIndex ..< text.endIndex).last, last.lowerBound > text.startIndex else {
                return try untruncatedText
            }
            return String(text[..<last.lowerBound])
        }
    }
}
