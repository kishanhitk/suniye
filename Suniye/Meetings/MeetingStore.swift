import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Meetings on disk, one folder per meeting; docs/MEETINGS.md lists the
/// files. Appends and small atomic writes keep a crash from losing more than
/// the segment in flight.
actor MeetingStore {
    /// The lines of a meeting: its transcript, or the draft that Transcribe
    /// Again writes. The draft replaces the transcript only when it is
    /// complete.
    enum SegmentFile: Sendable {
        case transcript
        case draft
    }

    enum StoreError: LocalizedError, Equatable {
        case unknownMeeting(UUID)
        case unreadableTranscript
        /// A track file is gone and another is left: a failed audio delete.
        case partialAudio
        /// The audio files hold `MeetingAudioFormat.maximumSamples`.
        case fullAudio
        case unwritableImage

        var errorDescription: String? {
            switch self {
            case let .unknownMeeting(id):
                return "No meeting \(id.uuidString) on disk."
            case .unreadableTranscript:
                return "Suniye can’t read the transcript."
            case .partialAudio:
                return "Some of this meeting’s audio is missing, so Suniye can’t add to it."
            case .fullAudio:
                return "This meeting’s audio is too long to add to."
            case .unwritableImage:
                return "Suniye can’t save the snapshot."
            }
        }
    }

    /// The audio files of a meeting, ready for a continuation.
    struct ContinuationAudio: Equatable, Sendable {
        /// The audio position of the first sample in the files.
        let audioStart: Int
        /// The audio position where the new recording starts.
        let position: Int
        /// The files keep the earlier audio, and the new audio goes at their
        /// end. False when no file was left: the recording starts new files.
        let appends: Bool
        /// The sample count of each kept file before the start extended it.
        let lengths: [MeetingTrack: Int]
    }

    static let supportDirectory: URL = (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? FileManager.default.temporaryDirectory)
        .appendingPathComponent("Suniye", isDirectory: true)

    /// One folder per app: Stable and Preview run side by side, and each one
    /// recovers the recordings that it finds at launch.
    static func defaultRootDirectory() -> URL {
        supportDirectory.appendingPathComponent(AppIdentity.current.isPreview ? "meetings-preview" : "meetings", isDirectory: true)
    }

    nonisolated let rootDirectory: URL
    /// The ID of each meeting whose record, summary, notes or transcript a
    /// write changed.
    nonisolated let changes: AsyncStream<UUID>
    private let changed: AsyncStream<UUID>.Continuation
    private let fileManager = FileManager.default
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(rootDirectory: URL = MeetingStore.defaultRootDirectory()) {
        self.rootDirectory = rootDirectory
        (changes, changed) = AsyncStream.makeStream(of: UUID.self)
        encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(Self.dateStyle))
        }
        encoder.outputFormatting = [.sortedKeys]
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            try Self.dateStyle.parse(decoder.singleValueContainer().decode(String.self))
        }
    }

    /// Times keep their milliseconds: the recorded time and the pauses count
    /// from `startedAt`.
    private static let dateStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    nonisolated func folder(for id: UUID) -> URL {
        rootDirectory.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
    }

    nonisolated func audioURL(_ track: MeetingTrack, for id: UUID) -> URL {
        folder(for: id).appendingPathComponent("\(track.rawValue).wav")
    }

    func create(_ record: MeetingRecord) throws {
        try fileManager.createDirectory(at: folder(for: record.id), withIntermediateDirectories: true)
        try save(record)
    }

    private func save(_ record: MeetingRecord) throws {
        guard fileManager.fileExists(atPath: folder(for: record.id).path) else {
            throw StoreError.unknownMeeting(record.id)
        }
        try encoder.encode(record).write(to: recordURL(record.id), options: .atomic)
        changed.yield(record.id)
    }

    /// Reads, changes and writes the record in one step, so two writers
    /// cannot lose each other's change.
    @discardableResult
    func update(_ id: UUID, _ change: (inout MeetingRecord) -> Void) throws -> MeetingRecord {
        guard var record = record(id) else {
            throw StoreError.unknownMeeting(id)
        }
        change(&record)
        try save(record)
        return record
    }

    func record(_ id: UUID) -> MeetingRecord? {
        try? savedRecord(id)
    }

    /// Nil when the meeting's folder is not on disk; throws when its record
    /// cannot be read.
    func savedRecord(_ id: UUID) throws -> MeetingRecord? {
        guard fileManager.fileExists(atPath: folder(for: id).path) else { return nil }
        return try decoder.decode(MeetingRecord.self, from: Data(contentsOf: recordURL(id)))
    }

    /// Newest first. A folder with an unreadable record is skipped and logged,
    /// never deleted.
    func loadAll() -> [MeetingRecord] {
        guard let folders = try? fileManager.contentsOfDirectory(
            at: rootDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var records: [MeetingRecord] = []
        for folder in folders {
            guard let id = UUID(uuidString: folder.lastPathComponent) else { continue }
            if let record = record(id) {
                records.append(record)
            } else {
                AppLogger.shared.log(.warning, "meeting store skipped unreadable record folder=\(folder.lastPathComponent)")
            }
        }
        return records.sorted { $0.startedAt > $1.startedAt }
    }

    func appendSegment(_ segment: MeetingSegment, to id: UUID, in file: SegmentFile = .transcript) throws {
        guard fileManager.fileExists(atPath: folder(for: id).path) else {
            throw StoreError.unknownMeeting(id)
        }
        var line = try encoder.encode(segment)
        line.append(0x0A)
        let url = segmentsURL(id, file)
        if !fileManager.fileExists(atPath: url.path) {
            fileManager.createFile(atPath: url.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
        try handle.synchronize()
    }

    /// Replaces every segment, for example after the echo filter ran over the
    /// whole meeting.
    func replaceSegments(_ segments: [MeetingSegment], of id: UUID, in file: SegmentFile = .transcript) throws {
        guard fileManager.fileExists(atPath: folder(for: id).path) else {
            throw StoreError.unknownMeeting(id)
        }
        var data = Data()
        for segment in segments {
            data.append(try encoder.encode(segment))
            data.append(0x0A)
        }
        try data.write(to: segmentsURL(id, file), options: .atomic)
        if file == .transcript {
            changed.yield(id)
        }
    }

    /// The draft becomes the transcript.
    func keepDraft(of id: UUID) throws {
        let draft = segmentsURL(id, .draft)
        let transcript = segmentsURL(id, .transcript)
        if fileManager.fileExists(atPath: transcript.path) {
            _ = try fileManager.replaceItemAt(transcript, withItemAt: draft)
        } else {
            try fileManager.moveItem(at: draft, to: transcript)
        }
        changed.yield(id)
    }

    func deleteDraft(of id: UUID) {
        try? fileManager.removeItem(at: segmentsURL(id, .draft))
    }

    /// In time order; [] when the file does not exist; throws when it cannot
    /// be read.
    func savedSegments(of id: UUID, in file: SegmentFile = .transcript) throws -> [MeetingSegment] {
        guard let segments = readSegments(of: id, in: file) else {
            throw StoreError.unreadableTranscript
        }
        return segments
    }

    /// In time order; [] when the file does not exist, nil when it cannot be
    /// read. A line cut by a crash is skipped.
    func readSegments(of id: UUID, in file: SegmentFile = .transcript) -> [MeetingSegment]? {
        let data: Data
        do {
            data = try Data(contentsOf: segmentsURL(id, file))
        } catch CocoaError.fileReadNoSuchFile {
            return []
        } catch {
            AppLogger.shared.log(.warning, "meeting store could not read segments id=\(id.uuidString) error=\(error.localizedDescription)")
            return nil
        }
        var segments: [MeetingSegment] = []
        var skipped = 0
        for line in data.split(separator: 0x0A) where !line.isEmpty {
            if let segment = try? decoder.decode(MeetingSegment.self, from: Data(line)) {
                segments.append(segment)
            } else {
                skipped += 1
            }
        }
        if skipped > 0 {
            AppLogger.shared.log(.warning, "meeting store skipped unreadable segments id=\(id.uuidString) count=\(skipped)")
        }
        return MeetingTranscript.ordered(segments)
    }

    /// "" when the meeting has no notes; throws when the file cannot be read.
    func savedNotes(of id: UUID) throws -> String {
        do {
            return try String(contentsOf: notesURL(id), encoding: .utf8)
        } catch CocoaError.fileReadNoSuchFile {
            return ""
        }
    }

    func saveNotes(_ text: String, for id: UUID) throws {
        guard fileManager.fileExists(atPath: folder(for: id).path) else {
            throw StoreError.unknownMeeting(id)
        }
        try text.write(to: notesURL(id), atomically: true, encoding: .utf8)
        changed.yield(id)
    }

    /// True when `summary.md` exists, read or not.
    nonisolated func hasSummary(of id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: summaryURL(id).path)
    }

    /// Nil when the meeting has no summary; throws when the file cannot be
    /// read.
    func savedSummary(of id: UUID) throws -> String? {
        do {
            return try String(contentsOf: summaryURL(id), encoding: .utf8)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    func saveSummary(_ text: String, for id: UUID) throws {
        guard fileManager.fileExists(atPath: folder(for: id).path) else {
            throw StoreError.unknownMeeting(id)
        }
        try text.write(to: summaryURL(id), atomically: true, encoding: .utf8)
        changed.yield(id)
    }

    /// The meeting as its page shows it, read in one step; nil for a meeting
    /// that is not on disk, has no summary yet or is in the Trash. Throws
    /// when one of its files cannot be read.
    func copySource(of id: UUID) throws -> MeetingCopySource? {
        guard let record = try savedRecord(id), record.status == .done, record.trashedAt == nil else { return nil }
        guard let summary = try savedSummary(of: id) else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: summaryURL(id).path])
        }
        let notes = try savedNotes(of: id)
        let segments = try savedSegments(of: id)
        return MeetingCopySource(record: record, summary: summary, notes: notes, segments: MeetingTranscript.final(segments, of: record))
    }

    /// Nil for a summary that an older build wrote, until Continue Recording
    /// adds one, or that no model wrote.
    func summarySource(of id: UUID) -> MeetingSummarySource? {
        guard let data = try? Data(contentsOf: summarySourceURL(id)) else { return nil }
        return try? decoder.decode(MeetingSummarySource.self, from: data)
    }

    // MARK: - Snapshots

    nonisolated func snapshotImageURL(_ snapshotID: UUID, of id: UUID) -> URL {
        snapshotsFolder(id).appendingPathComponent("\(snapshotID.uuidString.lowercased()).heic")
    }

    /// None when the record or the snapshots cannot be read.
    func snapshots(of id: UUID) -> [MeetingSnapshot] {
        do {
            return try savedSnapshots(of: id)
        } catch {
            AppLogger.shared.log(.error, "meeting snapshots not read id=\(id.uuidString) error=\(error.localizedDescription)")
            return []
        }
    }

    /// The snapshots of `id` in time order: each one whose image is on disk
    /// and that is not after the call end of the record.
    func savedSnapshots(of id: UUID) throws -> [MeetingSnapshot] {
        guard let record = try savedRecord(id) else { return [] }
        let cut = record.transcriptEnd
        return try snapshotEntries(of: id)
            .filter { snapshot in
                cut.map { snapshot.position <= $0 } ?? true && fileManager.fileExists(atPath: snapshotImageURL(snapshot.id, of: id).path)
            }
            .sorted { ($0.position, $0.id.uuidString) < ($1.position, $1.id.uuidString) }
    }

    /// The image goes first, then its entry; a failed entry write deletes the
    /// image. A meeting folder that is gone is not made again, so a late save
    /// cannot bring back a deleted meeting.
    func saveSnapshot(_ snapshot: MeetingSnapshot, image: CGImage, for id: UUID) throws {
        guard fileManager.fileExists(atPath: folder(for: id).path) else {
            throw StoreError.unknownMeeting(id)
        }
        let folder = snapshotsFolder(id)
        if !fileManager.fileExists(atPath: folder.path) {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        let imageURL = snapshotImageURL(snapshot.id, of: id)
        guard let destination = CGImageDestinationCreateWithURL(imageURL as CFURL, UTType.heic.identifier as CFString, 1, nil) else {
            throw StoreError.unwritableImage
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? fileManager.removeItem(at: imageURL)
            throw StoreError.unwritableImage
        }
        do {
            try encoder.encode(snapshot).write(to: snapshotEntryURL(snapshot.id, of: id), options: .atomic)
        } catch {
            try? fileManager.removeItem(at: imageURL)
            throw error
        }
    }

    func deleteSnapshot(_ snapshotID: UUID, of id: UUID) throws {
        try removeIfPresent(snapshotImageURL(snapshotID, of: id))
        try removeIfPresent(snapshotEntryURL(snapshotID, of: id))
    }

    func deleteSnapshots(of id: UUID) throws {
        try removeIfPresent(snapshotsFolder(id))
    }

    /// Deletes the snapshots taken after the audio position `end`.
    func deleteSnapshots(of id: UUID, after end: Int) throws {
        for snapshot in try snapshotEntries(of: id) where snapshot.position > end {
            try deleteSnapshot(snapshot.id, of: id)
        }
    }

    /// Every entry, with or without its image. A missing folder has none. A
    /// folder or file that cannot be read throws; an entry that does not
    /// decode is left out.
    private func snapshotEntries(of id: UUID) throws -> [MeetingSnapshot] {
        let urls: [URL]
        do {
            urls = try fileManager.contentsOfDirectory(at: snapshotsFolder(id), includingPropertiesForKeys: nil)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
        return try urls.filter { $0.pathExtension == "json" }.compactMap { url in
            let data = try Data(contentsOf: url)
            do {
                return try decoder.decode(MeetingSnapshot.self, from: data)
            } catch {
                AppLogger.shared.log(.error, "meeting snapshot not read id=\(id.uuidString) file=\(url.lastPathComponent) error=\(error.localizedDescription)")
                return nil
            }
        }
    }

    private func removeIfPresent(_ url: URL) throws {
        do {
            try fileManager.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {}
    }

    func saveSummarySource(_ source: MeetingSummarySource, for id: UUID) throws {
        guard fileManager.fileExists(atPath: folder(for: id).path) else {
            throw StoreError.unknownMeeting(id)
        }
        try encoder.encode(source).write(to: summarySourceURL(id), options: .atomic)
    }

    /// The last answer of the meeting; nil when it has none.
    func answer(of id: UUID) -> MeetingSavedAnswer? {
        guard let data = try? Data(contentsOf: answerURL(id)) else { return nil }
        return try? decoder.decode(MeetingSavedAnswer.self, from: data)
    }

    func saveAnswer(_ answer: MeetingSavedAnswer, for id: UUID) throws {
        guard fileManager.fileExists(atPath: folder(for: id).path) else {
            throw StoreError.unknownMeeting(id)
        }
        try encoder.encode(answer).write(to: answerURL(id), options: .atomic)
    }

    func deleteAnswer(of id: UUID) throws {
        do {
            try fileManager.removeItem(at: answerURL(id))
        } catch CocoaError.fileNoSuchFile {}
    }

    /// The action items of the meeting that have a reminder.
    func reminderLinks(of id: UUID) throws -> [MeetingReminderLink] {
        do {
            return try decoder.decode([MeetingReminderLink].self, from: Data(contentsOf: remindersURL(id)))
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    func saveReminderLinks(_ links: [MeetingReminderLink], for id: UUID) throws {
        guard fileManager.fileExists(atPath: folder(for: id).path) else {
            throw StoreError.unknownMeeting(id)
        }
        guard !links.isEmpty else {
            do {
                try fileManager.removeItem(at: remindersURL(id))
            } catch CocoaError.fileNoSuchFile {}
            return
        }
        try encoder.encode(links).write(to: remindersURL(id), options: .atomic)
    }

    func diskUsage() -> Int64 {
        guard let files = fileManager.enumerator(at: rootDirectory, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in files {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }

    /// The tracks whose audio file is still on disk.
    nonisolated func audioTracks(of id: UUID) -> [MeetingTrack] {
        MeetingTrack.allCases.filter { FileManager.default.fileExists(atPath: audioURL($0, for: id).path) }
    }

    /// True when no audio of the meeting is left.
    @discardableResult
    func deleteAudio(of id: UUID) -> Bool {
        for track in audioTracks(of: id) {
            do {
                try fileManager.removeItem(at: audioURL(track, for: id))
            } catch {
                AppLogger.shared.log(.error, "meeting audio not deleted id=\(id.uuidString) track=\(track.rawValue) error=\(error.localizedDescription)")
            }
        }
        return audioTracks(of: id).isEmpty
    }

    /// The snapshots go first, then the draft: while the draft is left, the
    /// transcript stays, so no meeting counts as deleted with lines of it
    /// still on disk. True when no snapshot and neither file is left.
    func deleteTranscript(of id: UUID) -> Bool {
        do {
            try deleteSnapshots(of: id)
        } catch {
            AppLogger.shared.log(.error, "meeting snapshots not deleted id=\(id.uuidString) error=\(error.localizedDescription)")
            return false
        }
        for file in [SegmentFile.draft, .transcript] {
            do {
                try fileManager.removeItem(at: segmentsURL(id, file))
            } catch CocoaError.fileNoSuchFile {
            } catch {
                AppLogger.shared.log(.error, "meeting transcript not deleted id=\(id.uuidString) error=\(error.localizedDescription)")
                return false
            }
        }
        return true
    }

    /// Cuts every track after the audio position `end`, so no audio after it
    /// stays on disk.
    func cutAudio(of id: UUID, afterSample end: Int) {
        let audioStart = record(id)?.audioStart ?? 0
        for track in audioTracks(of: id) {
            do {
                try cut(audioURL(track, for: id), toSamples: end - audioStart)
            } catch {
                AppLogger.shared.log(.error, "meeting audio not cut id=\(id.uuidString) track=\(track.rawValue) error=\(error.localizedDescription)")
            }
        }
    }

    /// Readies the audio files of `id` for a recording that continues it
    /// after the audio position `end`. With `transcriptEnd`, the snapshots and
    /// the kept files are cut there first: a failed or interrupted cut can
    /// leave talk or screens from after the call. Every kept file is then made as long as the longest,
    /// so all tracks start the new audio at the same position. On a failure
    /// the files go back to their lengths after that cut.
    func prepareContinuation(of id: UUID, tracks: [MeetingTrack], after end: Int) throws -> ContinuationAudio {
        guard let record = record(id) else { throw StoreError.unknownMeeting(id) }
        if let callEnd = record.transcriptEnd {
            try deleteSnapshots(of: id, after: callEnd)
        }
        let kept = audioTracks(of: id)
        guard !kept.isEmpty else {
            return ContinuationAudio(audioStart: end, position: end, appends: false, lengths: [:])
        }
        guard Set(tracks).isSubset(of: kept) else { throw StoreError.partialAudio }
        if let callEnd = record.transcriptEnd {
            for track in kept {
                try cut(audioURL(track, for: id), toSamples: callEnd - record.audioStart)
            }
        }
        var lengths: [MeetingTrack: Int] = [:]
        for track in kept {
            lengths[track] = try MeetingAudioFileReader.sampleCount(at: audioURL(track, for: id))
        }
        let position = max(end, record.audioStart + (lengths.values.max() ?? 0))
        guard position - record.audioStart < MeetingAudioFormat.maximumSamples else { throw StoreError.fullAudio }
        do {
            for track in kept {
                try MeetingAudioFileWriter.extend(at: audioURL(track, for: id), toSamples: position - record.audioStart)
            }
        } catch {
            restoreAudio(of: id, to: lengths)
            throw error
        }
        return ContinuationAudio(audioStart: record.audioStart, position: position, appends: true, lengths: lengths)
    }

    /// Undoes `prepareContinuation` and the audio of a recording that did not
    /// start: each kept file goes back to its length in `lengths`, and a file
    /// that the start made goes. A failure leaves only silence after every
    /// line, so it is logged.
    func restoreAudio(of id: UUID, to lengths: [MeetingTrack: Int]) {
        for track in audioTracks(of: id) {
            let url = audioURL(track, for: id)
            do {
                if let length = lengths[track] {
                    try cut(url, toSamples: length)
                } else {
                    try fileManager.removeItem(at: url)
                }
            } catch {
                AppLogger.shared.log(.error, "meeting audio not restored id=\(id.uuidString) track=\(track.rawValue) error=\(error.localizedDescription)")
            }
        }
    }

    /// A cut whose header write fails leaves a header that counts more than
    /// the file holds, so the header is written again from the file length.
    private func cut(_ url: URL, toSamples count: Int) throws {
        do {
            try MeetingAudioFileWriter.truncate(at: url, toSamples: max(0, count))
        } catch {
            try? MeetingAudioFileWriter.repairHeader(at: url)
            throw error
        }
    }

    /// The meetings of `ids` that have an audio file on disk.
    func meetingsWithAudio(_ ids: [UUID]) -> Set<UUID> {
        Set(ids.filter { !audioTracks(of: $0).isEmpty })
    }

    /// The recording of `id` goes. With `plan`, the planned record that the
    /// recording took comes back, with its notes and the other files of the
    /// folder; without, the whole meeting goes. Every file is tried, and the
    /// first failure is thrown.
    func discardRecording(_ id: UUID, restoring plan: MeetingRecord?) throws {
        guard let plan else { return try delete(id) }
        var failure: Error?
        do {
            try save(plan)
        } catch {
            failure = error
        }
        let files = MeetingTrack.allCases.map { audioURL($0, for: id) }
            + [segmentsURL(id, .transcript), segmentsURL(id, .draft), summaryURL(id), summarySourceURL(id), answerURL(id), snapshotsFolder(id)]
        for url in files where fileManager.fileExists(atPath: url.path) {
            do {
                try fileManager.removeItem(at: url)
            } catch {
                failure = failure ?? error
            }
        }
        if let failure {
            throw failure
        }
    }

    func delete(_ id: UUID) throws {
        let url = folder(for: id)
        guard fileManager.fileExists(atPath: url.path) else { return }
        try fileManager.removeItem(at: url)
    }

    /// Deletes the meeting only while its record is in the Trash since
    /// `trashedAt`; false when it is not, also after a Restore, and when the
    /// record is gone. Throws when the record cannot be read. The time on
    /// disk can be up to 1 ms earlier than the time in memory: the file
    /// keeps milliseconds, and a parsed time can be a little less.
    func deleteFromTrash(_ id: UUID, trashedAt: Date) throws -> Bool {
        let data: Data
        do {
            data = try Data(contentsOf: recordURL(id))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return false
        }
        guard let saved = try decoder.decode(MeetingRecord.self, from: data).trashedAt,
              abs(saved.timeIntervalSince(trashedAt)) < 0.01 else { return false }
        try delete(id)
        return true
    }

    /// Repairs the audio headers of every meeting that a quit or crash left
    /// mid-session, and returns them. A meeting that was recording or paused
    /// moves to `.notTranscribed`; one that was finishing moves to
    /// `.interrupted`. Both wait for Finish Transcript. A draft that a quit
    /// or a crash cut short goes, and the transcript stays.
    func recoverInterruptedMeetings() -> [MeetingRecord] {
        var recovered: [MeetingRecord] = []
        for var record in loadAll() {
            deleteDraft(of: record.id)
            guard record.status.needsRecovery else { continue }
            var audioSamples = record.recordingStart
            for track in MeetingTrack.allCases where fileManager.fileExists(atPath: audioURL(track, for: record.id).path) {
                do {
                    try MeetingAudioFileWriter.repairHeader(at: audioURL(track, for: record.id))
                    audioSamples = max(audioSamples, try record.audioStart + MeetingAudioFileReader.sampleCount(at: audioURL(track, for: record.id)))
                } catch {
                    AppLogger.shared.log(.warning, "meeting recovery could not repair audio id=\(record.id.uuidString) track=\(track.rawValue) error=\(error.localizedDescription)")
                }
            }
            cutTornSegment(of: record.id)
            record.status = record.status == .finishing ? .interrupted : .notTranscribed
            // A pause that never ended has no audio after it, so it moves no
            // audio position and only blurs the meeting length.
            if let lastPause = record.pauses.last, lastPause.end == nil {
                record.pauses.removeLast()
            }
            if record.endedAt == nil {
                record.switchMicrophoneSilence(to: nil, at: audioSamples)
                let audioSeconds = Double(audioSamples) / Double(MeetingAudioFormat.sampleRate)
                let wallSeconds = MeetingTimeline(pauses: record.pauses).wallSeconds(forAudioSeconds: audioSeconds)
                record.endedAt = record.startedAt.addingTimeInterval(wallSeconds)
            }
            do {
                try save(record)
                recovered.append(record)
            } catch {
                AppLogger.shared.log(.error, "meeting recovery could not save id=\(record.id.uuidString) error=\(error.localizedDescription)")
            }
        }
        return recovered
    }

    /// A crash during a write can leave a line with no end. A line appended
    /// after it would join it and be lost on read, so the torn part goes.
    private func cutTornSegment(of id: UUID) {
        let url = segmentsURL(id, .transcript)
        guard let data = fileManager.contents(atPath: url.path), let last = data.last, last != 0x0A else { return }
        let keep = (data.lastIndex(of: 0x0A).map { $0 + 1 }) ?? 0
        do {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.truncate(atOffset: UInt64(keep))
        } catch {
            AppLogger.shared.log(.warning, "meeting recovery could not cut a torn segment id=\(id.uuidString) error=\(error.localizedDescription)")
        }
    }

    private func recordURL(_ id: UUID) -> URL {
        folder(for: id).appendingPathComponent("meeting.json")
    }

    private func segmentsURL(_ id: UUID, _ file: SegmentFile) -> URL {
        switch file {
        case .transcript:
            return folder(for: id).appendingPathComponent("segments.jsonl")
        case .draft:
            return folder(for: id).appendingPathComponent("segments-draft.jsonl")
        }
    }

    private func notesURL(_ id: UUID) -> URL {
        folder(for: id).appendingPathComponent("notes.txt")
    }

    private nonisolated func summaryURL(_ id: UUID) -> URL {
        folder(for: id).appendingPathComponent("summary.md")
    }

    private func summarySourceURL(_ id: UUID) -> URL {
        folder(for: id).appendingPathComponent("summary-source.json")
    }

    private nonisolated func snapshotsFolder(_ id: UUID) -> URL {
        folder(for: id).appendingPathComponent("snapshots", isDirectory: true)
    }

    private func snapshotEntryURL(_ snapshotID: UUID, of id: UUID) -> URL {
        snapshotsFolder(id).appendingPathComponent("\(snapshotID.uuidString.lowercased()).json")
    }

    private func answerURL(_ id: UUID) -> URL {
        folder(for: id).appendingPathComponent("answer.json")
    }

    private func remindersURL(_ id: UUID) -> URL {
        folder(for: id).appendingPathComponent("reminders.json")
    }
}
