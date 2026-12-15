/// The text field the keyboard types into.
@MainActor
public protocol TextTarget: AnyObject {
    /// Text before the cursor. A host app can give only the end of it.
    var textBeforeCursor: String { get }
    var textAfterCursor: String { get }
    var hasSelection: Bool { get }
    func insert(_ text: String)
    /// Deletes the selection, or one character before the cursor.
    func deleteBackward()
    func moveCursor(by characters: Int)
}

/// What the host app asks of the keyboard for the current field.
public struct FieldTraits: Equatable, Sendable {
    public enum Capitalization: Sendable {
        case none, words, sentences, allCharacters
    }

    public enum Kind: Sendable {
        /// `number` opens the keys on the numbers page. The pads are Apple's three-column number pad.
        case text, url, email, number, numberPad, decimalPad
    }

    public enum ReturnKey: Sendable {
        case `default`, go, join, next, route, search, send, done, emergencyCall, `continue`
    }

    public var capitalization: Capitalization
    public var autocorrects: Bool
    /// The suggestion bar shows words.
    public var suggests: Bool
    public var smartQuotes: Bool
    public var smartDashes: Bool
    public var kind: Kind
    public var returnKey: ReturnKey
    /// The return key is off while the field is empty.
    public var returnNeedsText: Bool
    /// The field takes a password, a one-time code or a card number.
    public var takesSecrets: Bool

    public init(
        capitalization: Capitalization = .sentences,
        autocorrects: Bool = true,
        suggests: Bool = true,
        smartQuotes: Bool = true,
        smartDashes: Bool = true,
        kind: Kind = .text,
        returnKey: ReturnKey = .default,
        returnNeedsText: Bool = false,
        takesSecrets: Bool = false
    ) {
        self.capitalization = capitalization
        self.autocorrects = autocorrects
        self.suggests = suggests
        self.smartQuotes = smartQuotes
        self.smartDashes = smartDashes
        self.kind = kind
        self.returnKey = returnKey
        self.returnNeedsText = returnNeedsText
        self.takesSecrets = takesSecrets
    }
}
