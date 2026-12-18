import CryptoKit
import Foundation

/// Which lines of a summary the model wrote. Every other line is the
/// user's: a line of their notes, or a line that they typed or changed in
/// the summary. It is kept next to `summary.md`, so the Markdown stays as
/// the user sees and copies it.
struct MeetingSummarySource: Codable, Equatable, Sendable {
    /// The lines that the model wrote, as `line(_:)` reads them.
    private(set) var written: Set<String>
    /// Digests of the notes and of the transcript that the summary is up to
    /// date with.
    private var notesDigest: String
    private var transcriptDigest: String

    /// The lines of `body` that are not lines of the notes. `transcript` is
    /// the transcript as the page shows it.
    init(body: String, input: MeetingSummaryInput, transcript: [MeetingSegment]) {
        written = Self.written(body, noteLines: input.noteLines)
        notesDigest = MeetingTextDigest.text(input.notes)
        transcriptDigest = MeetingTextDigest.transcript(transcript)
    }

    /// What changed after the summary: `notes` is the Markdown of the notes.
    func changes(notes: String, transcript: [MeetingSegment]) -> MeetingSummaryChanges {
        var changes: MeetingSummaryChanges = []
        if MeetingTextDigest.notes(notes) != notesDigest {
            changes.insert(.notes)
        }
        if MeetingTextDigest.transcript(transcript) != transcriptDigest {
            changes.insert(.transcript)
        }
        return changes
    }

    /// The source of a new body that replaces the summary: the lines of
    /// `body` that are not `noteLines`, with the digests of this source, so
    /// a change that the old summary showed stays.
    func replacingBody(_ body: String, noteLines: [String]) -> MeetingSummarySource {
        var source = self
        source.written = Self.written(body, noteLines: noteLines)
        return source
    }

    private static func written(_ body: String, noteLines: [String]) -> Set<String> {
        let noteLines = Set(noteLines)
        return Set(body.components(separatedBy: .newlines).compactMap { line($0) }.filter { !noteLines.contains($0) })
    }

    /// The same lines, up to date with these notes and this transcript.
    func acknowledging(notes: String, transcript: [MeetingSegment]) -> MeetingSummarySource {
        var source = self
        source.notesDigest = MeetingTextDigest.notes(notes)
        source.transcriptDigest = MeetingTextDigest.transcript(transcript)
        return source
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

/// SHA-256 digests that tell whether a text changed after a model read it.
/// A transcript is its tracks and texts only, so a new transcript with new
/// segment IDs and the same lines has the same digest.
enum MeetingTextDigest {
    static func text(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// `markdown`: the notes as the editor holds them.
    static func notes(_ markdown: String) -> String {
        text(MeetingSummaryInput.plainNotes(markdown))
    }

    static func transcript(_ segments: [MeetingSegment]) -> String {
        text(segments.map { "\($0.track.rawValue)\t\($0.text)" }.joined(separator: "\n"))
    }
}

/// The texts that changed after a summary was written.
struct MeetingSummaryChanges: OptionSet, Sendable {
    let rawValue: Int

    static let notes = MeetingSummaryChanges(rawValue: 1 << 0)
    static let transcript = MeetingSummaryChanges(rawValue: 1 << 1)

    var message: String? {
        switch self {
        case [.notes, .transcript]: "Your notes and the transcript changed after this summary."
        case .notes: "Your notes changed after this summary."
        case .transcript: "The transcript changed after this summary."
        default: nil
        }
    }

    var answerMessage: String? {
        switch self {
        case [.notes, .transcript]: "Your notes and the transcript changed after this answer."
        case .notes: "Your notes changed after this answer."
        case .transcript: "The transcript changed after this answer."
        default: nil
        }
    }
}
