import Foundation
@testable import Suniye

/// The meetings of an Ask your meetings eval, saved as the app saves a
/// finished meeting: the record and its transcript in the store, and the
/// transcript's lines in the index.
enum MeetingEvalLibrary {
    /// A line of an eval transcript.
    struct Line: Decodable {
        let track: MeetingTrack
        let audioStart: Int
        let text: String
    }

    /// A meeting with no line of the call has only your track, as a
    /// recording of a room has. `change` sets the record before the store
    /// saves it.
    static func save(
        title: String,
        startedAt: Date,
        seconds: TimeInterval,
        lines: [Line],
        store: MeetingStore,
        index: MeetingIndex,
        change: (inout MeetingRecord) -> Void = { _ in }
    ) async throws -> MeetingRecord {
        var record = MeetingRecord(
            title: title,
            startedAt: startedAt,
            tracks: lines.contains { $0.track == .them } ? [.you, .them] : [.you],
            status: .done,
            templateID: "general"
        )
        record.endedAt = startedAt.addingTimeInterval(seconds)
        change(&record)
        let segments = lines.map { MeetingSegment(id: UUID(), track: $0.track, audioStart: $0.audioStart, audioEnd: $0.audioStart, text: $0.text) }
        try await store.create(record)
        try await store.replaceSegments(segments, of: record.id)
        await index.replace(record.id, lines: MeetingIndexLine.lines(of: record, segments: segments))
        return record
    }
}
