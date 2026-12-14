import Foundation
import os

/// The open-the-app path, as the app and the keyboard share it: the app records while the user
/// is back in the other app, and leaves the text for the keyboard to insert. Each record is a
/// file in the App Group container, and a Darwin signal follows each change.
nonisolated enum RemoteDictation {
    /// The app opens on this URL and starts to record.
    static let recordURL = URL(string: "\(BuildIdentity.urlScheme)://record")!

    /// The app's dictation, while the user can be back in the other app.
    struct Recording: Codable, Equatable, Sendable {
        enum Phase: String, Codable, Sendable {
            case recording
            case transcribing
            case formatting
        }

        let phase: Phase
        let since: Date
    }

    /// The text of the last dictation in the app, until the keyboard inserts or dismisses it.
    struct Waiting: Codable, Equatable, Sendable {
        let id: UUID
        let text: String
        let date: Date
    }

    /// The app writes its record again this often while it works.
    static let heartbeat: Duration = .seconds(2)
    /// A record that the app has not written for this long is from an app that ended.
    private static let recordingTimeout: TimeInterval = 6
    /// After this, the user no longer waits for the text. It stays in Transcripts.
    private static let waitingLifetime: TimeInterval = 10 * 60
    private static let log = Logger(category: "remote")

    static var recording: Recording? {
        guard let file = file("recording"),
              let written = try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.modificationDate] as? Date,
              Date.now.timeIntervalSince(written) < recordingTimeout
        else { return nil }
        return read(file)
    }

    static var waiting: Waiting? {
        guard let file = file("waiting"), let waiting: Waiting = read(file) else { return nil }
        return Date.now.timeIntervalSince(waiting.date) < waitingLifetime ? waiting : nil
    }

    /// The app calls it again every heartbeat. Only a change sends the signal.
    static func setRecording(_ recording: Recording?) {
        guard let file = file("recording") else { return }
        let old: Recording? = read(file)
        write(recording, to: file)
        if old != recording {
            DarwinSignal.recordingChanged.post()
        }
    }

    static func setWaiting(_ waiting: Waiting?) {
        guard let file = file("waiting") else { return }
        write(waiting, to: file)
        DarwinSignal.waitingChanged.post()
    }

    /// Clears the text only when it is still `id`, so that a newer text stays.
    static func clearWaiting(_ id: UUID) {
        guard let file = file("waiting"), let waiting: Waiting = read(file), waiting.id == id else { return }
        setWaiting(nil)
    }

    /// Nil when the App Group container is out of reach.
    private static func file(_ name: String) -> URL? {
        AppGroup.container?.appending(path: "Library/Application Support/Remote/\(name).json")
    }

    private static func read<Value: Decodable>(_ file: URL) -> Value? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    private static func write(_ value: (some Encodable)?, to file: URL) {
        do {
            if let value {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(value).write(to: file, options: .atomic)
            } else if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
                try FileManager.default.removeItem(at: file)
            }
        } catch {
            log.error("Could not write \(file.lastPathComponent, privacy: .public): \(error, privacy: .public)")
        }
    }
}
