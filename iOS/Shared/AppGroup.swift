import Foundation

/// The container and the settings that the app and the keyboard share. The keyboard reaches them
/// only with Full Access.
nonisolated enum AppGroup {
    static let identifier = "group.dev.suniye.ios"

    /// Nil when the build has no App Group, or the keyboard has no Full Access.
    static var container: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    static var defaults: UserDefaults? {
        UserDefaults(suiteName: identifier)
    }
}

/// The settings that the app writes and the keyboard reads.
nonisolated enum SharedSetting {
    /// The keyboard taps the Taptic Engine on each key press. iOS gives a keyboard no way to read
    /// the iOS keyboard haptics setting, so Suniye has its own.
    static let keyHaptics = "keyHaptics"
    static let keyHapticsDefault = true
    /// Apple Intelligence corrects and formats each dictation before it goes in.
    static let magicFormat = "magicFormat"
    static let magicFormatDefault = false

    static func isOn(_ key: String, default value: Bool) -> Bool {
        AppGroup.defaults?.object(forKey: key) as? Bool ?? value
    }
}
