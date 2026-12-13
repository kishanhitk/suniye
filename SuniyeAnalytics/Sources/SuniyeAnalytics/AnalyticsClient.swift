import Foundation

/// The production `Analytics` implementation: stamps identity/timestamps,
/// manages sessions, buffers to the durable queue, and uploads in batches with
/// the conservative retry policy. Safe to call `track` from any thread.
public final class AnalyticsClient: Analytics, @unchecked Sendable {
    private enum Limits {
        static let flushThreshold = 25
        /// Max events per upload request (also stays under AE's 250/invocation).
        static let maxBatchSize = 25
        static let flushInterval: TimeInterval = 60
    }

    private let identity: AnalyticsIdentity
    private let store: AnalyticsSettingsStore
    private let queue: EventQueue
    private let uploader: AnalyticsUploader
    /// The events of another process of the app, which go out with this client's events.
    private let spool: AnalyticsSpool?
    /// Runs queue persistence (disk I/O) off the caller thread. `track` is called
    /// from the main actor during dictation, so the fsync'd append must not block
    /// it. Serial → FIFO event order.
    private static let persistQueue = DispatchQueue(
        label: "dev.suniye.analytics.persist", qos: .utility
    )

    private let lock = NSLock()
    private var enabled: Bool
    private var directive: KillSwitchDirective?
    private var session = AnalyticsSession(now: Date())
    private var uploadFailures = 0
    private var isFlushing = false
    private var timerTask: Task<Void, Never>?

    public init(
        identity: AnalyticsIdentity,
        store: AnalyticsSettingsStore,
        queue: EventQueue,
        uploader: AnalyticsUploader,
        spool: AnalyticsSpool? = nil
    ) {
        self.identity = identity
        self.store = store
        self.queue = queue
        self.uploader = uploader
        self.spool = spool

        let settings = store.loadOrCreate()
        self.enabled = settings.enabled
        self.directive = store.loadDirective()
    }

    // MARK: - Analytics

    public func track(_ event: AnalyticsEvent) {
        lock.lock()
        guard emittingLocked() else { lock.unlock(); return }
        if let rate = directive?.sampleRate, Double.random(in: 0..<1) >= rate {
            lock.unlock(); return
        }

        let current = Date()
        let sessionID = session.record(at: current)
        let encoded = EncodedEvent(
            event: event,
            eventID: UUID().uuidString,
            eventTS: Int64(current.timeIntervalSince1970 * 1000),
            sessionID: sessionID
        )
        lock.unlock()

        // The append fsyncs, and `track` runs on the main actor during dictation.
        Self.persistQueue.async { [self] in
            queue.append(encoded, now: current)
            if queue.count >= Limits.flushThreshold {
                Task { await self.send() }
            }
        }
    }

    public func setEnabled(_ enabled: Bool) {
        lock.lock()
        self.enabled = enabled
        lock.unlock()
        store.setEnabled(enabled)
        if !enabled {
            // Route through `persist` so the drop happens-after any queued
            // appends (FIFO) — an opt-out clears events still in flight too.
            Self.persistQueue.async { [self] in
                queue.removeAll()
                _ = spool?.takeAll()
            }
        }
    }

    /// Takes the spool first. Call it only while the process is in front or holds background time:
    /// the take locks a file in a shared container, and iOS ends a suspended process that holds
    /// that lock.
    public func flush() async {
        await collectSpool()
        await send()
    }

    private func send() async {
        guard beginFlush() else { return }
        defer { endFlush() }

        while true {
            let events = queue.peek(max: Limits.maxBatchSize, now: Date())
            if events.isEmpty { break }

            let outcome = await uploader.upload(makeBatch(events))
            switch outcome {
            case let .accepted(directive):
                queue.removeOldest(events.count)
                if let directive { apply(directive) }
                continue
            case .rejected, .ambiguous:
                queue.removeOldest(events.count)   // drop poison / avoid double-count
                bumpFailures()
                return
            case .retry:
                bumpFailures()
                return
            }
        }
    }

    // MARK: - Lifecycle

    public func start() {
        stop()
        timerTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let interval = Limits.flushInterval
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                if Task.isCancelled { break }
                self.emitHealthIfNeeded()
                await self.send()
            }
        }
    }

    public func stop() {
        timerTask?.cancel()
        timerTask = nil
    }

    /// Persists `session_end` at once and does not flush; safe at termination.
    public func recordSessionEnd(cleanExit: Bool) {
        let (duration, eventCount) = sessionSummary()
        track(.sessionEnd(durationMs: duration, eventCount: eventCount, cleanExit: cleanExit))
    }

    public func endSession(cleanExit: Bool) async {
        recordSessionEnd(cleanExit: cleanExit)
        await flush()
    }

    public var installID: String { identity.installID }

    // MARK: - Internals

    private func emittingLocked() -> Bool {
        enabled && !identity.isDebug && !(directive?.disabled ?? false)
    }

    /// Acquires the flush slot (no-op if disabled or already flushing).
    /// Synchronous so the lock is never held across an `await`.
    private func beginFlush() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard emittingLocked(), !isFlushing else { return false }
        isFlushing = true
        return true
    }

    private func endFlush() {
        lock.lock(); isFlushing = false; lock.unlock()
    }

    private func sessionSummary() -> (durationMs: Int, eventCount: Int) {
        lock.lock(); defer { lock.unlock() }
        return (Int(Date().timeIntervalSince(session.startedAt) * 1000), session.eventCount)
    }

    /// Moves the spool's events into the queue, or drops them when nothing may go out. Runs on
    /// `persistQueue`, so that an opt-out's drop of the queue cannot come between the check and
    /// the move.
    private func collectSpool() async {
        guard let spool else { return }
        await withCheckedContinuation { continuation in
            Self.persistQueue.async { [self] in
                let events = spool.takeAll()
                lock.lock()
                let emitting = emittingLocked()
                lock.unlock()
                if emitting {
                    queue.append(contentsOf: events)
                }
                continuation.resume()
            }
        }
    }

    private func makeBatch(_ events: [EncodedEvent]) -> AnalyticsBatch {
        AnalyticsBatch(
            schemaVersion: analyticsSchemaVersion,
            installID: identity.installID,
            appVersion: identity.appVersion,
            build: identity.build,
            channel: identity.channel,
            isDebug: identity.isDebug,
            sentAt: Int64(Date().timeIntervalSince1970 * 1000),
            device: identity.device?.batchProps,
            events: events
        )
    }

    private func apply(_ directive: KillSwitchDirective) {
        lock.lock()
        self.directive = directive
        lock.unlock()
        store.saveDirective(directive)
    }

    private func bumpFailures() {
        lock.lock(); uploadFailures += 1; lock.unlock()
    }

    private func emitHealthIfNeeded() {
        let evicted = queue.takeEvictedCounts()
        lock.lock()
        let failures = uploadFailures
        uploadFailures = 0
        let depth = queue.count
        lock.unlock()
        guard evicted.ttl > 0 || evicted.size > 0 || failures > 0 else { return }
        track(.analyticsHealth(
            queueDepth: depth,
            uploadFailures: failures,
            evictedByTTL: evicted.ttl,
            evictedBySize: evicted.size
        ))
    }
}
