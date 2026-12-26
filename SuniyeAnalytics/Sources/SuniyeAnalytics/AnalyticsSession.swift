import Foundation

/// The session of an event: a new one starts after five minutes without an event.
struct AnalyticsSession {
    static let gap: TimeInterval = 5 * 60

    private(set) var id = UUID().uuidString
    private(set) var startedAt: Date
    private(set) var eventCount = 0
    private var lastEventAt: Date

    init(now: Date) {
        startedAt = now
        lastEventAt = now
    }

    /// Counts the event at `now`, and returns it with a new event ID, its time and its session.
    mutating func stamp(_ event: AnalyticsEvent, at now: Date) -> EncodedEvent {
        if now.timeIntervalSince(lastEventAt) > Self.gap {
            id = UUID().uuidString
            startedAt = now
            eventCount = 0
        }
        lastEventAt = now
        eventCount += 1
        return EncodedEvent(
            event: event,
            eventID: UUID().uuidString,
            eventTS: Int64(now.timeIntervalSince1970 * 1000),
            sessionID: id
        )
    }
}
