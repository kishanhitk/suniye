import Foundation

/// A meeting as text, for Copy and for Export as Markdown.
enum MeetingExport {
    /// One line per turn, with its wall-clock time and, when the meeting had
    /// a call track, its speaker.
    static func transcript(record: MeetingRecord, segments: [MeetingSegment]) -> String {
        MeetingTranscript.turns(
            segments,
            timeline: MeetingTimeline(pauses: record.pauses),
            speakerLabels: record.speakerLabels
        )
        .joined(separator: "\n")
    }

    static func markdown(record: MeetingRecord, summary: String?, notes: String, segments: [MeetingSegment]) -> String {
        var parts = ["# \(record.title)"]
        if let summary, !summary.isEmpty {
            parts.append(summary)
        }
        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNotes.isEmpty {
            parts.append("## Notes\n\(trimmedNotes)")
        }
        let transcript = transcript(record: record, segments: segments)
        if !transcript.isEmpty {
            parts.append("## Transcript\n\(transcript)")
        }
        return parts.joined(separator: "\n\n") + "\n"
    }
}
