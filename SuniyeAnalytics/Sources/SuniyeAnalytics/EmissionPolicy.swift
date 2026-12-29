import Foundation

/// When events may be recorded and sent. The app's client and an extension's spool both follow it.
struct EmissionPolicy {
    let enabled: Bool
    let isDebug: Bool
    let directive: KillSwitchDirective?

    /// Sharing is on, the build is not a debug build, and the server did not stop analytics.
    var emits: Bool {
        enabled && !isDebug && !(directive?.disabled ?? false)
    }

    /// `emits`, and the event falls inside the server's sample rate. Each call samples again.
    func recordsEvent() -> Bool {
        guard emits else { return false }
        guard let rate = directive?.sampleRate else { return true }
        return Double.random(in: 0 ..< 1) < rate
    }
}
