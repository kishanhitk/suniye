import Foundation

/// One occurrence of a calendar event. The occurrences of a series share the
/// calendar's identifier, so the start tells them apart.
struct MeetingEventID: Codable, Hashable, Sendable {
    let identifier: String
    let start: Date
}

struct MeetingAttendee: Codable, Equatable, Sendable {
    let name: String
    /// Nil when the calendar has no email address for the person.
    let email: String?
    /// The person who uses this Mac.
    let isMe: Bool
}

/// A call service that an event links to.
enum MeetingCallService: String, Codable, CaseIterable, Sendable {
    case zoom
    case googleMeet
    case teams
    case webex
    case faceTime
    case whereby
    case jitsi

    var name: String {
        switch self {
        case .zoom: return "Zoom"
        case .googleMeet: return "Google Meet"
        case .teams: return "Microsoft Teams"
        case .webex: return "Webex"
        case .faceTime: return "FaceTime"
        case .whereby: return "Whereby"
        case .jitsi: return "Jitsi"
        }
    }

    /// A link with this host, or a host that ends with "." and it, is a call
    /// of this service.
    private var hosts: [String] {
        switch self {
        case .zoom: return ["zoom.us", "zoomgov.com"]
        case .googleMeet: return ["meet.google.com"]
        case .teams: return ["teams.microsoft.com", "teams.live.com"]
        case .webex: return ["webex.com"]
        case .faceTime: return ["facetime.apple.com"]
        case .whereby: return ["whereby.com"]
        case .jitsi: return ["meet.jit.si"]
        }
    }

    /// The call apps of the service. A browser runs the call of every service.
    private var bundleIDs: [String] {
        switch self {
        case .zoom: return ["us.zoom.xos"]
        case .teams: return ["com.microsoft.teams2", "com.microsoft.teams"]
        case .webex: return ["com.cisco.webexmeetingsapp", "Cisco-Systems.Spark"]
        case .faceTime: return ["com.apple.FaceTime"]
        case .googleMeet, .whereby, .jitsi: return []
        }
    }

    static func service(of url: URL) -> MeetingCallService? {
        guard let host = url.host?.lowercased() else { return nil }
        return allCases.first { service in
            service.hosts.contains { host == $0 || host.hasSuffix("." + $0) }
        }
    }

    func runs(in app: MeetingCallApp) -> Bool {
        app.isBrowser || bundleIDs.contains(app.bundleID)
    }
}

struct MeetingCallLink: Codable, Equatable, Sendable {
    let url: URL
    let service: MeetingCallService

    /// The first link to a call service in `texts`, in their order: the
    /// event's URL, its location, its notes.
    static func find(in texts: [String]) -> MeetingCallLink? {
        guard let detector else { return nil }
        for text in texts {
            let range = NSRange(text.startIndex..., in: text)
            for match in detector.matches(in: text, range: range) {
                guard let url = match.url, url.scheme?.hasPrefix("http") == true,
                      let service = MeetingCallService.service(of: url) else { continue }
                return MeetingCallLink(url: url, service: service)
            }
        }
        return nil
    }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
}

/// A calendar event as Suniye reads it. A meeting keeps a copy of the event
/// it links to.
struct MeetingEvent: Codable, Equatable, Identifiable, Sendable {
    /// A recording links to an event that starts at most this long after it.
    static let linkLead: TimeInterval = 15 * 60
    /// The reminder shows this long before the start.
    static let reminderLead: TimeInterval = 60
    /// The reminder stays until this long after the start.
    static let reminderStay: TimeInterval = 5 * 60
    /// Coming up marks an event that starts in this time or less.
    static let soonLead: TimeInterval = 5 * 60

    let id: MeetingEventID
    /// Shared by the occurrences of a series; nil for an event that does not
    /// repeat.
    let seriesID: String?
    let calendarID: String
    let title: String
    let end: Date
    let isAllDay: Bool
    /// The user declined it, or its organizer canceled it.
    let isDeclined: Bool
    let attendees: [MeetingAttendee]
    /// A place, not a call link.
    let location: String?
    let callLink: MeetingCallLink?

    var start: Date {
        id.start
    }

    var duration: TimeInterval {
        end.timeIntervalSince(start)
    }

    /// The people other than the user.
    var others: [MeetingAttendee] {
        attendees.filter { !$0.isMe }
    }

    /// The other person of a meeting of two; nil for any other meeting.
    var otherPerson: String? {
        others.count == 1 ? others[0].name : nil
    }

    /// An event with another person or a call link gets a reminder.
    var isMeeting: Bool {
        !others.isEmpty || callLink != nil
    }

    func runs(at date: Date) -> Bool {
        start <= date && date < end
    }

    /// The event runs, or starts in `soonLead` or less.
    func isNear(_ date: Date) -> Bool {
        date < end && start.timeIntervalSince(date) <= Self.soonLead
    }

    /// The same event: one ID, or, for an event that does not repeat, one
    /// calendar item that moved to another time.
    func isSame(as other: MeetingEvent) -> Bool {
        id == other.id || (seriesID == nil && other.seriesID == nil && id.identifier == other.id.identifier)
    }

    /// A recording that starts at `date` links to the event.
    func takesRecording(startingAt date: Date) -> Bool {
        start.addingTimeInterval(-Self.linkLead) <= date && date < end
    }
}

/// A calendar of the Mac.
struct MeetingCalendarInfo: Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    /// The account: "iCloud", "Google", an Exchange server.
    let account: String
    /// sRGB components of the calendar's color.
    let red: Double
    let green: Double
    let blue: Double
}

enum MeetingCalendarAccess: Equatable, Sendable {
    case notAsked
    case granted
    /// Off in System Settings, or write only.
    case denied
}

/// Reads the calendars of the Mac.
@MainActor
protocol MeetingCalendarReading: AnyObject {
    var access: MeetingCalendarAccess { get }
    /// Called when an event or a calendar changes, here or in another app.
    var onChange: (() -> Void)? { get set }
    /// Asks macOS for full access; true when Suniye can read the events.
    func requestAccess() async -> Bool
    func calendars() async -> [MeetingCalendarInfo]
    /// The events of the calendars with `calendarIDs` that overlap
    /// `start..<end`.
    func events(from start: Date, to end: Date, in calendarIDs: [String]) async -> [MeetingEvent]
}

/// The calendar as the Meetings page, the menu bar and the reminders see it.
@MainActor
@Observable
final class MeetingAgenda {
    private(set) var access: MeetingCalendarAccess
    private(set) var calendars: [MeetingCalendarInfo] = []
    /// The time of the last refresh, for the countdowns.
    private(set) var now: Date
    /// The start of the day of `now`, for "Today" and "Yesterday". It changes
    /// only with the day, so it does not update a page on each refresh.
    private(set) var today: Date
    /// A read of the calendar ended since launch; until then `upcoming` is
    /// empty because nothing was read.
    @ObservationIgnored private(set) var hasRead = false

    /// The coordinator's settings, set on each change.
    var settings: MeetingSettings

    private var readEvents: [MeetingEvent] = []
    @ObservationIgnored private let reader: MeetingCalendarReading
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var readsAgain = false
    @ObservationIgnored private var onRefresh: (() async -> Void)?
    /// Runs with the events of each read, before the all-day and declined
    /// events go.
    @ObservationIgnored var onEventsRead: (([MeetingEvent]) -> Void)?

    init(reader: MeetingCalendarReading, now: @escaping () -> Date, settings: MeetingSettings) {
        self.reader = reader
        clock = now
        self.settings = settings
        access = reader.access
        let started = now()
        self.now = started
        today = Calendar.autoupdatingCurrent.startOfDay(for: started)
    }

    /// The user connected the calendar and macOS lets Suniye read it.
    var isConnected: Bool {
        settings.calendarConnected && access == .granted
    }

    /// `upcoming` is the calendar's answer: a read ended since launch, and
    /// it did not get zero calendars with access on, which EventKit gives
    /// while its store loads. With access off, the empty list is the answer.
    var knowsUpcoming: Bool {
        hasRead && !(isConnected && calendars.isEmpty)
    }

    /// The user connected the calendar, but access is off in System Settings.
    var isBlocked: Bool {
        settings.calendarConnected && access == .denied
    }

    /// Today's and tomorrow's events that did not end, from the chosen
    /// calendars, with no all-day or declined event. Empty while the
    /// calendar is not connected.
    var upcoming: [MeetingEvent] {
        isConnected ? readEvents : []
    }

    /// Reads the calendar now, each `interval`, and when an event or a
    /// calendar changes. `onRefresh` runs after each read, and the refresh
    /// ends after it.
    func start(every interval: Duration, onRefresh: @escaping () async -> Void) {
        self.onRefresh = onRefresh
        reader.onChange = { [weak self] in
            Task { await self?.refresh() }
        }
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                await self?.refresh()
                try? await Task.sleep(for: interval)
            }
        }
    }

    func requestAccess() async -> Bool {
        let granted = await reader.requestAccess()
        access = reader.access
        return granted
    }

    /// Today's event that runs, else today's next event, leaving out the one
    /// that `recording` links to.
    func nextToday(besides recording: MeetingEventID?) -> MeetingEvent? {
        let calendar = Calendar.autoupdatingCurrent
        return upcoming.first { $0.id != recording && calendar.isDate($0.start, inSameDayAs: now) }
    }

    /// Reads the access, the calendars and the events again. A refresh asked
    /// for during a read makes one more read after it.
    func refresh() async {
        if let reading {
            readsAgain = true
            await reading.value
            return
        }
        let task = Task {
            repeat {
                readsAgain = false
                await read()
                hasRead = true
                await onRefresh?()
            } while readsAgain
            reading = nil
        }
        reading = task
        await task.value
    }

    private func read() async {
        access = reader.access
        now = clock()
        let calendar = Calendar.autoupdatingCurrent
        let day = calendar.startOfDay(for: now)
        if day != today {
            today = day
        }
        guard isConnected else {
            calendars = []
            readEvents = []
            return
        }
        let list = await reader.calendars()
        let end = calendar.date(byAdding: .day, value: 2, to: day) ?? day.addingTimeInterval(2 * 86_400)
        let now = now
        let events = await meetings(in: list, from: now, to: end).filter { $0.end > now }
        // Both change together, so no reader sees the new calendars with
        // the events of the read before.
        calendars = list
        readEvents = events
    }

    /// The timed events of the chosen calendars that overlap `start..<end`,
    /// in the order they start; none while the calendar is not connected.
    func meetings(from start: Date, to end: Date) async -> [MeetingEvent] {
        await meetings(in: calendars, from: start, to: end)
    }

    private func meetings(in calendars: [MeetingCalendarInfo], from start: Date, to end: Date) async -> [MeetingEvent] {
        guard isConnected else { return [] }
        let hidden = Set(settings.hiddenCalendarIDs)
        let chosen = calendars.map(\.id).filter { !hidden.contains($0) }
        guard !chosen.isEmpty else { return [] }
        let events = await reader.events(from: start, to: end, in: chosen)
        onEventsRead?(events)
        return events
            .filter { !$0.isAllDay && !$0.isDeclined }
            .sorted { ($0.start, $0.title) < ($1.start, $1.title) }
    }

    /// The events that a recording from `start` to `end` overlaps, counting
    /// from 15 minutes before an event.
    func meetings(near start: Date, to end: Date) async -> [MeetingEvent] {
        await meetings(from: start, to: end.addingTimeInterval(MeetingEvent.linkLead))
            .filter { $0.start.addingTimeInterval(-MeetingEvent.linkLead) < end && start < $0.end }
    }

    func meetings(onDayOf date: Date) async -> [MeetingEvent] {
        let calendar = Calendar.autoupdatingCurrent
        let day = calendar.startOfDay(for: date)
        return await meetings(from: day, to: calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400))
    }

    /// The event that a recording that starts at `date` for `callApp` takes:
    /// one that starts in 15 minutes or less or runs. When more than one fits
    /// and there is a call app, the events whose call link the app runs win,
    /// then the meetings (other people or a call link), then the events that
    /// run. Last, the one that starts nearest to the recording wins.
    static func event(for date: Date, callApp: MeetingCallApp?, in events: [MeetingEvent]) -> MeetingEvent? {
        var candidates = events.filter { $0.takesRecording(startingAt: date) }
        if let callApp {
            candidates = preferred(candidates) { $0.callLink?.service.runs(in: callApp) == true }
            candidates = preferred(candidates, \.isMeeting)
            candidates = preferred(candidates) { $0.runs(at: date) }
        }
        return candidates.min {
            abs($0.start.timeIntervalSince(date)) < abs($1.start.timeIntervalSince(date))
        }
    }

    private static func preferred(_ events: [MeetingEvent], _ test: (MeetingEvent) -> Bool) -> [MeetingEvent] {
        let passing = events.filter(test)
        return passing.isEmpty ? events : passing
    }
}

/// Which reminders are due now, and when the next one is due. An event gets
/// a reminder from `reminderLead` before its start until `reminderStay`
/// after it, when it has other people or a call link, and got no reminder
/// yet.
struct MeetingReminderSchedule: Equatable {
    let due: [MeetingEvent]
    let wakeAt: Date?

    init(events: [MeetingEvent], reminded: Set<MeetingEventID>, now: Date) {
        let waiting = events.filter { event in
            event.isMeeting && !reminded.contains(event.id) && now < event.start.addingTimeInterval(MeetingEvent.reminderStay)
        }
        due = waiting.filter { $0.start.addingTimeInterval(-MeetingEvent.reminderLead) <= now }
        wakeAt = waiting.lazy.map { $0.start.addingTimeInterval(-MeetingEvent.reminderLead) }.first { $0 > now }
    }
}
