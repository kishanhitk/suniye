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

    /// Counts an event at `now`, and returns the id of its session.
    mutating func record(at now: Date) -> String {
        if now.timeIntervalSince(lastEventAt) > Self.gap {
            id = UUID().uuidString
            startedAt = now
            eventCount = 0
        }
        lastEventAt = now
        eventCount += 1
        return id
    }
}
