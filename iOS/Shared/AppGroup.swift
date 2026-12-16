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
    /// The keyboard learns the user's words and word pairs, and uses them.
    case personalizedSuggestions
    /// The delete key right after an autocorrection puts the typed word back.
    case deleteUndoesCorrection
    /// The top-row letters show the digits 1 to 0, and a long press types the digit.
    case topRowNumbers
    /// A row with the digits 1 to 0 sits above the keys.
    case numberRow
    /// Apple Intelligence corrects and formats each dictation before it goes in.
    case magicFormat
    /// The keyboard keeps the text that the user copies.
    case clipboardHistory

    var defaultValue: Bool {
        switch self {
        case .magicFormat, .clipboardHistory, .numberRow: false
        case .characterPreview, .keyHaptics, .autoCapitalization, .autoCorrection, .enablesCapsLock,
             .smartPunctuation, .periodShortcut, .predictiveText, .personalizedSuggestions,
             .deleteUndoesCorrection, .topRowNumbers: true
        }
    }

    var isOn: Bool {
        AppGroup.defaults?.object(forKey: rawValue) as? Bool ?? defaultValue
    }
}

/// The app counts the user's resets of the learned words. When the count changes, the keyboard
/// forgets the words that it learned and the suggestions that the user removed. The keyboard keeps
/// those words in its own storage, which the app cannot change.
nonisolated enum LearnedWordsReset {
    private static let key = "learnedWordsResets"

    static func count(in defaults: UserDefaults?) -> Int {
        defaults?.integer(forKey: key) ?? 0
    }

    static func request(in defaults: UserDefaults?) {
        defaults?.set(count(in: defaults) + 1, forKey: key)
    }
}
