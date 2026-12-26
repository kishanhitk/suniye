import Foundation
import os

/// The clipboard history file in the App Group container. The keyboard adds the clips. The app
/// drops the clips that expired, and all clips when the user turns history off.
nonisolated struct ClipboardStore: Sendable {
    private static let log = Logger(category: "clipboard")
    private let file: URL

    /// Nil when the App Group container is out of reach.
    init?() {
        guard let container = AppGroup.container else { return nil }
        file = container.appending(path: "Library/Application Support/Clipboard/history.json")
    }

    /// An empty history when there is no file, or when the file does not decode. Throws when the
    /// file is out of reach, as while the iPhone is locked, so that no change writes over it.
    func load() throws -> ClipboardHistory {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return ClipboardHistory()
        }
        do {
            return try JSONDecoder().decode(ClipboardHistory.self, from: data)
        } catch {
            Self.log.error("The clipboard history did not decode, so it starts empty: \(error, privacy: .public)")
            return ClipboardHistory()
        }
    }

    /// Changes the history on disk after it drops the clips that expired, and returns it. The file
    /// is written only when the history changed.
    @discardableResult
    func update(_ change: (inout ClipboardHistory) -> Void = { _ in }) throws -> ClipboardHistory {
        let stored = try load()
        var history = stored
        history.removeExpired(now: .now)
        change(&history)
        guard history != stored else { return history }
        var folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A backup would keep the clips after they expire.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try JSONEncoder().encode(history).write(to: file, options: [.atomic, .completeFileProtection])
        return history
    }

    /// The keyboard drops expired clips only while it shows, so the app also drops them when it
    /// comes to the front.
    @concurrent
    static func removeExpired() async {
        do {
            try ClipboardStore()?.update()
        } catch {
            log.error("Could not drop the expired clips: \(error, privacy: .public)")
        }
    }
}
