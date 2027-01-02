import Foundation
import Observation

/// What a check of an action item did.
enum MeetingCheckResult {
    /// The item changed and the summary is saved.
    case saved
    /// The item already had that state.
    case unchanged
    /// A newer change set the item while this check saved.
    case superseded
    /// No check now, no line has the key, or the save failed.
    case refused
}

/// The summary of a meeting while its page is open, a check runs, or a
/// save failed. Every summary write of the user goes out from here, one
/// after another through `textSaves`, and each write sends the draft as it
/// is when the write starts. A draft whose text is not on disk stays, also
/// after the page closes, until a save succeeds or a new summary replaces it.
@MainActor
@Observable
final class MeetingSummaryDrafts {
    private struct Draft {
        /// Nil until the summary is read, and while the meeting has none.
        var text: String?
        /// The text on disk, as the last read or save left it.
        var committed: String?
        /// The last read failed; a later read or a new summary clears it.
        var unreadable = false
        var holds = 0
        /// Goes up each time the state of a key changes, so a failed check
        /// goes back only while it is the newest change of its key.
        var keyChanges: [String: Int] = [:]

        var isDirty: Bool {
            text != committed
        }
    }

    private var drafts: [UUID: Draft] = [:]
    /// Meetings whose summary a model is about to write again.
    private(set) var reserved: Set<UUID> = []
    /// Whether the meeting's summary can change now: it is written.
    @ObservationIgnored var isWritten: (UUID) -> Bool = { _ in false }
    /// Writes a summary; `isEdit` is false when only checks changed. False
    /// when it is not saved.
    @ObservationIgnored var write: (_ id: UUID, _ markdown: String, _ isEdit: Bool) async -> Bool = { _, _, _ in false }

    @ObservationIgnored private let store: MeetingStore
    @ObservationIgnored private let textSaves: MeetingTextSaves
    @ObservationIgnored private var loads: [UUID: Task<Void, Never>] = [:]

    init(store: MeetingStore, textSaves: MeetingTextSaves) {
        self.store = store
        self.textSaves = textSaves
    }

    /// The text that a page shows; nil until it is read.
    func text(_ id: UUID) -> String? {
        drafts[id]?.text
    }

    func isUnreadable(_ id: UUID) -> Bool {
        drafts[id]?.unreadable == true
    }

    func isReading(_ id: UUID) -> Bool {
        loads[id] != nil
    }

    /// The page opens: the draft stays until `close`, and the summary is
    /// read if it is not yet.
    func open(_ id: UUID) {
        drafts[id, default: Draft()].holds += 1
        read(id)
    }

    /// The page goes away: its waiting saves start, text that a failed save
    /// left gets one more save, and the draft goes once nothing holds it and
    /// its text is on disk.
    func close(_ id: UUID) {
        textSaves.saveNow(id)
        saveUnsaved(id)
        release(id)
    }

    /// A draft holds text that is not on disk.
    var hasUnsavedText: Bool {
        drafts.values.contains(where: \.isDirty)
    }

    /// The app quits: each draft with text that is not on disk gets one
    /// save.
    func saveAllUnsaved() {
        for id in drafts.keys {
            saveUnsaved(id)
        }
    }

    /// The meeting's draft holds text that is not on disk.
    func isUnsaved(_ id: UUID) -> Bool {
        drafts[id]?.isDirty == true
    }

    func isReserved(_ id: UUID) -> Bool {
        reserved.contains(id)
    }

    /// Until `unreserve`, checks and edits are refused. False when the
    /// meeting is reserved already.
    func reserve(_ id: UUID) -> Bool {
        reserved.insert(id).inserted
    }

    func unreserve(_ id: UUID) {
        reserved.remove(id)
    }

    /// Saves the text that is not on disk yet; false when it is still not.
    func flush(_ id: UUID) async -> Bool {
        saveUnsaved(id)
        await textSaves.finish(id)
        return drafts[id]?.isDirty != true
    }

    /// A model wrote the summary: it replaces the draft at once, before the
    /// page can edit again.
    func install(_ id: UUID, _ markdown: String) {
        guard var draft = drafts[id] else { return }
        guard draft.holds > 0 else {
            drafts[id] = nil
            return
        }
        draft.text = markdown
        draft.committed = markdown
        draft.unreadable = false
        drafts[id] = draft
    }

    /// The meeting is deleted.
    func forget(_ id: UUID) {
        drafts[id] = nil
        reserved.remove(id)
    }

    /// The user changed the summary on the page. `base` is the editor's
    /// text before the change: a check that came while the editor did not
    /// show it yet stays in the draft. When the edit ends, the lines of an
    /// item with mixed states take the item's state on disk, so a line that
    /// the user is still typing does not take the state of an item whose
    /// text it passes. Returns the keys that the change checks, or nil when
    /// the summary cannot change now.
    func edit(_ id: UUID, markdown: String, base: String, ended: Bool) -> Set<String>? {
        guard canChange(id) else { return nil }
        var checked: Set<String> = []
        if !(ended && markdown == base) {
            let latest = drafts[id]?.text ?? base
            let before = MeetingActionItems.states(of: MeetingActionItems.items(in: latest))
            let reconciled = MeetingActionItems.reconciled(edit: markdown, base: base, latest: latest)
            let after = MeetingActionItems.states(of: MeetingActionItems.items(in: reconciled))
            checked = Set(after.filter { $0.value && before[$0.key] != true }.keys)
            set(reconciled, for: id)
        }
        if ended, let text = drafts[id]?.text {
            let onDisk = MeetingActionItems.states(of: MeetingActionItems.items(in: drafts[id]?.committed ?? ""))
            let resolved = MeetingActionItems.resolvingMixedKeys(text, by: onDisk)
            if resolved != text {
                set(resolved, for: id)
            }
        }
        textSaves.edited(.summary, of: id, ended: ended) { [weak self] in
            await self?.writeDraft(id)
        }
        return checked
    }

    /// Checks or unchecks every line of `key` and saves the summary. When
    /// the save fails, the check goes out of the draft, unless a newer
    /// change set the key since.
    func setItem(_ id: UUID, key: String, done: Bool) async -> MeetingCheckResult {
        guard canChange(id) else { return .refused }
        drafts[id, default: Draft()].holds += 1
        defer { release(id) }
        await load(id)
        guard canChange(id), let draft = drafts[id], let current = draft.text,
              let changed = MeetingActionItems.settingKey(current, key, done: done) else { return .refused }
        let isCommitted = { (text: String?) in
            text.map { MeetingActionItems.states(of: MeetingActionItems.items(in: $0))[key] == done } ?? false
        }
        if isCommitted(draft.committed), isCommitted(current) {
            return .unchanged
        }
        // A check that a failed save left in the draft is saved now.
        let checks = !isCommitted(current)
        if checks {
            set(changed, for: id)
        }
        let change = drafts[id]?.keyChanges[key]
        textSaves.save(.summary, of: id) { [weak self] in
            await self?.writeDraft(id)
        }
        await textSaves.finish(id)
        if isCommitted(drafts[id]?.committed) {
            return .saved
        }
        guard drafts[id]?.keyChanges[key] == change else { return .superseded }
        if checks, let latest = drafts[id]?.text, let reverted = MeetingActionItems.settingKey(latest, key, done: !done) {
            set(reverted, for: id)
        }
        return .refused
    }

    private func canChange(_ id: UUID) -> Bool {
        isWritten(id) && !isReserved(id)
    }

    private func set(_ text: String, for id: UUID) {
        var draft = drafts[id, default: Draft()]
        let before = MeetingActionItems.states(of: MeetingActionItems.items(in: draft.text ?? ""))
        let after = MeetingActionItems.states(of: MeetingActionItems.items(in: text))
        for key in Set(before.keys).union(after.keys) where before[key] != after[key] {
            draft.keyChanges[key, default: 0] += 1
        }
        draft.text = text
        drafts[id] = draft
    }

    /// Starts a save of the draft when its text is not on disk and no save
    /// of the summary waits or runs.
    private func saveUnsaved(_ id: UUID) {
        guard drafts[id]?.isDirty == true, !textSaves.hasWork(.summary, of: id) else { return }
        textSaves.save(.summary, of: id) { [weak self] in
            await self?.writeDraft(id)
        }
    }

    private func writeDraft(_ id: UUID) async {
        guard let draft = drafts[id], draft.isDirty, let text = draft.text else { return }
        let isEdit = !(draft.committed.map { MeetingActionItems.onlyChecksDiffer($0, text) } ?? false)
        if await write(id, text, isEdit) {
            drafts[id]?.committed = text
        }
    }

    /// Reads the summary into a draft that has no text yet. Loads of one
    /// meeting share one read.
    private func load(_ id: UUID) async {
        await read(id)?.value
    }

    /// Starts the read before it returns, so `isReading` is true from `open`
    /// on.
    @discardableResult
    private func read(_ id: UUID) -> Task<Void, Never>? {
        guard drafts[id]?.text == nil else { return nil }
        if let running = loads[id] {
            return running
        }
        let task = Task { [weak self, store] in
            defer { self?.loads[id] = nil }
            let loaded: String?
            let unreadable: Bool
            do {
                loaded = try await store.savedSummary(of: id)
                unreadable = false
            } catch {
                AppLogger.shared.log(.error, "meeting summary not read id=\(id.uuidString) error=\(error.localizedDescription)")
                loaded = nil
                unreadable = true
            }
            guard let self, drafts[id] != nil, drafts[id]?.text == nil else { return }
            drafts[id]?.text = loaded
            drafts[id]?.committed = loaded
            drafts[id]?.unreadable = unreadable
        }
        loads[id] = task
        return task
    }

    /// The draft goes when nothing holds it, its saves ended and its text
    /// is on disk.
    private func release(_ id: UUID) {
        drafts[id]?.holds -= 1
        guard drafts[id]?.holds == 0 else { return }
        Task { [weak self] in
            guard let self else { return }
            await textSaves.finish(id)
            if let draft = drafts[id], draft.holds == 0, !draft.isDirty, !textSaves.hasWork(.summary, of: id) {
                drafts[id] = nil
            }
        }
    }
}
