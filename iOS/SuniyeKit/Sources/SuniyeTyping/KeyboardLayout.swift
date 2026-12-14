/// The English (US) key rows of the iOS keyboard.
public enum KeyboardLayout {
    /// Character keys of a layer, top to bottom. The third row sits between
    /// the shift (or "#+=" / "123") key and delete.
    public static func rows(for layer: TypingEngine.Layer, currency: CurrencySigns) -> [[String]] {
        switch layer {
        case .letters:
            [Array("qwertyuiop").map(String.init), Array("asdfghjkl").map(String.init), Array("zxcvbnm").map(String.init)]
        case .numbers:
            [Array("1234567890").map(String.init), ["-", "/", ":", ";", "(", ")", currency.main, "&", "@", "\""], [".", ",", "?", "!", "'"]]
        case .symbols:
            [["[", "]", "{", "}", "#", "%", "^", "*", "+", "="], ["_", "\\", "|", "~", "<", ">"] + currency.others + ["\u{2022}"], [".", ",", "?", "!", "'"]]
        }
    }
}

/// The currency keys of Apple's English keyboard, which depend on the region.
public struct CurrencySigns: Equatable, Sendable {
    /// The numbers page's sign.
    public let main: String
    /// The symbols page's three signs, in order.
    public let others: [String]

    public init(main: String, others: [String]) {
        self.main = main
        self.others = others
    }

    public static let unitedStates = CurrencySigns(main: "$", others: ["\u{20AC}", "\u{00A3}", "\u{00A5}"])
}
