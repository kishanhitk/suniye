import CryptoKit
import Foundation

/// Which lines of a summary the model wrote. Every other line is the
/// user's: a line of their notes, or a line that they typed or changed in
/// the summary. It is kept next to `summary.md`, so the Markdown stays as
/// the user sees and copies it.
struct MeetingSummarySource: Codable, Equatable, Sendable {
    /// The lines that the model wrote, as `line(_:)` reads them.
    let written: Set<String>
    /// Digests of the notes and of the transcript that the summary is up to
    /// date with.
    private var notesDigest: String
    private var transcriptDigest: String

    /// The lines of `body` that are not lines of the notes. `transcript` is
    /// the transcript as the page shows it.
    init(body: String, input: MeetingSummaryInput, transcript: [MeetingSegment]) {
        let noteLines = Set(input.noteLines)
        written = Set(body.components(separatedBy: .newlines).compactMap { Self.line($0) }.filter { !noteLines.contains($0) })
        notesDigest = MeetingTextDigest.text(input.notes)
        transcriptDigest = MeetingTextDigest.transcript(transcript)
    }

    /// For a summary from before sources were stored: no line counts as
    /// written by the model, and the summary is up to date with `notes`, the
    /// Markdown of the notes, and `transcript`.
    init(unknownLinesUpToDateWith notes: String, transcript: [MeetingSegment]) {
        written = []
        notesDigest = MeetingTextDigest.notes(notes)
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

    /// The text of one Markdown line without its list marker and task
    /// marker, so a check leaves a line as the model wrote it; nil for a
    /// heading or an empty line.
    static func line(_ markdown: some StringProtocol) -> String? {
        let text = markdown.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !text.hasPrefix("#") else { return nil }
        return MeetingActionItems.itemText(text) ?? text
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

    /// A line without a speaker reads as before speakers were stored, so
    /// recorded meetings keep their digests.
    static func transcript(_ segments: [MeetingSegment]) -> String {
        text(segments.map { "\($0.track.rawValue)\t\($0.speaker.map { "\($0)\t" } ?? "")\($0.text)" }.joined(separator: "\n"))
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
