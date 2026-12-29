import Foundation

struct LLMConfig: Equatable {
    let modelId: String
    let endpointURL: URL
    let systemPrompt: String
    let keywords: [String]
    let timeoutSeconds: Double
    let apiKey: String
}

struct AppleMagicFormatConfig: Equatable {
    let systemPrompt: String
    let keywords: [String]
    let timeoutSeconds: Double
}

struct LocalGemmaMagicFormatConfig: Equatable {
    let systemPrompt: String
    let keywords: [String]
    let startupTimeoutSeconds: Double
    let generationTimeoutSeconds: Double
    let idleTimeoutSeconds: Double
}

enum AppleFoundationModelsAvailability: Equatable {
    case available
    case deviceNotEligible
    case appleIntelligenceNotEnabled
    case modelNotReady
    case unsupportedSDKOrRuntime

    var isAvailable: Bool {
        self == .available
    }

    var statusText: String {
        switch self {
        case .available:
            return "Apple Intelligence ready."
        case .deviceNotEligible:
            return "Apple Intelligence is not available on this Mac."
        case .appleIntelligenceNotEnabled:
            return "Turn on Apple Intelligence in System Settings."
        case .modelNotReady:
            return "Apple Intelligence model is downloading or preparing."
        case .unsupportedSDKOrRuntime:
            return "Apple Intelligence requires macOS 26 or newer."
        }
    }

    var logValue: String {
        switch self {
        case .available:
            return "available"
        case .deviceNotEligible:
            return "device_not_eligible"
        case .appleIntelligenceNotEnabled:
            return "apple_intelligence_not_enabled"
        case .modelNotReady:
            return "model_not_ready"
        case .unsupportedSDKOrRuntime:
            return "unsupported_sdk_or_runtime"
        }
    }
}

enum LocalGemmaAvailability: Equatable {
    case available
    case unsupportedHardware
    case runtimeUnavailable
    case modelNotInstalled

    var isAvailable: Bool {
        self == .available
    }

    var statusText: String {
        switch self {
        case .available:
            return "Local model ready."
        case .unsupportedHardware:
            return "Local model requires Apple Silicon."
        case .runtimeUnavailable:
            return "Local model runtime is not available."
        case .modelNotInstalled:
            return "Local model is not installed."
        }
    }

    var logValue: String {
        switch self {
        case .available:
            return "available"
        case .unsupportedHardware:
            return "unsupported_hardware"
        case .runtimeUnavailable:
            return "runtime_unavailable"
        case .modelNotInstalled:
            return "model_not_installed"
        }
    }
}

extension LLMPostProcessorError {
    init(_ error: ChatCompletionError) {
        switch error {
        case .timeout:
            self = .timeout
        case .unauthorized:
            self = .unauthorized
        case let .provider(reason):
            self = .provider(reason)
        case .malformedResponse:
            self = .malformedResponse
        case let .network(reason):
            self = .network(reason)
        }
    }
}

extension ChatCompletionResult {
    /// `text`, unless the provider stopped on a length limit (`max_tokens` or a
    /// full context window): then `text` is a prefix of the answer and the only
    /// honest result is an error.
    var untruncatedText: String {
        get throws {
            guard finishReason != Self.lengthStop else {
                throw LLMPostProcessorError.outputTruncated
            }
            return text
        }
    }
}
