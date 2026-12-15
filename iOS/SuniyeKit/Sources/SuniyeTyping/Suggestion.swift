/// One cell of the suggestion bar.
public struct Suggestion: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// The word as typed, shown in quotes. A tap keeps it.
        case literal
        /// Replaces the word being typed.
        case word
        /// Puts back what the user typed before an autocorrection.
        case revert
    }

    public let kind: Kind
    public let text: String
    /// The space key applies this suggestion.
    public let isDefault: Bool
    /// A hold on the cell offers to remove the word from the suggestions.
    public let canRemove: Bool

    public init(kind: Kind, text: String, isDefault: Bool = false, canRemove: Bool = false) {
        self.kind = kind
        self.text = text
        self.isDefault = isDefault
        self.canRemove = canRemove
    }

    public var label: String {
        kind == .word ? text : "\u{201C}\(text)\u{201D}"
    }
}
