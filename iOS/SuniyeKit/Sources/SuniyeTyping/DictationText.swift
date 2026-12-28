/// How dictated text goes in beside the text that is already in the field.
public enum DictationText {
    /// The transcript, with a space in front when it would touch the word before the cursor.
    public static func insertion(_ transcript: String, after before: String) -> String {
        guard let last = before.last, !last.isWhitespace, !opening.contains(last) else { return transcript }
        return " " + transcript
    }

    /// Undo takes the text out only while the text before the cursor still ends with it. A host
    /// app can give only the end of the text before the cursor; then that end must be the end of
    /// the insertion.
    public static func canRemove(_ inserted: String, before: String) -> Bool {
        guard !inserted.isEmpty, !before.isEmpty else { return false }
        return before.count >= inserted.count ? before.hasSuffix(inserted) : inserted.hasSuffix(before)
    }

    private static let opening: Set<Character> = ["(", "[", "{", "\u{201C}", "\u{2018}"]
}
