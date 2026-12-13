import FoundationModels
import os

/// Corrects and formats a transcript with Apple Intelligence, with the prompt and the checks of
/// the Mac app's Apple Intelligence engine. One time limit covers all of its attempts.
enum MagicFormat {
    private nonisolated static let log = Logger(category: "magic-format")
    /// The time that a format gets before the part for the length of its text.
    private static let timeFloor: Double = 12

    /// The user turned it on in Settings, and Apple Intelligence is ready on this iPhone.
    static var isOn: Bool {
        isChosen && isAvailable
    }

    static var isChosen: Bool {
        SharedSetting.isOn(SharedSetting.magicFormat, default: SharedSetting.magicFormatDefault)
    }

    static var isAvailable: Bool {
        model.availability == .available
    }

    /// The formatted text, or nil to keep `text` when Apple Intelligence fails or runs out of
    /// time. At the time limit it returns without waiting for the model to stop.
    static func format(_ text: String) async -> String? {
        let start = ContinuousClock.now
        let seconds = MagicFormatGenerationBudget.timeoutSeconds(floor: timeFloor, inputCharacterCount: text.count)
        let model = model
        do {
            let formatted = try await withDeadline(seconds: seconds) {
                try await MagicFormatPipeline.polish(
                    text: text,
                    systemPrompt: AppleMagicFormatPrompt.standard,
                    keywords: [],
                    singleTurn: true,
                    sanitize: MagicFormatOutputSanitizer.sanitize
                ) { request in
                    let session = LanguageModelSession(model: model)
                    let options = GenerationOptions(samplingMode: .greedy, temperature: 0)
                    return try await session.respond(to: request.prompt, options: options).content
                }
            }
            log.notice("Formatted \(text.count) characters in \(ContinuousClock.now - start, privacy: .public)")
            return formatted
        } catch {
            log.error("The transcript stays as it is: \(error, privacy: .public)")
            return nil
        }
    }

    private static var model: SystemLanguageModel {
        SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
    }
}
