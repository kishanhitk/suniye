import Foundation
import SuniyeAnalytics

nonisolated enum LLMPostProcessorError: LocalizedError {
    case invalidConfiguration(String)
    case timeout
    case unauthorized
    case provider(String)
    case malformedResponse
    case emptyOutput
    /// The provider stopped on a length limit, so the output is only a prefix
    /// of the answer. Callers fall back to the untouched input.
    case outputTruncated
    case network(String)

    var errorDescription: String? {
        switch self {
        case let .invalidConfiguration(reason):
            return "Invalid LLM configuration: \(reason)"
        case .timeout:
            return "LLM request timed out"
        case .unauthorized:
            return "LLM authorization failed"
        case let .provider(reason):
            return "LLM provider error: \(reason)"
        case .malformedResponse:
            return "LLM provider returned malformed response"
        case .emptyOutput:
            return "LLM returned empty output"
        case .outputTruncated:
            return "LLM output stopped at a length limit"
        case let .network(reason):
            return "Network error: \(reason)"
        }
    }

    /// `error` itself when it is an `LLMPostProcessorError`, else `.provider`
    /// with its description (a cancel included).
    init(wrapping error: Error) {
        self = error as? LLMPostProcessorError ?? .provider(error.localizedDescription)
    }

    var logValue: String {
        switch self {
        case .invalidConfiguration:
            return "invalid_config"
        case .timeout:
            return "timeout"
        case .unauthorized:
            return "unauthorized"
        case .provider:
            return "provider_error"
        case .malformedResponse:
            return "malformed_response"
        case .emptyOutput:
            return "empty_output"
        case .outputTruncated:
            return "output_truncated"
        case .network:
            return "network"
        }
    }
}

extension CleanupFallbackReason {
    init(_ error: LLMPostProcessorError) {
        switch error {
        case .invalidConfiguration: self = .invalidConfig
        case .timeout: self = .timeout
        case .unauthorized: self = .unauthorized
        case .provider: self = .providerError
        case .malformedResponse: self = .malformedResponse
        case .emptyOutput: self = .emptyOutput
        case .outputTruncated: self = .outputTruncated
        case .network: self = .network
        }
    }
}
