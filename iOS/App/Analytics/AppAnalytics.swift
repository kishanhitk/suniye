import Darwin
import Foundation
import SuniyeAnalytics
import SwiftUI

/// The app's analytics client. It also sends the keyboard's events.
enum AppAnalytics {
    /// Starts the client, and tells whether the app runs for the first time: it has no analytics
    /// settings yet, and setup has not finished. A `NoopAnalytics` when the build has no endpoint or
    /// no App Group.
    static func start(setupFinished: Bool) -> (analytics: any Analytics, firstLaunch: Bool) {
        guard
            let raw = Bundle.main.object(forInfoDictionaryKey: "SuniyeAnalyticsEndpointURL") as? String,
            let endpoint = URL(string: raw),
            let store = AnalyticsStorage.store
        else {
            return (NoopAnalytics(), false)
        }
        let firstLaunch = store.peek() == nil && !setupFinished
        let info = Bundle.main.infoDictionary
        let device = DeviceProfileReader.read()
        let client = AnalyticsClient(
            identity: AnalyticsIdentity(
                installID: store.loadOrCreate().installID,
                appVersion: info?["CFBundleShortVersionString"] as? String ?? "0",
                build: info?["CFBundleVersion"] as? String ?? "0",
                channel: "ios",
                isDebug: AnalyticsStorage.isDebug,
                device: device
            ),
            store: store,
            queue: EventQueue(fileURL: .applicationSupportDirectory.appending(path: "Analytics/queue.jsonl")),
            uploader: AnalyticsUploader(endpoint: endpoint),
            spool: AnalyticsStorage.spool
        )
        client.start()
        return (client, firstLaunch)
    }

    static func launch(firstLaunch: Bool, nanoReady: Bool) -> AnalyticsEvent {
        .appLaunch(device: DeviceProfileReader.read(), settings: settings(nanoReady: nanoReady), firstLaunch: firstLaunch)
    }

    private static func settings(nanoReady: Bool) -> SettingsSnapshot {
        var values: [String: AnalyticsValue] = [
            "magic_format_available": .bool(MagicFormat.isAvailable),
            "nano_ready": .bool(nanoReady),
        ]
        for setting in SharedSetting.allCases {
            values[setting.analyticsName] = .bool(setting.isOn)
        }
        return SettingsSnapshot(values)
    }
}

private extension SharedSetting {
    var analyticsName: String {
        switch self {
        case .characterPreview: "character_preview"
        case .keyHaptics: "key_haptics"
        case .autoCapitalization: "auto_capitalization"
        case .autoCorrection: "auto_correction"
        case .enablesCapsLock: "caps_lock"
        case .smartPunctuation: "smart_punctuation"
        case .periodShortcut: "period_shortcut"
        case .predictiveText: "predictive_text"
        case .personalizedSuggestions: "personalized_suggestions"
        case .deleteUndoesCorrection: "delete_undoes_correction"
        case .topRowNumbers: "top_row_numbers"
        case .numberRow: "number_row"
        case .magicFormat: "magic_format_enabled"
        case .clipboardHistory: "clipboard_history"
        }
    }
}

/// A coarse profile of the iPhone: values that many phones share. RAM is rounded to the sizes that
/// iPhones ship with.
private enum DeviceProfileReader {
    static func read() -> DeviceProfile {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return DeviceProfile(
            osVersion: SafeLabel("\(os.majorVersion).\(os.minorVersion)"),
            arch: SafeLabel(architecture),
            model: SafeLabel(model.replacing(",", with: "-")),
            chip: nil,
            ramGB: roundedRAM(ProcessInfo.processInfo.physicalMemory),
            cpuCores: sysctlInt("hw.physicalcpu") ?? ProcessInfo.processInfo.processorCount,
            perfCores: sysctlInt("hw.perflevel0.physicalcpu"),
            effCores: sysctlInt("hw.perflevel1.physicalcpu"),
            language: SafeLabel(Locale.current.language.languageCode?.identifier ?? "en")
        )
    }

    private static var architecture: String {
        #if arch(arm64)
        "arm64"
        #else
        "x86_64"
        #endif
    }

    /// "iPhone14,4" on a phone. The simulator names the phone that it simulates.
    private static var model: String {
        #if targetEnvironment(simulator)
        return "simulator-" + (ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? "unknown")
        #else
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        #endif
    }

    private static func roundedRAM(_ bytes: UInt64) -> Int {
        let gigabytes = Double(bytes) / 1_073_741_824
        let sizes = [2, 3, 4, 6, 8, 12, 16]
        return sizes.min { abs(Double($0) - gigabytes) < abs(Double($1) - gigabytes) }!
    }

    private static func sysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return Int(value)
    }
}

extension EnvironmentValues {
    @Entry var analytics: any Analytics = NoopAnalytics()
}
