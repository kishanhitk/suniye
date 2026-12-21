import Foundation
import Observation

/// A summarized meeting as its page shows it: what its Markdown copy holds.
struct MeetingCopySource: Sendable {
    let record: MeetingRecord
    let summary: String
    let notes: String
    /// The final transcript: no echo lines, nothing past the end of the call.
    let segments: [MeetingSegment]
}

/// The Markdown file of a meeting in the folder that the user chose. The
/// line after the first `---` is `suniye: <meeting ID>`: only a file with
/// that line belongs to the meeting, and Suniye writes over or deletes no
/// other file.
enum MeetingMarkdownCopy {
    /// The base name fits in 255 bytes with " 999" and ".md" after it.
    static let maxBaseBytes = 200
    /// The owner line is in the first bytes, however long the title is.
    static let headBytes = 256
    private static let replacedCharacters = Set("#|^:[]\\/?*\"<>")

    /// "2026-12-17 1-1 with Priya": the start day and the title, without the
    /// characters that file names, Obsidian links or other apps refuse.
    static func baseName(of record: MeetingRecord, timeZone: TimeZone) -> String {
        var title = String(record.title.map { replacedCharacters.contains($0) || $0.unicodeScalars.contains { $0.properties.generalCategory == .control } ? "-" : $0 })
        if title.hasPrefix(".") {
            title = "-" + title.dropFirst()
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        var base = ""
        for character in "\(formatter.string(from: record.startedAt)) \(title)" {
            guard base.utf8.count + String(character).utf8.count <= maxBaseBytes else { break }
            base.append(character)
        }
        return base
    }

    /// The base name, then " 2", " 3" and so on for `number` above 1.
    static func fileName(base: String, number: Int) -> String {
        number == 1 ? "\(base).md" : "\(base) \(number).md"
    }

    /// 1 for the base name, N for "base N" with N of 2 or more, nil for
    /// another name; case is ignored, as APFS ignores it.
    static func number(of fileName: String, base: String) -> Int? {
        guard fileName.lowercased().hasSuffix(".md") else { return nil }
        let stem = String(fileName.dropLast(3))
        if stem.compare(base, options: .caseInsensitive) == .orderedSame {
            return 1
        }
        guard let space = stem.lastIndex(of: " "),
              String(stem[..<space]).compare(base, options: .caseInsensitive) == .orderedSame else { return nil }
        let digits = stem[stem.index(after: space)...]
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(digits), number >= 2 else { return nil }
        return number
    }

    static func text(_ source: MeetingCopySource, timeZone: TimeZone) -> String {
        let record = source.record
        let date = ISO8601DateFormatter()
        date.timeZone = timeZone
        var lines = [
            "---",
            "suniye: \(record.id.uuidString)",
            "title: \(quoted(record.title))",
            "date: \(date.string(from: record.startedAt))",
        ]
        if let duration = record.meetingLength {
            lines.append("duration: \(MeetingDurationText.minutes(duration))")
        }
        let attendees = record.event?.attendees.filter { !$0.isMe }.map(\.name) ?? []
        if !attendees.isEmpty {
            lines.append("attendees: [\(attendees.map(quoted).joined(separator: ", "))]")
        }
        lines.append("---")
        let body = MeetingExport.markdown(record: record, summary: source.summary, notes: source.notes, segments: source.segments)
        return lines.joined(separator: "\n") + "\n\n" + body
    }

    /// The meeting that a file with these first bytes belongs to.
    static func owner(ofHead head: Data) -> UUID? {
        let lines = head.split(separator: 0x0A, maxSplits: 2, omittingEmptySubsequences: false)
        guard lines.count >= 3,
              let first = String(data: Data(lines[0]), encoding: .utf8), trimmingReturn(first) == "---",
              let second = String(data: Data(lines[1]), encoding: .utf8) else { return nil }
        let line = trimmingReturn(second)
        guard line.hasPrefix("suniye: ") else { return nil }
        return UUID(uuidString: String(line.dropFirst("suniye: ".count)))
    }

    /// A YAML double-quoted string: JSON's escapes are YAML's.
    private static func quoted(_ text: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard let data = try? encoder.encode(text), let quoted = String(data: data, encoding: .utf8) else { return "\"\"" }
        return quoted
    }

    private static func trimmingReturn(_ line: String) -> String {
        line.hasSuffix("\r") ? String(line.dropLast()) : line
    }
}

/// The folder is missing, or macOS refused access to it.
struct MeetingMarkdownCopyFolderError: Error {
    let cause: Error
}

/// The file work of the Markdown copies, off the main actor.
actor MeetingMarkdownCopyFiles {
    enum Outcome: Sendable {
        case written
        case same
        /// The meeting has no copy now: no summary yet, in the Trash, or gone.
        case notSaved
        case deleted
    }

    private struct Entry {
        let url: URL
        let owner: UUID?
    }

    private let store: MeetingStore
    private let fileManager = FileManager()
    /// The owner of each Markdown file at its last change: a full save reads
    /// the head of each file of the folder once, not once per meeting.
    private var owners: [URL: (version: FileVersion, owner: UUID?)] = [:]

    private struct FileVersion: Equatable {
        let modified: Date
        let size: Int
    }

    init(store: MeetingStore) {
        self.store = store
    }

    /// Writes the meeting's file, unless it already has this text, then
    /// deletes the meeting's other files: the copy of an older title.
    func save(_ id: UUID, in folder: URL) async throws -> Outcome {
        guard let source = try await store.copySource(of: id) else { return .notSaved }
        let text = Data(MeetingMarkdownCopy.text(source, timeZone: .current).utf8)
        let base = MeetingMarkdownCopy.baseName(of: source.record, timeZone: .current)
        let entries = try entriesOf(folder)
        let own = entries.filter { $0.owner == id }
        let kept = own
            .compactMap { entry in MeetingMarkdownCopy.number(of: entry.url.lastPathComponent, base: base).map { (entry.url, $0) } }
            .min { $0.1 < $1.1 }?.0
        let target: URL
        let outcome: Outcome
        if let kept, let current = try folderStep({ try contents(of: kept) }),
           MeetingMarkdownCopy.owner(ofHead: current.prefix(MeetingMarkdownCopy.headBytes)) == id {
            target = kept
            if current == text {
                outcome = .same
            } else {
                try folderStep { try text.write(to: kept, options: .atomic) }
                outcome = .written
            }
        } else {
            target = try create(text, base: base, in: folder, taken: entries.map(\.url.lastPathComponent))
            outcome = .written
        }
        try deleteFiles(of: id, in: own.filter { $0.url != target })
        return outcome
    }

    /// Deletes every file of the folder that belongs to the meeting.
    func delete(_ id: UUID, in folder: URL) throws -> Outcome {
        let entries = try entriesOf(folder)
        try deleteFiles(of: id, in: entries.filter { $0.owner == id })
        return .deleted
    }

    /// The first free name of the base name, " 2", " 3" and so on. A file
    /// that appears at the name meanwhile is not written over.
    private func create(_ text: Data, base: String, in folder: URL, taken: [String]) throws -> URL {
        var number = 1
        while true {
            let name = MeetingMarkdownCopy.fileName(base: base, number: number)
            number += 1
            guard !taken.contains(where: { $0.compare(name, options: .caseInsensitive) == .orderedSame }) else { continue }
            let url = folder.appendingPathComponent(name, isDirectory: false)
            do {
                try text.write(to: url, options: .withoutOverwriting)
                return url
            } catch CocoaError.fileWriteFileExists {
                continue
            } catch {
                throw Self.folderIsGone(error) || Self.folderRefusesWrites(error) ? MeetingMarkdownCopyFolderError(cause: error) : error
            }
        }
    }

    /// Reads each file again first: a file that the user replaced meanwhile
    /// stays.
    private func deleteFiles(of id: UUID, in entries: [Entry]) throws {
        for entry in entries where owner(of: entry.url) == id {
            try folderStep {
                do {
                    try fileManager.removeItem(at: entry.url)
                } catch CocoaError.fileNoSuchFile {}
            }
        }
    }

    /// Nil when the file went meanwhile.
    private func contents(of url: URL) throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    /// Every item at the top of the folder: a name that it has is taken. A
    /// folder that cannot be listed is missing, or macOS refused access.
    private func entriesOf(_ folder: URL) throws -> [Entry] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        let urls: [URL]
        do {
            urls = try fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
        } catch {
            throw MeetingMarkdownCopyFolderError(cause: error)
        }
        let listed = Set(urls)
        owners = owners.filter { listed.contains($0.key) }
        return urls.map { url in
            guard url.pathExtension.lowercased() == "md", let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true, let modified = values.contentModificationDate, let size = values.fileSize else {
                return Entry(url: url, owner: nil)
            }
            let version = FileVersion(modified: modified, size: size)
            if let cached = owners[url], cached.version == version {
                return Entry(url: url, owner: cached.owner)
            }
            guard let head = head(of: url) else { return Entry(url: url, owner: nil) }
            let owner = MeetingMarkdownCopy.owner(ofHead: head)
            owners[url] = (version, owner)
            return Entry(url: url, owner: owner)
        }
    }

    /// Read now, not from `owners`: nil for a file that cannot be read, which
    /// is the user's.
    private func owner(of url: URL) -> UUID? {
        head(of: url).flatMap(MeetingMarkdownCopy.owner(ofHead:))
    }

    private func head(of url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: MeetingMarkdownCopy.headBytes)
    }

    /// A write or a delete in the folder: an error because the folder went
    /// is a folder failure; another one, such as a locked file, is the
    /// meeting's.
    private func folderStep<T>(_ step: () throws -> T) throws -> T {
        do {
            return try step()
        } catch {
            throw Self.folderIsGone(error) ? MeetingMarkdownCopyFolderError(cause: error) : error
        }
    }

    /// A new file cannot be made: the folder is read-only or refuses writes.
    private static func folderRefusesWrites(_ error: Error) -> Bool {
        let error = error as NSError
        switch error.domain {
        case NSCocoaErrorDomain:
            return error.code == NSFileWriteNoPermissionError || error.code == NSFileWriteVolumeReadOnlyError
        case NSPOSIXErrorDomain:
            return [EACCES, EPERM, EROFS].contains(Int32(error.code))
        default:
            return false
        }
    }

    private static func folderIsGone(_ error: Error) -> Bool {
        let error = error as NSError
        switch error.domain {
        case NSCocoaErrorDomain:
            return error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError
        case NSPOSIXErrorDomain:
            return error.code == Int(ENOENT)
        default:
            return false
        }
    }
}

/// Keeps the Markdown copies of the meetings in the chosen folder. A write
/// of a meeting saves its file after a short pause; a full save writes every
/// summarized meeting. One save or delete runs at a time.
@MainActor
@Observable
final class MeetingMarkdownCopies {
    private enum SaveOrigin {
        case change
        case full
        /// A full save after a failure: its failures start no other one.
        case recovery
    }

    private enum Job {
        case save(SaveOrigin)
        case delete(title: String)

        /// A request of a higher rank replaces a waiting job of the meeting:
        /// a delete wins over a save, a full save over a change.
        var rank: Int {
            switch self {
            case .save(.change): 0
            case .save(.full), .save(.recovery): 1
            case .delete: 2
            }
        }
    }

    private struct Failure {
        let id: UUID
        let title: String?
        let error: Error
        let deleting: Bool
    }

    /// The meetings that a full save writes.
    @ObservationIgnored var meetingIDs: () -> [UUID] = { [] }
    @ObservationIgnored var title: (UUID) -> String? = { _ in nil }

    /// The newest failure, while a meeting's last save or delete failed.
    var failureText: String? {
        guard let failure = failures.last else { return nil }
        if failure.error is MeetingMarkdownCopyFolderError {
            return "Couldn’t save to this folder. Choose it again."
        }
        let reason = failure.error.localizedDescription
        let name = failure.title.map { "“\($0)”" } ?? "a meeting"
        return failure.deleting ? "Couldn’t delete the copy of \(name): \(reason)" : "Couldn’t save \(name): \(reason)"
    }

    private var failures: [Failure] = []
    @ObservationIgnored private let files: MeetingMarkdownCopyFiles
    @ObservationIgnored private let delay: Duration
    @ObservationIgnored private var folder: URL?
    /// Goes up when the switch or the folder changes: a job that started
    /// before it changes no failure and starts nothing.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var timers: [UUID: Task<Void, Never>] = [:]
    /// The deleted meetings whose files are not deleted yet, with their
    /// titles. A full save tries them again, also after a quit.
    @ObservationIgnored private var deletes: [UUID: String]
    @ObservationIgnored var onDeletesChanged: ([MeetingCopyDelete]) -> Void = { _ in }
    @ObservationIgnored private var pending: [(id: UUID, job: Job)] = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    /// A save failed since the last full save: the next good save of a
    /// change starts a recovery.
    @ObservationIgnored private var recoveryDue = false

    init(files: MeetingMarkdownCopyFiles, delay: Duration, deletes: [MeetingCopyDelete]) {
        self.files = files
        self.delay = delay
        self.deletes = Dictionary(deletes.map { ($0.id, $0.title) }) { _, last in last }
    }

    /// Saves into `folder` from now on, starting with a full save. Deletes
    /// that did not end are done there.
    func start(in folder: URL) {
        stop()
        self.folder = folder
        saveAll(.full)
    }

    /// No job runs after the one that runs now, and its result is dropped.
    /// Suniye does not change the folder until the next start; deletes wait
    /// for it.
    func stop() {
        generation += 1
        folder = nil
        timers.values.forEach { $0.cancel() }
        timers = [:]
        pending = []
        failures = []
        recoveryDue = false
    }

    /// A write changed the meeting: its file is saved after the pause, unless
    /// another write comes first.
    func changed(_ id: UUID) {
        guard folder != nil else { return }
        timers[id]?.cancel()
        let delay = delay
        timers[id] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.timers[id] = nil
            self?.enqueue(id, .save(.change))
        }
    }

    /// The meeting was deleted: its files go, now or at the next start.
    func deleted(_ id: UUID, title: String) {
        timers.removeValue(forKey: id)?.cancel()
        deletes[id] = title
        deletesChanged()
        if folder != nil {
            enqueue(id, .delete(title: title))
        }
    }

    private func deletesChanged() {
        onDeletesChanged(deletes.map { MeetingCopyDelete(id: $0.key, title: $0.value) })
    }

    private func saveAll(_ origin: SaveOrigin) {
        for (id, title) in deletes {
            enqueue(id, .delete(title: title))
        }
        for id in meetingIDs() {
            timers.removeValue(forKey: id)?.cancel()
            enqueue(id, .save(origin))
        }
    }

    private func enqueue(_ id: UUID, _ job: Job) {
        if let index = pending.firstIndex(where: { $0.id == id }) {
            if job.rank > pending[index].job.rank {
                pending[index].job = job
            }
        } else {
            pending.append((id, job))
        }
        guard worker == nil else { return }
        worker = Task { [weak self] in await self?.drain() }
    }

    private func drain() async {
        while let folder, !pending.isEmpty {
            let (id, job) = pending.removeFirst()
            let started = generation
            let result: Result<MeetingMarkdownCopyFiles.Outcome, Error>
            do {
                switch job {
                case .save:
                    result = .success(try await files.save(id, in: folder))
                case .delete:
                    result = .success(try await files.delete(id, in: folder))
                }
            } catch {
                result = .failure(error)
            }
            if started == generation {
                finish(id, job, result)
            }
        }
        worker = nil
    }

    private func finish(_ id: UUID, _ job: Job, _ result: Result<MeetingMarkdownCopyFiles.Outcome, Error>) {
        failures.removeAll { $0.id == id }
        switch (job, result) {
        case let (.delete(title), .failure(error)):
            AppLogger.shared.log(.error, "meeting markdown copy not deleted id=\(id.uuidString) error=\(error.localizedDescription)")
            failures.append(Failure(id: id, title: title, error: error, deleting: true))
        case (.delete, .success):
            deletes[id] = nil
            deletesChanged()
        case let (.save(origin), .failure(error)):
            AppLogger.shared.log(.error, "meeting markdown copy not saved id=\(id.uuidString) error=\(error.localizedDescription)")
            failures.append(Failure(id: id, title: self.title(id), error: error, deleting: false))
            if origin != .recovery {
                recoveryDue = true
            }
        case (.save(.change), .success(.written)), (.save(.change), .success(.same)):
            guard recoveryDue else { return }
            recoveryDue = false
            saveAll(.recovery)
        case (.save, .success):
            break
        }
    }
}
