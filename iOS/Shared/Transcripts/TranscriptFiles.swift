import Foundation
import os

/// The transcript files, changed and read off the main actor one at a time, in the order in which
/// the calls start.
nonisolated final class TranscriptFiles: Sendable {
    private static let log = Logger(category: "transcripts")
    private let store: TranscriptStore
    private let queue = DispatchQueue(label: "dev.suniye.ios.transcripts")

    init(store: TranscriptStore) {
        self.store = store
    }

    func all() async -> [Transcript] {
        await read { $0.all() }
    }

    func newest(_ count: Int) async -> [Transcript] {
        await read { $0.newest(count) }
    }

    private func read(_ read: @escaping @Sendable (TranscriptStore) -> [Transcript]) async -> [Transcript] {
        await withCheckedContinuation { continuation in
            queue.async { [store] in continuation.resume(returning: read(store)) }
        }
    }

    /// Starts the change after the calls before it. A failure goes to the log as "The transcript
    /// was not `what`".
    func change(_ what: StaticString, _ change: @escaping @Sendable (TranscriptStore) throws -> Void) {
        queue.async { [store] in Self.run(what, change, on: store) }
    }

    /// As `change`, and returns when the change is done.
    func changed(_ what: StaticString, _ change: @escaping @Sendable (TranscriptStore) throws -> Void) async {
        await withCheckedContinuation { continuation in
            queue.async { [store] in
                Self.run(what, change, on: store)
                continuation.resume()
            }
        }
    }

    private static func run(_ what: StaticString, _ change: (TranscriptStore) throws -> Void, on store: TranscriptStore) {
        do {
            try change(store)
        } catch {
            log.error("The transcript was not \(what, privacy: .public): \(error, privacy: .public)")
        }
    }
}
