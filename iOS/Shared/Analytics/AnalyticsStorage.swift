import Foundation
import SuniyeAnalytics

/// The analytics settings and the spool that the app and the keyboard share. The keyboard records
/// its events in the spool, and the app sends them with its own.
nonisolated enum AnalyticsStorage {
    /// Nil when the build has no App Group.
    static var store: AnalyticsSettingsStore? {
        AppGroup.defaults.map { AnalyticsSettingsStore(userDefaults: $0) }
    }

    /// Nil when the build has no App Group.
    static var spool: AnalyticsSpool? {
        AppGroup.container.map {
            AnalyticsSpool(fileURL: $0.appending(path: "Library/Application Support/Analytics/spool.jsonl"))
        }
    }

    /// A debug build sends nothing.
    static var isDebug: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }
}
