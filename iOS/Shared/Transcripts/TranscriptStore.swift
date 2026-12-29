import Foundation

/// One dictation.
nonisolated struct Transcript: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    let date: Date
    let text: String
    /// The words before Magic Format changed them.
    let original: String?

    init(id: UUID = UUID(), date: Date = .now, text: String, original: String? = nil) {
        self.id = id
        self.date = date
        self.text = text
        self.original = original
    }

    /// This dictation with the text that Magic Format gave, or as it is when Magic Format gave none
    /// or changed nothing.
    func formatted(_ formatted: String?) -> Transcript {
        guard let formatted, formatted != text else { return self }
        return Transcript(id: id, date: date, text: formatted, original: text)
    }
}

/// The transcripts in the App Group container, one file for each. Each change adds or removes one
/// file, so no writer waits for another.
nonisolated struct TranscriptStore: Sendable {
    let folder: URL

    /// Nil when the build has no App Group.
    init?() {
        guard let container = AppGroup.container else { return nil }
        folder = container.appending(path: "Library/Application Support/Transcripts", directoryHint: .isDirectory)
    }

    func add(_ transcript: Transcript) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(transcript).write(to: file(of: transcript.id), options: .atomic)
    }

    /// Writes over a transcript that is still there. Returns false, and writes nothing, when the
    /// transcript was deleted.
    @discardableResult
    func replace(_ transcript: Transcript) throws -> Bool {
        let file = file(of: transcript.id)
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return false }
        try JSONEncoder().encode(transcript).write(to: file, options: .atomic)
        return true
    }

    /// The newest first. A file that does not decode is left out.
    func all() -> [Transcript] {
        read(files())
    }

    /// The `count` transcripts that were written last, newest first. A transcript is written when
    /// its dictation ends, so the other files are not read.
    func newest(_ count: Int) -> [Transcript] {
        let written = files().map { file in
            (file, (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast)
        }
        return read(written.sorted { $0.1 > $1.1 }.prefix(count).map(\.0))
    }

    private func files() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { $0.pathExtension == "json" }
    }

    private func read(_ files: [URL]) -> [Transcript] {
        let decoder = JSONDecoder()
        return files
            .compactMap { file in (try? Data(contentsOf: file)).flatMap { try? decoder.decode(Transcript.self, from: $0) } }
            .sorted { $0.date > $1.date }
    }

    func remove(_ id: UUID) throws {
        try FileManager.default.removeItem(at: file(of: id))
    }

    func removeAll() throws {
        guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else { return }
        try FileManager.default.removeItem(at: folder)
    }

    private func file(of id: UUID) -> URL {
        folder.appending(path: id.uuidString + ".json")
    }
}
