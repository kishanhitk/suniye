import Foundation
import SuniyeAnalytics

extension SpoolingAnalytics {
    /// One for the keyboard process, so that its dictations share a session. Nil when the build has
    /// no App Group.
    static let shared: SpoolingAnalytics? = {
        guard let spool = AnalyticsStorage.spool, let store = AnalyticsStorage.store else { return nil }
        return SpoolingAnalytics(spool: spool, store: store, isDebug: AnalyticsStorage.isDebug, write: writeBeforeSuspension)
    }()
}

/// Runs a spool write in an expiring activity. The keyboard records its last events as iOS
/// suspends it, and iOS ends a suspended process that holds a lock on a file in a shared container.
private nonisolated func writeBeforeSuspension(_ write: @escaping @Sendable () -> Void) {
    let activity = ExpiringWrite()
    ProcessInfo.processInfo.performExpiringActivity(withReason: "Record an analytics event") { expired in
        activity.run(expired: expired, write)
    }
}

/// One write in an expiring activity. Before iOS suspends the process, it calls the activity's
/// block again with `expired` true. That call waits for a write that runs, and stops a write that
/// has not started.
private nonisolated final class ExpiringWrite: @unchecked Sendable {
    private let lock = NSLock()
    private var expired = false

    func run(expired: Bool, _ write: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        if expired {
            self.expired = true
        } else if !self.expired {
            write()
        }
    }
}
