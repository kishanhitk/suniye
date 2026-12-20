import Foundation

/// A folder of meetings. A meeting can be in many folders.
struct MeetingFolder: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var name: String
    /// In the order they were added. An ID can name a meeting in the Trash,
    /// or one that is gone until the next write.
    var meetingIDs: [UUID]
    /// The repeating events whose new meetings join the folder.
    var addsSeries: [String]
    /// The repeating events that the folder does not ask about again.
    var declinedSeries: [String]

    init(id: UUID = UUID(), name: String) {
        self.id = id
        self.name = name
        meetingIDs = []
        addsSeries = []
        declinedSeries = []
    }

    mutating func set(_ meetingID: UUID, contained: Bool) {
        if !contained {
            meetingIDs.removeAll { $0 == meetingID }
        } else if !meetingIDs.contains(meetingID) {
            meetingIDs.append(meetingID)
        }
    }

    /// Add Future Meetings with `adds`, else Not Now or Stop Adding. A series
    /// is in one of the two lists at most.
    mutating func decide(_ seriesID: String, adds: Bool) {
        addsSeries.removeAll { $0 == seriesID }
        declinedSeries.removeAll { $0 == seriesID }
        if adds {
            addsSeries.append(seriesID)
        } else {
            declinedSeries.append(seriesID)
        }
    }
}

enum MeetingFolderError: LocalizedError, Equatable {
    case emptyName
    case nameTaken

    var errorDescription: String? {
        switch self {
        case .emptyName: "Every folder needs a name."
        case .nameTaken: MeetingFolders.nameTakenMessage
        }
    }
}

enum MeetingFolders {
    static let nameTakenMessage = "A folder with this name already exists."

    /// The name as it is saved: without the spaces at its ends.
    static func trimmed(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A folder other than `excluded` has this name, case ignored.
    static func isTaken(_ name: String, in folders: [MeetingFolder], excluding excluded: UUID? = nil) -> Bool {
        folders.contains { $0.id != excluded && $0.name.caseInsensitiveCompare(trimmed(name)) == .orderedSame }
    }

    /// Throws when the name is empty or another folder has it.
    static func check(_ name: String, in folders: [MeetingFolder], excluding excluded: UUID? = nil) throws {
        guard !trimmed(name).isEmpty else { throw MeetingFolderError.emptyName }
        guard !isTaken(name, in: folders, excluding: excluded) else { throw MeetingFolderError.nameTaken }
    }
}

/// `folders.json` in the meetings folder, in the order the folders were
/// made. A file that does not decode is not written over.
actor MeetingFolderStore {
    enum StoreError: LocalizedError {
        case unreadable

        var errorDescription: String? {
            "The saved folders could not be read, so Suniye did not write over them."
        }
    }

    private struct File: Codable {
        var folders: [MeetingFolder]
    }

    nonisolated let fileURL: URL
    private let meetings: MeetingStore
    private var revision = 0

    init(meetings: MeetingStore) {
        self.meetings = meetings
        fileURL = meetings.rootDirectory.appendingPathComponent("folders.json")
    }

    /// The saved folders, none when the file cannot be read, and the number
    /// of the last write.
    func folders() -> (folders: [MeetingFolder], revision: Int) {
        (load() ?? [], revision)
    }

    /// Changes the folders with one read and one write in the actor, so two
    /// changes at once cannot lose each other. Each write also removes the
    /// IDs of meetings whose folder is gone from the disk; a meeting that
    /// cannot be read keeps its folders. Returns the folders, a number that
    /// goes up with each write, and how many times a meeting joined a folder;
    /// a change that changes nothing writes nothing.
    func change(_ change: @Sendable (inout [MeetingFolder]) throws -> Void) throws -> (folders: [MeetingFolder], revision: Int, joined: Int) {
        guard let saved = load() else { throw StoreError.unreadable }
        var folders = saved
        try change(&folders)
        guard folders != saved else { return (folders, revision, 0) }
        for index in folders.indices {
            folders[index].meetingIDs.removeAll { !FileManager.default.fileExists(atPath: meetings.folder(for: $0).path) }
        }
        let before = Dictionary(saved.map { ($0.id, Set($0.meetingIDs)) }, uniquingKeysWith: { first, _ in first })
        let joined = folders.reduce(0) { count, folder in
            count + Set(folder.meetingIDs).subtracting(before[folder.id] ?? []).count
        }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(File(folders: folders)).write(to: fileURL, options: .atomic)
        revision += 1
        return (folders, revision, joined)
    }

    /// nil when the file is there but cannot be read.
    private func load() -> [MeetingFolder]? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        do {
            return try JSONDecoder().decode(File.self, from: Data(contentsOf: fileURL)).folders
        } catch {
            AppLogger.shared.log(.error, "meeting folders unreadable error=\(error.localizedDescription)")
            return nil
        }
    }
}
