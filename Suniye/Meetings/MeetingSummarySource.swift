import Foundation

/// Which lines of a summary the model wrote. Every other line is the
/// user's: a line of their notes, or a line that they typed or changed in
/// the summary. It is kept next to `summary.md`, so the Markdown stays as
/// the user sees and copies it.
struct MeetingSummarySource: Codable, Equatable, Sendable {
    /// The lines that the model wrote, as `line(_:)` reads them.
    let written: Set<String>

    /// The lines of `body` that are not lines of the notes.
    init(body: String, noteLines: [String]) {
        let notes = Set(noteLines)
        written = Set(body.components(separatedBy: .newlines).compactMap { Self.line($0) }.filter { !notes.contains($0) })
    }

    /// The model wrote this line, and the user did not change it.
    func isWritten(_ markdownLine: some StringProtocol) -> Bool {
        Self.line(markdownLine).map(written.contains) ?? false
    }

    /// The text of one Markdown line without its list marker; nil for a
    /// heading or an empty line.
    static func line(_ markdown: some StringProtocol) -> String? {
        let text = markdown.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !text.hasPrefix("#") else { return nil }
        for marker in ["- ", "* ", "+ "] where text.hasPrefix(marker) {
            return String(text.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
        }
        let digits = text.prefix { $0.isNumber }
        let rest = text.dropFirst(digits.count)
        if !digits.isEmpty, rest.hasPrefix(". ") || rest.hasPrefix(") ") {
            return String(rest.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        return text
    }
}
