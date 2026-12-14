/// The English (US) key rows of the iOS keyboard.
public enum KeyboardLayout {
    /// Character keys of a layer, top to bottom. The last row sits between the shift (or "#+=" /
    /// "123") key and delete. With the number row on, the digits sit above every page, and the
    /// numbers page shows the symbols page's first row in place of its own digits.
    public static func rows(for layer: TypingEngine.Layer, currency: CurrencySigns, numberRow: Bool) -> [[String]] {
        let keys = page(for: layer, currency: currency)
        guard numberRow else { return keys }
        let digits = page(for: .numbers, currency: currency)[0]
        let first = layer == .numbers ? page(for: .symbols, currency: currency)[0] : keys[0]
        return [digits, first] + keys.dropFirst()
    }

    /// The digit that a long press on a top-row letter offers: the numbers page's key in the same place.
    public static func topRowDigit(for letter: String) -> String? {
        let letters = page(for: .letters, currency: .unitedStates)[0]
        return letters.firstIndex(of: letter.lowercased()).map { page(for: .numbers, currency: .unitedStates)[0][$0] }
    }

    /// Apple's three rows of character keys for a layer.
    private static func page(for layer: TypingEngine.Layer, currency: CurrencySigns) -> [[String]] {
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
