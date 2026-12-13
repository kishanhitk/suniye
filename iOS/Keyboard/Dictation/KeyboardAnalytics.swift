import SuniyeAnalytics

extension SpoolingAnalytics {
    /// One for the keyboard process, so that its dictations share a session. Nil when the build has
    /// no App Group.
    static let shared: SpoolingAnalytics? = {
        guard let spool = AnalyticsStorage.spool, let store = AnalyticsStorage.store else { return nil }
        return SpoolingAnalytics(spool: spool, store: store, isDebug: AnalyticsStorage.isDebug)
    }()
}
