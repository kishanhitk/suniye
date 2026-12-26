/// The characters a key offers on a long press, as Apple's keyboard files list them.
public struct AccentList: Equatable, Sendable {
    /// The character over the key first (the key's own, or a top-row digit), then the others in Apple's order.
    public let characters: [String]
    /// The others go to the left of the key when they fit there.
    public let opensLeft: Bool

    /// `strings` is a file entry's characters separated by spaces, and `direction` its side.
    public init(key: String, strings: String, direction: String) {
        let others = strings.split(separator: " ").map(String.init).filter { $0 != key }
        characters = [key] + others
        opensLeft = direction.hasSuffix("left")
    }

    /// A top-row key's list: its digit over the key, then `list`, or only the key when it has no list.
    public init(digit: String, key: String, list: AccentList?) {
        characters = [digit] + (list?.characters ?? [key])
        opensLeft = list?.opensLeft ?? false
    }

    /// iOS 26.4's US English lists: Apple's English and US keyboard files, and UIKit's file for
    /// the symbol keys. Used when the keyboard cannot read the files.
    public static let unitedStates: [String: AccentList] = {
        let entries: [String: (String, String)] = [
            "a": ("a à á â ä ǎ æ ã å ā ă ą", "right"),
            "A": ("A À Á Â Ä Ǎ Æ Ã Å Ā Ă Ą", "right"),
            "c": ("c ç ć č ċ", "right"),
            "C": ("C Ç Ć Č Ċ", "right"),
            "d": ("d ď ð", "right"),
            "D": ("D Ď Ð", "right"),
            "e": ("e è é ê ë ě ẽ ē ė ę", "right"),
            "E": ("E È É Ê Ë Ě Ẽ Ē Ė Ę", "right"),
            "g": ("g ğ ġ", "right"),
            "G": ("G Ğ Ġ", "right"),
            "h": ("h ħ", "right"),
            "H": ("H Ħ", "right"),
            "i": ("i ì í î ï ǐ ĩ ī ı į", "left"),
            "I": ("I Ì Í Î Ï Ǐ Ĩ Ī İ Į", "left"),
            "k": ("k ķ", "left"),
            "K": ("K Ķ", "left"),
            "l": ("l ł ļ ľ", "left"),
            "L": ("L Ł Ļ Ľ", "left"),
            "n": ("n ñ ń ņ ň", "left"),
            "N": ("N Ñ Ń Ņ Ň", "left"),
            "o": ("o ò ó ô ö ǒ œ ø õ ō ő", "left"),
            "O": ("O Ò Ó Ô Ö Ǒ Œ Ø Õ Ō Ő", "left"),
            "r": ("r ř", "right"),
            "R": ("R Ř", "right"),
            "s": ("s ß ş ș ś š", "right"),
            "S": ("S ẞ Ś Š Ş Ș", "right"),
            "t": ("t ț ť þ", "right"),
            "T": ("T Ț Ť Þ", "right"),
            "u": ("u ù ú û ü ǔ ũ ū ű ů ų", "left"),
            "U": ("U Ù Ú Û Ü Ǔ Ũ Ū Ű Ů Ų", "left"),
            "w": ("w ŵ", "right"),
            "W": ("W Ŵ", "right"),
            "y": ("y ý ŷ ÿ", "left"),
            "Y": ("Y Ý Ŷ Ÿ", "left"),
            "z": ("z ź ž ż", "right"),
            "Z": ("Z Ź Ž Ż", "right"),
            "!": ("¡ !", "right"),
            "\"": ("” “ „ » « \"", "strictly-left"),
            "%": ("‰ %", "right"),
            "&": ("§ &", "right"),
            "'": ("’ ‘ ` '", "left"),
            "-": ("– — • -", "right"),
            ".": ("… .", "right"),
            "/": ("\\ /", "right"),
            "0": ("° 0", "left"),
            "?": ("¿ ?", "right"),
            "$": ("$ ¢", "right"),
        ]
        return entries.reduce(into: [:]) { lists, entry in
            lists[entry.key] = AccentList(key: entry.key, strings: entry.value.0, direction: entry.value.1)
        }
    }()
}
