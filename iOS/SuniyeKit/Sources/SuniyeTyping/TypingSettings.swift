/// The user's typing settings. Each one turns its behavior off even in fields that allow it.
public struct TypingSettings: Equatable, Sendable {
    public var autoCapitalization: Bool
    /// Replaces a misspelled word at the end of the word. Off, the fix stays in the suggestion bar
    /// for a tap while predictive text is on. The letter odds do not depend on it.
    public var autoCorrection: Bool
    /// A double tap on shift locks capitals.
    public var enablesCapsLock: Bool
    /// Curly quotes, and an em dash for two hyphens.
    public var smartPunctuation: Bool
    /// Two spaces after a word type a period and a space.
    public var periodShortcut: Bool
    /// Words in the suggestion bar. Off, the bar shows only an autocorrection and its undo.
    public var predictiveText: Bool

    public init(
        autoCapitalization: Bool = true,
        autoCorrection: Bool = true,
        enablesCapsLock: Bool = true,
        smartPunctuation: Bool = true,
        periodShortcut: Bool = true,
        predictiveText: Bool = true
    ) {
        self.autoCapitalization = autoCapitalization
        self.autoCorrection = autoCorrection
        self.enablesCapsLock = enablesCapsLock
        self.smartPunctuation = smartPunctuation
        self.periodShortcut = periodShortcut
        self.predictiveText = predictiveText
    }
}
