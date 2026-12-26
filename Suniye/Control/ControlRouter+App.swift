import Foundation
import SuniyeControl

extension ControlRouter {
    func status() -> StatusResult {
        let live = meetings.live
        let meeting: String
        if let live {
            meeting = live.isPaused ? "paused" : "recording"
        } else {
            meeting = "none"
        }
        return StatusResult(
            appVersion: Self.bundleString("CFBundleShortVersionString"),
            build: Self.bundleString("CFBundleVersion"),
            variant: Self.variant.rawValue,
            commandLineAccess: appState.commandLineAccessEnabled,
            setupComplete: appState.hasCompletedCoreOnboarding,
            microphone: appState.hasMicPermission ? "granted" : "not-granted",
            accessibility: appState.hasAccessibilityPermission ? "granted" : "not-granted",
            dictationModel: appState.currentASRModelEntry.displayName,
            dictationModelState: Self.kebabCase(appState.phase.rawValue),
            magicFormat: appState.llmEnabled,
            magicFormatEngine: Self.engineName(appState.activeMagicFormatEngine),
            apiKey: appState.hasLLMAPIKey ? "set" : "not-set",
            meeting: meeting,
            recordingMeetingId: live.map { Self.idText($0.id) },
            cliPath: toolPath
        )
    }

    func version() -> VersionResult {
        VersionResult(
            appVersion: Self.bundleString("CFBundleShortVersionString"),
            build: Self.bundleString("CFBundleVersion"),
            protocolVersion: ControlProtocol.version,
            variant: Self.variant.rawValue
        )
    }

    func open(_ params: OpenParams) throws -> DoneResult {
        guard let destination = Self.destination(for: params.page) else {
            throw ControlError(.invalidValue, "Suniye has no page \(params.page).", allowed: Self.pageNames)
        }
        appState.openMainWindow(at: destination)
        return DoneResult()
    }

    static var pageNames: [String] {
        MainWindowSection.allCases.map(\.rawValue) + SettingsPane.allCases.map { "settings/\(kebabCase($0.rawValue))" }
    }

    static func destination(for page: String) -> MainWindowDestination? {
        if let section = MainWindowSection(rawValue: page) {
            return section == .settings ? .settings() : .section(section)
        }
        let prefix = "settings/"
        guard page.hasPrefix(prefix) else { return nil }
        let name = page.dropFirst(prefix.count)
        return SettingsPane.allCases.first { kebabCase($0.rawValue) == name }.map { .settings($0) }
    }

    /// The names that `settings` and `status` use for each engine.
    static func engineName(_ engine: MagicFormatEngine) -> String {
        switch engine {
        case .appleFoundationModels:
            return "apple-intelligence"
        case .localGemma:
            return "local-model"
        case .openAICompatible:
            return "api-endpoint"
        }
    }

    static var variant: ControlVariant {
        ControlVariant(bundleIdentifier: Bundle.main.bundleIdentifier ?? "")
    }

    private static func bundleString(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
    }
}
