import EventKit

/// Reminders of the Mac through EventKit, in every account that macOS
/// Reminders shows.
@MainActor
final class EventKitMeetingReminders: MeetingReminders {
    var onChange: (() -> Void)?

    private let store = ReminderStore()
    private var observer: NSObjectProtocol?
    /// The user allowed access in this run of the app. The status of EventKit
    /// can stay at "not determined" after that answer.
    private var allowed = false

    init() {
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store.store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onChange?() }
        }
    }

    var access: MeetingRemindersAccess {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .notDetermined:
            return allowed ? .granted : .notAsked
        case .fullAccess:
            return .granted
        case .denied, .restricted, .writeOnly:
            return .denied
        @unknown default:
            return .denied
        }
    }

    func requestAccess() async -> Bool {
        do {
            allowed = try await store.store.requestFullAccessToReminders()
            AppLogger.shared.log(.info, "reminders access allowed=\(allowed) status=\(EKEventStore.authorizationStatus(for: .reminder).rawValue)")
            return allowed
        } catch {
            AppLogger.shared.log(.error, "reminders access request failed error=\(error.localizedDescription)")
            return false
        }
    }

    func add(title: String, notes: String) async throws -> MeetingReminderID {
        try await store.add(title: title, notes: notes)
    }

    func setCompleted(_ id: MeetingReminderID, _ done: Bool) async throws -> MeetingReminderID {
        try await store.setCompleted(id, done)
    }

    func states(of ids: [MeetingReminderID]) async throws -> [MeetingReminderID: MeetingReminderRead] {
        try await store.states(of: ids)
    }
}

enum MeetingRemindersError: LocalizedError {
    case noDefaultList
    case notFound
    /// The store shows no reminder list: Suniye has no access, or the store
    /// did not load. A missing reminder is not gone then.
    case notLoaded

    var errorDescription: String? {
        switch self {
        case .noDefaultList:
            return "Reminders has no default list. Choose one in Reminders › Settings."
        case .notFound:
            return "The reminder is not in Reminders."
        case .notLoaded:
            return "Reminders shows no list."
        }
    }
}

/// The event store. Its work runs on a queue of its own: a call can take a
/// moment, and no two calls run at the same time.
private final class ReminderStore: @unchecked Sendable {
    let store = EKEventStore()
    private let queue = DispatchQueue(label: "dev.suniye.reminders")

    private enum Lookup {
        case found(EKReminder)
        case gone
        case many
    }

    func add(title: String, notes: String) async throws -> MeetingReminderID {
        try await run { store in
            guard let list = store.defaultCalendarForNewReminders() else { throw MeetingRemindersError.noDefaultList }
            let reminder = EKReminder(eventStore: store)
            reminder.title = title
            reminder.notes = notes
            reminder.calendar = list
            try store.save(reminder, commit: true)
            return Self.id(of: reminder)
        }
    }

    func setCompleted(_ id: MeetingReminderID, _ done: Bool) async throws -> MeetingReminderID {
        try await run { store in
            guard case let .found(reminder) = try Self.find(id, in: store) else { throw MeetingRemindersError.notFound }
            if reminder.isCompleted != done {
                reminder.isCompleted = done
                try store.save(reminder, commit: true)
            }
            return Self.id(of: reminder)
        }
    }

    func states(of ids: [MeetingReminderID]) async throws -> [MeetingReminderID: MeetingReminderRead] {
        try await run { store in
            var reads: [MeetingReminderID: MeetingReminderRead] = [:]
            for id in ids {
                switch try Self.find(id, in: store) {
                case let .found(reminder):
                    reads[id] = MeetingReminderRead(state: .done(reminder.isCompleted), resolved: Self.id(of: reminder))
                case .gone:
                    reads[id] = MeetingReminderRead(state: .gone, resolved: id)
                case .many:
                    reads[id] = MeetingReminderRead(state: .unknown, resolved: id)
                }
            }
            return reads
        }
    }

    /// The local ID first; the external ID finds a reminder whose local ID
    /// changed, for example after a sync of its account.
    private static func find(_ id: MeetingReminderID, in store: EKEventStore) throws -> Lookup {
        if let reminder = store.calendarItem(withIdentifier: id.local) as? EKReminder {
            return .found(reminder)
        }
        guard !store.calendars(for: .reminder).isEmpty else { throw MeetingRemindersError.notLoaded }
        guard let external = id.external else { return .gone }
        let matches = store.calendarItems(withExternalIdentifier: external).compactMap { $0 as? EKReminder }
        switch matches.count {
        case 0:
            return .gone
        case 1:
            return .found(matches[0])
        default:
            return .many
        }
    }

    private static func id(of reminder: EKReminder) -> MeetingReminderID {
        MeetingReminderID(local: reminder.calendarItemIdentifier, external: reminder.calendarItemExternalIdentifier)
    }

    private func run<T: Sendable>(_ work: @escaping @Sendable (EKEventStore) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try work(self.store) })
            }
        }
    }
}
