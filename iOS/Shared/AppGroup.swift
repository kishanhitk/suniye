import Foundation

/// The container and the settings that the app and the keyboard share. Without Full Access, the
/// keyboard can read them but not write them.
nonisolated enum AppGroup {
    /// Nil when the build has no App Group.
    static var container: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: BuildIdentity.appGroup)
    }

    static var defaults: UserDefaults? {
        UserDefaults(suiteName: BuildIdentity.appGroup)
    }
}

/// The settings that the app writes and the keyboard reads. iOS gives a keyboard no way to read
/// the iOS keyboard settings, so Suniye has its own typing settings.
nonisolated enum SharedSetting: String, CaseIterable {
    case characterPreview
    /// The keyboard taps the Taptic Engine on each key press.
    case keyHaptics
    case autoCapitalization
    case autoCorrection
    case enablesCapsLock
    case smartPunctuation
    case periodShortcut
    case predictiveText
    /// Apple Intelligence corrects and formats each dictation before it goes in.
    case magicFormat
    /// The keyboard keeps the text that the user copies.
    case clipboardHistory

    var defaultValue: Bool {
        switch self {
        case .magicFormat, .clipboardHistory: false
        case .characterPreview, .keyHaptics, .autoCapitalization, .autoCorrection, .enablesCapsLock,
             .smartPunctuation, .periodShortcut, .predictiveText: true
        }
    }

    var isOn: Bool {
        AppGroup.defaults?.object(forKey: rawValue) as? Bool ?? defaultValue
    }
}
