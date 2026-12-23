import Foundation
import Observation

enum MeetingNotes {
    /// `text` as a new paragraph after `notes`.
    static func appending(_ text: String, to notes: String) -> String {
        if notes.isEmpty {
            return text
        }
        if notes.hasSuffix("\n\n") {
            return notes + text
        }
        if notes.hasSuffix("\n") {
            return notes + "\n" + text
        }
        return notes + "\n\n" + text
    }
}

enum MeetingNotesError: Error, Equatable {
    /// The notes file is there but cannot be read, so nothing writes over it.
    case unreadable
    case saveFailed
}

/// The notes of a meeting while its page is open or a command line append
/// runs: what the user typed, with every append in it. Every notes write goes
/// out from here, one after another through `textSaves`, so the page and the
/// command line never write over each other.
@MainActor
@Observable
final class MeetingNotesDrafts {
    private(set) var texts: [UUID: String] = [:]
    /// Called after each write, also a failed one, with the notes it wrote.
    @ObservationIgnored var onWrite: ((UUID, String) -> Void)?

    @ObservationIgnored private let store: MeetingStore
    @ObservationIgnored private let textSaves: MeetingTextSaves
    /// Open pages and appends in progress. The draft stays while any of
    /// them holds it, also while one waits for the notes to load.
    @ObservationIgnored private var holds: [UUID: Int] = [:]
    @ObservationIgnored private var loads: [UUID: Task<String?, Never>] = [:]

    init(store: MeetingStore, textSaves: MeetingTextSaves) {
        self.store = store
        self.textSaves = textSaves
    }

    /// The page opens: its notes, from the draft or the disk; nil when they
    /// cannot be read. Each call holds the draft until `close`.
    func open(_ id: UUID) async -> String? {
        hold(id)
        return await draft(id)
    }

    /// A page or an append holds the draft.
    func isHeld(_ id: UUID) -> Bool {
        holds[id] != nil
    }

    /// The page goes away: its waiting saves start, and the draft goes once
    /// nothing holds it.
    func close(_ id: UUID) {
        textSaves.saveNow(id)
        release(id)
    }

    /// The user changed the notes on the page. `base` is the editor's text
    /// before the change. When an append added text after `base` that the
    /// editor did not show yet, that text stays after the user's change.
    func edit(_ id: UUID, markdown: String, base: String, ended: Bool) {
        let draft = texts[id] ?? base
        let notes = draft != base && draft.hasPrefix(base) ? markdown + draft.dropFirst(base.count) : markdown
        texts[id] = notes
        textSaves.edited(.notes, of: id, ended: ended) { [weak self] in
            try await self?.write(notes, for: id)
        }
    }

    /// Adds `text` as a new paragraph at the end of the notes, after the
    /// text the user typed on the page, and returns the notes before and
    /// after it when they are on disk.
    func append(_ text: String, to id: UUID) async throws -> (before: String, after: String) {
        hold(id)
        defer { release(id) }
        guard let loaded = await draft(id) else {
            throw MeetingNotesError.unreadable
        }
        let before = texts[id] ?? loaded
        let notes = MeetingNotes.appending(text, to: before)
        texts[id] = notes
        let result = SaveResult()
        textSaves.save(.notes, of: id) { [weak self] in
            try await self?.write(notes, for: id)
            result.saved = self != nil
        }
        await textSaves.finish(id)
        guard result.saved else {
            // The caller hears that the text is not saved, so the open page
            // must not keep it and save it later. Text typed meanwhile stays.
            let added = notes.dropFirst(before.count)
            if let draft = texts[id], draft.hasSuffix(added) {
                texts[id] = String(draft.dropLast(added.count))
            }
            if let draft = texts[id] {
                textSaves.retryFailure(.notes, of: id) { [weak self] in
                    try await self?.write(draft, for: id)
                }
            }
            throw MeetingNotesError.saveFailed
        }
        return (before, notes)
    }

    /// The draft, or the notes from disk, which become the draft while a
    /// page or an append holds it. Loads of one meeting share one read.
    private func draft(_ id: UUID) async -> String? {
        if let draft = texts[id] {
            return draft
        }
        let load = loads[id] ?? Task { [store] in try? await store.savedNotes(of: id) }
        loads[id] = load
        let loaded = await load.value
        loads[id] = nil
        // An edit or an append that came during the read wins.
        if let draft = texts[id] {
            return draft
        }
        if let loaded, holds[id] != nil {
            texts[id] = loaded
        }
        return loaded
    }

    private func write(_ notes: String, for id: UUID) async throws {
        defer { onWrite?(id, notes) }
        do {
            try await store.saveNotes(notes, for: id)
        } catch {
            AppLogger.shared.log(.error, "meeting notes not saved id=\(id.uuidString) error=\(error.localizedDescription)")
            throw error
        }
    }

    private func hold(_ id: UUID) {
        holds[id, default: 0] += 1
    }

    /// The draft goes when no page or append holds it, its saves ended and
    /// its text is on disk.
    private func release(_ id: UUID) {
        let count = (holds[id] ?? 1) - 1
        holds[id] = count > 0 ? count : nil
        guard count <= 0 else { return }
        Task { [weak self] in
            guard let self else { return }
            await textSaves.finish(id)
            if holds[id] == nil, !textSaves.hasWork(.notes, of: id), textSaves.failure(.notes, of: id) == nil {
                texts[id] = nil
            }
        }
    }

    /// Whether the save of one append reached the disk.
    @MainActor
    private final class SaveResult {
        var saved = false
    }
}
