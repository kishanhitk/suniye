import Foundation
import SuniyeControl

/// One setting that the command line reads, and maybe changes. The keys are
/// written out here; the title and the hint come from the settings catalog,
/// so the command uses the words that the app shows. A change goes through
/// the same setter as the switch or the menu in Settings.
@MainActor
struct ControlSetting {
    let key: String
    let row: SettingsRowID
    let read: (AppState) -> String?
    /// Checks and applies a value. nil: no command changes the setting.
    let write: ((AppState, String) async throws -> Void)?
    /// For `settings list`: which values a set takes now.
    let policy: (AppState) -> (change: SettingChange, values: [String]?)
    /// nil: the setting is there when its row shows in Settings.
    var availability: ((AppState) -> Bool)?

    func isAvailable(in appState: AppState) -> Bool {
        availability?(appState) ?? row.isAvailable(in: appState)
    }

    static var all: [ControlSetting] {
        [
            toggle("echo-cancellation", .echoCancellation, \.echoCancellationEnabled),
            toggle("sound-feedback", .soundFeedback, \.soundFeedbackEnabled),
            toggle("press-enter-after-pasting", .pressEnterAfterPasting, \.autoSubmitEnabled),
            toggle("hide-from-clipboard-history", .hideFromClipboardHistory, \.hidesDictationsFromClipboardHistory),
            toggle("restore-clipboard-after-paste", .restoreClipboardAfterPaste, \.restoresClipboardAfterPaste),
            toggle("live-transcription-preview", .liveTranscriptionPreview, \.liveTranscriptionPreviewEnabled),
            toggle("hide-while-idle", .hideWhileIdle, \.hideFloatingIndicatorWhenIdle),
            toggle("show-meeting-time", .showMeetingTime, \.showsMeetingTime),
            toggle("keep-learning", .keepLearning, \.learnFromEditsEnabled),
            choice(
                "theme", .theme,
                AppAppearance.allCases.map { (name: $0.rawValue, value: $0) },
                read: { $0.appearance },
                write: { $0.appearance = $1 }
            ),
            inputDevice,
            launchAtLogin,
            choice(
                "keep-alive", .keepAlive,
                LocalLLMKeepAlive.allCases.map { (name: ControlRouter.kebabCase($0.rawValue), value: $0) },
                read: { $0.localModelKeepAlive },
                write: { $0.localModelKeepAlive = $1 }
            ),
            defaultTemplate,
            choice(
                "keep-meeting-audio", .keepMeetingAudio,
                MeetingAudioRetention.allCases.map { (name: ControlRouter.kebabCase($0.rawValue), value: $0) },
                read: { $0.meetings.settings.audioRetention },
                write: { appState, value in appState.meetings.updateSettings { $0.audioRetention = value } }
            ),
            choice(
                "keep-transcripts", .keepTranscripts,
                MeetingTranscriptRetention.allCases.map { (name: ControlRouter.kebabCase($0.rawValue), value: $0) },
                read: { $0.meetings.settings.transcriptRetention },
                write: { appState, value in appState.meetings.updateSettings { $0.transcriptRetention = value } }
            ),
            choice(
                "when-a-call-starts", .whenACallStarts,
                MeetingCallStartAction.allCases.map { (name: ControlRouter.kebabCase($0.rawValue), value: $0) },
                read: { $0.meetings.settings.callStartAction },
                write: { appState, value in appState.meetings.updateSettings { $0.callStartAction = value } },
                needsApproval: ["record-automatically"]
            ),
            neverAskFor,
            magicFormat,
            magicFormatEngine,
            choice(
                "summary-model", .summaryModel,
                [
                    (name: "automatic", value: MeetingSummaryModelChoice.automatic),
                    (name: "chatgpt", value: .chatGPT),
                    (name: "api-endpoint", value: .apiEndpoint),
                ],
                read: { $0.meetings.settings.summaryModel },
                write: { appState, value in appState.meetings.updateSettings { $0.summaryModel = value } },
                needsApproval: ["chatgpt", "api-endpoint"]
            ),
            choice(
                "share-anonymous-analytics", .shareAnonymousAnalytics,
                [(name: "on", value: true), (name: "off", value: false)],
                read: { $0.shareAnalyticsEnabled },
                write: { $0.shareAnalyticsEnabled = $1 },
                needsApproval: ["on"]
            ),
            choice(
                "check-automatically", .checkAutomatically,
                [(name: "on", value: true), (name: "off", value: false)],
                read: { $0.automaticallyChecksForUpdates },
                write: { $0.setAutomaticallyChecksForUpdates($1) },
                needsApproval: ["off"]
            ),
            choice(
                "update-channel", .updateChannel,
                UpdateChannel.allCases.map { (name: $0.rawValue, value: $0) },
                read: { $0.updateChannel },
                write: { $0.setUpdateChannel($1) },
                needsApproval: Set(UpdateChannel.allCases.map(\.rawValue))
            ),
            readOnly("command-line-access", .commandLineAccess) { $0.commandLineAccessEnabled ? "on" : "off" },
            readOnly("microphone", .microphonePermission) { $0.hasMicPermission ? "granted" : "not-granted" },
            readOnly("accessibility", .accessibilityPermission) { $0.hasAccessibilityPermission ? "granted" : "not-granted" },
            readOnly("speech-model", .speechModel) { $0.currentASRModelEntry.displayName },
            readOnly("model-languages", .modelLanguages) { $0.currentASRModelEntry.languageSummary },
            readOnly("transcript-model", .transcriptModel) { appState in
                appState.meetings.settings.transcriptModel.map { ASRModelCatalog.entry(for: $0).displayName } ?? "same as dictation"
            },
            readOnly("version", .version) { _ in Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String },
            readOnly("hold-to-dictate", .holdToDictate) { _ in nil },
            readOnly("paste-last-transcript", .pasteLastTranscript) { _ in nil },
            readOnly("hold-to-edit-selection", .holdToEditSelection) { _ in nil },
            readOnly("indicator-position", .indicatorPosition) { _ in nil },
            readOnly("model-speed", .modelSpeed) { _ in nil },
            readOnly("model-on-disk", .modelOnDisk) { _ in nil },
            readOnly("model-status", .modelStatus) { _ in nil },
            readOnly("meeting-files", .meetingFiles) { _ in nil },
        ]
    }

    static func named(_ key: String) -> ControlSetting? {
        all.first { $0.key == key }
    }

    // MARK: - Kinds

    private static func toggle(_ key: String, _ row: SettingsRowID, _ keyPath: ReferenceWritableKeyPath<AppState, Bool>) -> ControlSetting {
        choice(key, row, [(name: "on", value: true), (name: "off", value: false)], read: { $0[keyPath: keyPath] }, write: { $0[keyPath: keyPath] = $1 })
    }

    /// A setting with named values. A value in `needsApproval` waits for the
    /// approval card of phase 2.
    private static func choice<Value: Equatable>(
        _ key: String,
        _ row: SettingsRowID,
        _ cases: [(name: String, value: Value)],
        read: @escaping (AppState) -> Value,
        write: @escaping (AppState, Value) -> Void,
        needsApproval: Set<String> = []
    ) -> ControlSetting {
        let allowed = cases.map(\.name).filter { !needsApproval.contains($0) }
        return ControlSetting(
            key: key,
            row: row,
            read: { appState in
                let current = read(appState)
                return cases.first { $0.value == current }?.name
            },
            write: { appState, name in
                guard let match = cases.first(where: { $0.name == name }) else {
                    throw ControlError(.invalidValue, "\(key) takes \(cases.map(\.name).joined(separator: ", ")).", allowed: allowed)
                }
                guard !needsApproval.contains(name) else {
                    throw approvalError(key, name)
                }
                write(appState, match.value)
            },
            policy: { _ in
                if needsApproval.isEmpty {
                    return (.yes, allowed)
                }
                return allowed.isEmpty ? (.approval, nil) : (.someValues, allowed)
            }
        )
    }

    private static func readOnly(_ key: String, _ row: SettingsRowID, read: @escaping (AppState) -> String?) -> ControlSetting {
        ControlSetting(key: key, row: row, read: read, write: nil, policy: { _ in (.no, nil) })
    }

    static func approvalError(_ key: String, _ value: String) -> ControlError {
        ControlError(
            .needsApproval,
            "Setting \(key) to \(value) needs your approval in Suniye. Change it in Settings for now."
        )
    }

    private static func onOff(_ key: String, _ value: String) throws -> Bool {
        switch value {
        case "on":
            return true
        case "off":
            return false
        default:
            throw ControlError(.invalidValue, "\(key) takes on or off.", allowed: ["on", "off"])
        }
    }

    // MARK: - Settings with their own rules

    /// Settings hides the engine while Magic Format is off, but the command
    /// must pick an engine on the Mac before it can turn Magic Format on.
    private static var magicFormatEngine: ControlSetting {
        var setting = choice(
            "magic-format-engine", .magicFormatEngine,
            [
                (name: "automatic", value: MagicFormatProvider.automatic),
                (name: "apple-intelligence", value: .appleFoundationModels),
                (name: "local-model", value: .localGemma),
                (name: "api-endpoint", value: .openAICompatible),
            ],
            read: { $0.llmProvider },
            write: { $0.llmProvider = $1 },
            // Automatic falls back to the API endpoint when no model on the Mac can run.
            needsApproval: ["automatic", "api-endpoint"]
        )
        setting.availability = { _ in true }
        return setting
    }

    private static var inputDevice: ControlSetting {
        ControlSetting(
            key: "input-device",
            row: .inputDevice,
            read: { $0.microphone.selectedInputDeviceID ?? "system-default" },
            write: { appState, value in
                if value == "system-default" {
                    appState.microphone.selectedInputDeviceID = nil
                    return
                }
                let available = appState.microphone.availableInputDevices.filter(\.isAvailable)
                if let device = available.first(where: { $0.id == value }) {
                    appState.microphone.selectedInputDeviceID = device.id
                    return
                }
                let named = available.filter { $0.name == value }
                guard named.count == 1, let device = named.first else {
                    throw ControlError(
                        .invalidValue,
                        named.isEmpty
                            ? "No microphone that can record has the ID or name \(value). settings get input-device lists them."
                            : "\(named.count) microphones have that name. Give the ID from settings get input-device.",
                        allowed: ["system-default"] + available.map(\.id)
                    )
                }
                appState.microphone.selectedInputDeviceID = device.id
            },
            policy: { appState in (.yes, ["system-default"] + appState.microphone.availableInputDevices.filter(\.isAvailable).map(\.id)) }
        )
    }

    private static var launchAtLogin: ControlSetting {
        ControlSetting(
            key: "launch-at-login",
            row: .launchAtLogin,
            read: { $0.launchAtLoginEnabledForUI ? "on" : "off" },
            write: { appState, value in
                appState.setLaunchAtLoginEnabled(try onOff("launch-at-login", value))
                if let error = appState.launchAtLoginError {
                    throw ControlError(.saveFailed, error)
                }
            },
            policy: { _ in (.yes, ["on", "off"]) }
        )
    }

    private static var defaultTemplate: ControlSetting {
        ControlSetting(
            key: "default-template",
            row: .defaultTemplate,
            read: { $0.meetings.settings.templateID },
            write: { appState, value in
                let ids = [MeetingTemplate.automaticID] + (await appState.meetings.templates.templates().map(\.id))
                guard ids.contains(value) else {
                    throw ControlError(.invalidValue, "No template with the ID \(value). templates list shows them.", allowed: ids)
                }
                appState.meetings.updateSettings { $0.templateID = value }
            },
            policy: { _ in (.yes, nil) }
        )
    }

    /// Bundle IDs, separated by commas; an empty value clears the list.
    private static var neverAskFor: ControlSetting {
        ControlSetting(
            key: "never-ask-for",
            row: .neverAskFor,
            read: { $0.meetings.settings.neverAskBundleIDs.joined(separator: ",") },
            write: { appState, value in
                let ids = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                appState.meetings.updateSettings { $0.neverAskBundleIDs = ids }
            },
            policy: { _ in (.yes, nil) }
        )
    }

    /// Magic Format on can send dictation to the API endpoint, now or later
    /// when Automatic falls back to it, so only an explicit model on the Mac
    /// turns it on without approval.
    private static var magicFormat: ControlSetting {
        ControlSetting(
            key: "magic-format",
            row: .magicFormat,
            read: { $0.llmEnabled ? "on" : "off" },
            write: { appState, value in
                let on = try onOff("magic-format", value)
                if on, !onDevice(appState.llmProvider) {
                    throw approvalError("magic-format", value)
                }
                appState.llmEnabled = on
            },
            policy: { appState in onDevice(appState.llmProvider) ? (.yes, ["on", "off"]) : (.someValues, ["off"]) }
        )
    }

    private static func onDevice(_ provider: MagicFormatProvider) -> Bool {
        provider == .appleFoundationModels || provider == .localGemma
    }
}

extension ControlRouter {
    func listSettings() -> SettingsListResult {
        SettingsListResult(settings: ControlSetting.all.filter { $0.isAvailable(in: appState) }.map { setting in
            let policy = setting.row.isEnabled(in: appState) ? setting.policy(appState) : (change: SettingChange.no, values: nil)
            return SettingItem(
                key: setting.key,
                title: setting.row.title,
                hint: setting.row.currentInfo(in: appState),
                value: setting.read(appState),
                change: policy.change,
                values: policy.values
            )
        })
    }

    func getSetting(_ params: KeyParams) throws -> SettingValueResult {
        let setting = try availableSetting(params.key)
        var result = SettingValueResult(key: setting.key, title: setting.row.title, value: setting.read(appState))
        if setting.row.isEnabled(in: appState) {
            result.values = setting.policy(appState).values
        }
        if setting.key == "input-device" {
            let selected = appState.microphone.selectedInputDeviceID
            result.devices = appState.microphone.availableInputDevices.map {
                InputDeviceItem(id: $0.id, name: $0.name, available: $0.isAvailable, selected: $0.id == selected)
            }
        }
        return result
    }

    func setSetting(_ params: SettingSetParams) async throws -> SettingValueResult {
        let setting = try availableSetting(params.key)
        guard let write = setting.write else {
            throw ControlError(.readOnly, "No command changes \(setting.key). Change it in Suniye.")
        }
        guard setting.row.isEnabled(in: appState) else {
            throw ControlError(.readOnly, setting.row.currentInfo(in: appState) ?? "\(setting.row.title) cannot change now.")
        }
        try await write(appState, params.value)
        return SettingValueResult(key: setting.key, title: setting.row.title, value: setting.read(appState))
    }

    private func availableSetting(_ key: String) throws -> ControlSetting {
        guard let setting = ControlSetting.named(key) else {
            throw ControlError(.notFound, "No setting named \(key). settings list shows them.")
        }
        guard setting.isAvailable(in: appState) else {
            throw ControlError(.readOnly, "\(setting.row.title) is not available in this build or setup.")
        }
        return setting
    }
}
