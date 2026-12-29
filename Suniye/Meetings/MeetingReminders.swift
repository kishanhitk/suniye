import Foundation
import Observation

enum MeetingRemindersAccess: Equatable {
    case notAsked
    case granted
    case denied
}

/// A reminder: its ID on this Mac, and the ID that other devices share.
struct MeetingReminderID: Hashable, Sendable {
    var local: String
    var external: String?
}

/// A reminder as a read found it.
struct MeetingReminderRead: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case done(Bool)
        /// No reminder has the local or the external ID.
        case gone
        /// More than one reminder has the external ID.
        case unknown
    }

    let state: State
    /// The ID of the reminder that the read found; it differs from the
    /// asked ID when only the external ID found it.
    let resolved: MeetingReminderID
}

/// The Reminders app of the Mac.
@MainActor
protocol MeetingReminders: AnyObject {
    var access: MeetingRemindersAccess { get }
    /// Reminders changed, on this Mac or on another device.
    var onChange: (() -> Void)? { get set }
    func requestAccess() async -> Bool
    /// Adds an open reminder to the default list for new reminders.
    func add(title: String, notes: String) async throws -> MeetingReminderID
    /// Returns the ID of the reminder that it changed.
    func setCompleted(_ id: MeetingReminderID, _ done: Bool) async throws -> MeetingReminderID
    /// Throws when Suniye has no access or the read fails.
    func states(of ids: [MeetingReminderID]) async throws -> [MeetingReminderID: MeetingReminderRead]
}

/// An action item of a meeting that has a reminder. `done` is the state
/// that the item and the reminder had at the last sync that worked.
struct MeetingReminderLink: Codable, Equatable, Sendable {
    let key: String
    var reminderID: String
    var externalID: String?
    var done: Bool

    init(key: String, reminder: MeetingReminderID, done: Bool) {
        self.key = key
        reminderID = reminder.local
        externalID = reminder.external
        self.done = done
    }

    var reminder: MeetingReminderID {
        get { MeetingReminderID(local: reminderID, external: externalID) }
        set {
            reminderID = newValue.local
            externalID = newValue.external
        }
    }
}

enum MeetingReminderAddResult {
    case added
    case noAccess
    /// The saved summary has no such item, or it cannot change now.
    case notAdded
    case meetingDeleted
    case failed(Error)
}

/// Keeps the action items that have a reminder in step with Reminders.
/// One run at a time per meeting does every Reminders write and read; a
/// request during a run makes one more run after it. A run adds the
/// reminders that clicks wait for, then compares each link: the side that
/// changed since the last sync sets the other side. Each add and each
/// compare reads the summary again, so a run stops when a model starts to
/// write the summary.
@MainActor
@Observable
final class MeetingReminderSync {
    private(set) var links: [UUID: [MeetingReminderLink]] = [:]
    /// The clicks that wait for an add, by meeting and item.
    private var waiters: [UUID: [String: [CheckedContinuation<MeetingReminderAddResult, Never>]]] = [:]

    /// The saved summary of a meeting whose items can change now; nil when
    /// a model is about to write it, it cannot be read, or the page has text
    /// that is not saved. `saveFirst` saves that text first.
    @ObservationIgnored var summary: (_ id: UUID, _ saveFirst: Bool) async -> String? = { _, _ in nil }
    /// Sets an item in the summary and saves it; false when it is not saved.
    @ObservationIgnored var setItem: (_ id: UUID, _ key: String, _ done: Bool) async -> Bool = { _, _, _ in false }
    @ObservationIgnored var reminderNotes: (UUID) -> String = { _ in "" }
    /// A new reminder is in Reminders.
    @ObservationIgnored var onAdded: () -> Void = {}

    @ObservationIgnored private let store: MeetingStore
    @ObservationIgnored private let reminders: MeetingReminders
    /// The meetings whose links file was read.
    @ObservationIgnored private var loaded: Set<UUID> = []
    /// The meetings whose links file could not be read.
    @ObservationIgnored private var unreadable: Set<UUID> = []
    /// The meetings whose links in memory are not on disk.
    @ObservationIgnored private var unsaved: Set<UUID> = []
    @ObservationIgnored private var runs: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var runsAgain: Set<UUID> = []

    init(store: MeetingStore, reminders: MeetingReminders) {
        self.store = store
        self.reminders = reminders
        reminders.onChange = { [weak self] in self?.requestAll() }
    }

    func isLinked(_ id: UUID, key: String) -> Bool {
        links[id]?.contains { $0.key == key } == true
    }

    /// The items whose add waits or runs.
    func addingKeys(of id: UUID) -> Set<String> {
        waiters[id].map { Set($0.keys) } ?? []
    }

    /// Reads the links of the meetings, then syncs them.
    func load(_ ids: [UUID]) async {
        for id in ids {
            try? await loadLinks(id)
        }
        requestAll()
    }

    /// Adds a reminder for an item. The first add asks for access. A click
    /// while the item's add waits gets the result of that add.
    func add(_ id: UUID, key: String) async -> MeetingReminderAddResult {
        if isLinked(id, key: key) {
            return .added
        }
        if reminders.access == .notAsked {
            _ = await reminders.requestAccess()
        }
        guard reminders.access == .granted else { return .noAccess }
        return await withCheckedContinuation { continuation in
            waiters[id, default: [:]][key, default: []].append(continuation)
            request(id)
        }
    }

    func request(_ id: UUID) {
        guard links[id] != nil || waiters[id] != nil || unsaved.contains(id) || unreadable.contains(id) else { return }
        guard runs[id] == nil else {
            runsAgain.insert(id)
            return
        }
        runs[id] = Task { [weak self] in
            await self?.run(id)
            self?.runEnded(id)
        }
    }

    /// Syncs every meeting that has links, or links to write or read again.
    func requestAll() {
        for id in Set(links.keys).union(unsaved).union(unreadable) {
            request(id)
        }
    }

    /// Returns when no run of the meeting runs. A run stops at its next read
    /// of the summary once the summary cannot change, and keeps the results
    /// of the Reminders writes that it started.
    func finishRun(_ id: UUID) async {
        while let run = runs[id] {
            await run.value
        }
    }

    /// The meeting is deleted; its reminders stay in Reminders.
    func forget(_ id: UUID) {
        runs[id]?.cancel()
        runsAgain.remove(id)
        links[id] = nil
        loaded.remove(id)
        unreadable.remove(id)
        unsaved.remove(id)
        for key in addingKeys(of: id) {
            answer(id, key: key, with: .meetingDeleted)
        }
    }

    private func runEnded(_ id: UUID) {
        runs[id] = nil
        if runsAgain.remove(id) != nil {
            request(id)
        }
    }

    /// A load that ends after another load, or after a run changed the
    /// links, keeps the links in memory.
    private func loadLinks(_ id: UUID) async throws {
        guard !loaded.contains(id) else { return }
        let saved: [MeetingReminderLink]
        do {
            saved = try await store.reminderLinks(of: id)
        } catch {
            guard !loaded.contains(id) else { return }
            AppLogger.shared.log(.error, "meeting reminder links not read id=\(id.uuidString) error=\(error.localizedDescription)")
            unreadable.insert(id)
            throw error
        }
        guard !loaded.contains(id) else { return }
        loaded.insert(id)
        unreadable.remove(id)
        links[id] = saved.isEmpty ? nil : saved
    }

    private func run(_ id: UUID) async {
        do {
            try await loadLinks(id)
        } catch {
            answerAll(id, with: .failed(error))
            return
        }
        if unsaved.contains(id) {
            await write(id)
        }
        guard reminders.access == .granted else {
            answerAll(id, with: .noAccess)
            return
        }
        await addWaiting(of: id)
        guard !Task.isCancelled, let current = links[id], await summary(id, false) != nil else { return }
        let reads: [MeetingReminderID: MeetingReminderRead]
        do {
            reads = try await reminders.states(of: current.map(\.reminder))
        } catch {
            AppLogger.shared.log(.error, "meeting reminders not read id=\(id.uuidString) error=\(error.localizedDescription)")
            return
        }
        var kept: [MeetingReminderLink] = []
        for (index, link) in current.enumerated() {
            guard !Task.isCancelled else { return }
            guard let text = await summary(id, false) else {
                kept += current[index...]
                break
            }
            if let link = await reconciled(link, read: reads[link.reminder], in: text, of: id) {
                kept.append(link)
            }
        }
        guard !Task.isCancelled else { return }
        await save(kept, of: id)
    }

    /// The link after its compare; nil when it goes: the reminder is gone,
    /// or the summary has no line with the key.
    private func reconciled(_ link: MeetingReminderLink, read: MeetingReminderRead?, in text: String, of id: UUID) async -> MeetingReminderLink? {
        guard let read, case let .done(reminderDone) = read.state else {
            return read?.state == .gone ? nil : link
        }
        var link = link
        link.reminder = read.resolved
        guard let itemDone = MeetingActionItems.states(of: MeetingActionItems.items(in: text))[link.key] else { return nil }
        if reminderDone == itemDone {
            link.done = itemDone
        } else if itemDone == link.done {
            if await setItem(id, link.key, reminderDone) {
                link.done = reminderDone
            }
        } else {
            do {
                link.reminder = try await reminders.setCompleted(link.reminder, itemDone)
                link.done = itemDone
            } catch {
                AppLogger.shared.log(.error, "meeting reminder not changed id=\(id.uuidString) error=\(error.localizedDescription)")
            }
        }
        return link
    }

    /// Adds the reminders that clicks wait for, open, for the items that
    /// the summary has. When the user checked an item meanwhile, the
    /// compare after the adds completes its reminder.
    private func addWaiting(of id: UUID) async {
        for key in addingKeys(of: id) {
            guard !Task.isCancelled else { return }
            let result: MeetingReminderAddResult
            if isLinked(id, key: key) {
                result = .added
            } else if let text = await summary(id, true), let item = MeetingActionItems.uniqueItems(in: text).first(where: { $0.key == key }) {
                do {
                    let reminder = try await reminders.add(title: item.text, notes: reminderNotes(id))
                    guard !Task.isCancelled else { return }
                    await save((links[id] ?? []) + [MeetingReminderLink(key: key, reminder: reminder, done: false)], of: id)
                    guard !Task.isCancelled else { return }
                    onAdded()
                    result = .added
                } catch {
                    AppLogger.shared.log(.error, "meeting reminder not added id=\(id.uuidString) error=\(error.localizedDescription)")
                    result = .failed(error)
                }
            } else {
                result = .notAdded
            }
            answer(id, key: key, with: result)
        }
    }

    private func answerAll(_ id: UUID, with result: MeetingReminderAddResult) {
        for key in addingKeys(of: id) {
            answer(id, key: key, with: result)
        }
    }

    /// Answers every click on the item, also the clicks that came while its
    /// add ran.
    private func answer(_ id: UUID, key: String, with result: MeetingReminderAddResult) {
        let continuations = waiters[id]?.removeValue(forKey: key) ?? []
        if waiters[id]?.isEmpty == true {
            waiters[id] = nil
        }
        continuations.forEach { $0.resume(returning: result) }
    }

    /// Memory takes the links at once; a failed write is written again at
    /// the next run of the meeting.
    private func save(_ new: [MeetingReminderLink], of id: UUID) async {
        guard new != (links[id] ?? []) || unsaved.contains(id) else { return }
        links[id] = new.isEmpty ? nil : new
        await write(id)
    }

    private func write(_ id: UUID) async {
        do {
            try await store.saveReminderLinks(links[id] ?? [], for: id)
            unsaved.remove(id)
        } catch {
            AppLogger.shared.log(.error, "meeting reminder links not saved id=\(id.uuidString) error=\(error.localizedDescription)")
            if !Task.isCancelled {
                unsaved.insert(id)
            }
        }
    }
}
