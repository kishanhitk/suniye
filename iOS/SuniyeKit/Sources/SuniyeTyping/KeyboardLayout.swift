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

    /// The characters a long press offers, the key's own character first.
    public static func variants(for key: String) -> [String] {
        let lower = key.lowercased()
        guard let list = variantTable[lower] else { return [] }
        let all = [lower] + list
        return key == lower ? all : all.map { $0.uppercased() }
    }

    private static let variantTable: [String: [String]] = [
        "a": ["\u{00E0}", "\u{00E1}", "\u{00E2}", "\u{00E4}", "\u{00E6}", "\u{00E3}", "\u{00E5}", "\u{0101}"],
        "c": ["\u{00E7}", "\u{0107}", "\u{010D}"],
        "e": ["\u{00E8}", "\u{00E9}", "\u{00EA}", "\u{00EB}", "\u{0113}", "\u{0117}", "\u{0119}"],
        "i": ["\u{00EC}", "\u{012F}", "\u{012B}", "\u{00ED}", "\u{00EF}", "\u{00EE}"],
        "l": ["\u{0142}"],
        "n": ["\u{0144}", "\u{00F1}"],
        "o": ["\u{00F5}", "\u{014D}", "\u{00F8}", "\u{0153}", "\u{00F3}", "\u{00F2}", "\u{00F6}", "\u{00F4}"],
        "s": ["\u{00DF}", "\u{015B}", "\u{0161}"],
        "u": ["\u{016B}", "\u{00FA}", "\u{00F9}", "\u{00FC}", "\u{00FB}"],
        "y": ["\u{00FF}"],
        "z": ["\u{017E}", "\u{017A}", "\u{017C}"],
        "0": ["\u{00B0}"],
        "-": ["\u{2013}", "\u{2014}", "\u{2022}"],
        "/": ["\\"],
        "$": ["\u{20BD}", "\u{00A5}", "\u{20AC}", "\u{00A2}", "\u{00A3}", "\u{20A9}"],
        "&": ["\u{00A7}"],
        "\"": ["\u{201E}", "\u{201C}", "\u{201D}", "\u{00AB}", "\u{00BB}"],
        ".": ["\u{2026}"],
        "?": ["\u{00BF}"],
        "!": ["\u{00A1}"],
        "'": ["`", "\u{2018}", "\u{2019}"],
        "%": ["\u{2030}"],
        "=": ["\u{2260}", "\u{2248}"],
    ]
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
