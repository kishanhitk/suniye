import Foundation

#if canImport(FoundationModels)
import FoundationModels
#endif

protocol AppleFoundationModelsClient {
    var availability: AppleFoundationModelsAvailability { get }
    func generate(instructions: String, prompt: String) async throws -> String
}

final class AppleFoundationModelsPostProcessor {
    private let client: AppleFoundationModelsClient

    init(client: AppleFoundationModelsClient = AppleFoundationModelsPostProcessor.makeDefaultClient()) {
        self.client = client
    }

    var availability: AppleFoundationModelsAvailability {
        client.availability
    }

    func polish(text: String, config: AppleMagicFormatConfig) async throws -> String {
        try await Generator(client: client).polish(
            text: text,
            systemPrompt: config.systemPrompt,
            keywords: config.keywords,
            timeoutFloorSeconds: config.timeoutSeconds
        )
    }

    func generate(instructions: String, userText: String, config: AppleMagicFormatConfig) async throws -> String {
        try await Generator(client: client).rewrite(
            instructions: instructions,
            userText: userText,
            timeoutFloorSeconds: config.timeoutSeconds
        )
    }

    func testSetup(config: AppleMagicFormatConfig) async throws {
        try Generator(client: client).checkReady()
    }

    private static func makeDefaultClient() -> AppleFoundationModelsClient {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return LiveAppleFoundationModelsClient()
        }
        #endif

        return UnsupportedAppleFoundationModelsClient()
    }

    /// Turns a cancel into `.provider`.
    private struct Generator: MagicFormatGenerator {
        let client: AppleFoundationModelsClient

        var usesSingleTurnPrompt: Bool { true }

        func checkReady() throws {
            let availability = client.availability
            guard availability.isAvailable else {
                throw LLMPostProcessorError.invalidConfiguration(availability.logValue)
            }
        }

        func sanitize(_ raw: String) -> String {
            MagicFormatOutputSanitizer.sanitize(raw)
        }

        func generation(for request: MagicFormatGenerationRequest, timeoutSeconds: Double) async throws -> ChatCompletionResult {
            do {
                let text = try await withDeadline(seconds: timeoutSeconds) {
                    try await client.generate(instructions: request.instructions, prompt: request.prompt)
                }
                return ChatCompletionResult(text: text, timings: nil, finishReason: nil)
            } catch is TimeoutError {
                throw LLMPostProcessorError.timeout
            } catch {
                throw LLMPostProcessorError(wrapping: error)
            }
        }
    }
}

struct UnsupportedAppleFoundationModelsClient: AppleFoundationModelsClient {
    var availability: AppleFoundationModelsAvailability {
        .unsupportedSDKOrRuntime
    }

    func generate(instructions: String, prompt: String) async throws -> String {
        throw LLMPostProcessorError.invalidConfiguration(AppleFoundationModelsAvailability.unsupportedSDKOrRuntime.logValue)
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
private struct LiveAppleFoundationModelsClient: AppleFoundationModelsClient {
    var availability: AppleFoundationModelsAvailability {
        mapAvailability(model.availability)
    }

    private var model: SystemLanguageModel {
        SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
    }

    func generate(instructions: String, prompt: String) async throws -> String {
        let activeModel = model
        // Empty instructions means single-turn: everything is in `prompt`, so create
        // the session without a separate system-instruction channel (this is what makes
        // the model resist transcript-embedded injection commands).
        let session = instructions.isEmpty
            ? LanguageModelSession(model: activeModel)
            : LanguageModelSession(model: activeModel, instructions: instructions)
        let options = GenerationOptions(
            sampling: .greedy,
            temperature: 0
        )
        let response = try await session.respond(to: prompt, options: options)
        return response.content
    }

    private func mapAvailability(_ availability: SystemLanguageModel.Availability) -> AppleFoundationModelsAvailability {
        switch availability {
        case .available:
            return .available
        case let .unavailable(reason):
            switch reason {
            case .deviceNotEligible:
                return .deviceNotEligible
            case .appleIntelligenceNotEnabled:
                return .appleIntelligenceNotEnabled
            case .modelNotReady:
                return .modelNotReady
            @unknown default:
                return .unsupportedSDKOrRuntime
            }
        }
    }
}
#endif
