import AppKit
import EventKit

/// The calendars of the Mac through EventKit: iCloud, Google, Exchange and
/// every other account in macOS Calendar. It only reads.
@MainActor
final class EventKitMeetingCalendar: MeetingCalendarReading {
    var onChange: (() -> Void)?

    private let store = EventStore()
    private var observer: NSObjectProtocol?
    /// What the user answered in this run of the app. The status of EventKit
    /// can stay at "not determined" after that answer.
    private var answer = MeetingCalendarAccess.notAsked

    init() {
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store.store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onChange?() }
        }
    }

    var access: MeetingCalendarAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .notDetermined:
            return answer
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
            let allowed = try await store.store.requestFullAccessToEvents()
            answer = allowed ? .granted : .denied
            AppLogger.shared.log(.info, "calendar access allowed=\(allowed) status=\(EKEventStore.authorizationStatus(for: .event).rawValue)")
            return allowed
        } catch {
            AppLogger.shared.log(.error, "calendar access request failed error=\(error.localizedDescription)")
            return false
        }
    }

    func calendars() async -> [MeetingCalendarInfo] {
        await store.calendars()
    }

    func events(from start: Date, to end: Date, in calendarIDs: [String]) async -> [MeetingEvent] {
        await store.events(from: start, to: end, in: calendarIDs)
    }
}

/// The event store. Its reads run on a queue of their own: a read can take a
/// moment, and no two reads run at the same time.
private final class EventStore: @unchecked Sendable {
    let store = EKEventStore()
    private let queue = DispatchQueue(label: "dev.suniye.calendar")

    func calendars() async -> [MeetingCalendarInfo] {
        await run { store in
            store.calendars(for: .event).map { calendar in
                let color = calendar.color.usingColorSpace(.sRGB) ?? .gray
                return MeetingCalendarInfo(
                    id: calendar.calendarIdentifier,
                    title: calendar.title,
                    account: calendar.source?.title ?? "",
                    red: color.redComponent,
                    green: color.greenComponent,
                    blue: color.blueComponent
                )
            }
        }
    }

    func events(from start: Date, to end: Date, in calendarIDs: [String]) async -> [MeetingEvent] {
        await run { store in
            let calendars = calendarIDs.compactMap(store.calendar(withIdentifier:))
            guard !calendars.isEmpty else { return [] }
            let predicate = store.predicateForEvents(withStart: start, end: end, calendars: calendars)
            return store.events(matching: predicate).compactMap(Self.event)
        }
    }

    private func run<T: Sendable>(_ read: @escaping @Sendable (EKEventStore) -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: read(self.store))
            }
        }
    }

    private static func event(_ event: EKEvent) -> MeetingEvent? {
        guard let identifier = event.eventIdentifier, let start = event.startDate, let end = event.endDate else { return nil }
        let participants = (event.attendees ?? []).filter { $0.participantType == .person || $0.participantType == .unknown }
        let attendees = participants.map { participant in
            MeetingAttendee(name: name(of: participant), email: email(of: participant), isMe: participant.isCurrentUser)
        }
        let declined = participants.contains { $0.isCurrentUser && $0.participantStatus == .declined }
        let texts = [event.url?.absoluteString, event.location, event.notes].compactMap { $0 }
        return MeetingEvent(
            id: MeetingEventID(identifier: identifier, start: start),
            seriesID: event.hasRecurrenceRules ? identifier : nil,
            calendarID: event.calendar.calendarIdentifier,
            title: event.title?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "Untitled event",
            end: end,
            isAllDay: event.isAllDay,
            isDeclined: declined || event.status == .canceled,
            attendees: attendees,
            location: place(event.location),
            callLink: MeetingCallLink.find(in: texts)
        )
    }

    /// The location unless it is a link, which the call link covers.
    private static func place(_ location: String?) -> String? {
        guard let location = location?.trimmingCharacters(in: .whitespacesAndNewlines), !location.isEmpty,
              !location.contains("://") else { return nil }
        return location
    }

    /// The name, else the email address without "mailto:".
    private static func name(of participant: EKParticipant) -> String {
        if let name = participant.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        let address = participant.url.absoluteString
        return address.hasPrefix("mailto:") ? String(address.dropFirst("mailto:".count)) : address
    }

    private static func email(of participant: EKParticipant) -> String? {
        guard participant.url.scheme?.lowercased() == "mailto",
              let address = URLComponents(url: participant.url, resolvingAgainstBaseURL: false)?.path,
              MeetingMail.isAddress(address) else { return nil }
        return address
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
