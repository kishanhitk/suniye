import Foundation
import os

/// Starts and stops the source of one meeting track; nothing else does.
///
/// - Core Audio can hold a start for minutes: the first start of the call
///   track waits until the user answers macOS. So each start runs on the
///   keeper's queue, and nobody waits long for it.
/// - A source that fails starts again every `retryInterval`, until it runs or
///   `stop()` is called. Only a failure that `start()` throws ends the tries.
final class MeetingSourceKeeper: @unchecked Sendable {
    static let startPatience = DispatchTimeInterval.seconds(2)
    static let retryInterval = DispatchTimeInterval.seconds(1)

    let source: MeetingAudioSource
    /// Set it before the first start. The calls come from the keeper's queue.
    var onEvent: ((MeetingAudioSourceEvent) -> Void)?

    private struct State {
        var isWanted = false
        var isStarting = false
        /// `start()` waits: a failure goes to it, and not to `onEvent`.
        var isAwaited = false
        var failure: Error?
    }

    private let queue: DispatchQueue
    private let state = OSAllocatedUnfairLock(initialState: State())
    // On `queue`.
    private var isRunning = false
    private var run = 0
    /// The next start after a failure.
    private var retry: DispatchWorkItem?

    init(source: MeetingAudioSource, track: MeetingTrack) {
        self.source = source
        queue = DispatchQueue(label: "dev.suniye.meeting.source.\(track.rawValue)", qos: .userInitiated)
        beginRun()
    }

    /// Waits for the start, at most `startPatience`. A start that takes
    /// longer counts as started, and its failure comes as an event. After a
    /// throw the keeper does not try again by itself.
    func start() throws {
        state.withLock {
            $0.isWanted = true
            $0.isAwaited = true
        }
        let start = DispatchWorkItem { [self] in open() }
        queue.async(execute: start)
        _ = start.wait(timeout: .now() + Self.startPatience)
        let failure = state.withLock { state in
            defer { state.failure = nil }
            state.isAwaited = false
            return state.failure
        }
        if let failure {
            throw failure
        }
    }

    /// Does nothing when the source runs or a retry is planned.
    func startInBackground() {
        state.withLock { $0.isWanted = true }
        queue.async { [self] in open() }
    }

    /// Returns when the source stopped and handed over its last audio. A
    /// start that Core Audio still holds stops the source when it ends.
    func stop() {
        let isStarting = state.withLock { state in
            state.isWanted = false
            return state.isStarting
        }
        guard !isStarting else { return }
        queue.sync { close() }
    }

    // MARK: - On `queue`

    private func open() {
        guard !isRunning, retry == nil, claimStart() else { return }
        do {
            try source.start()
        } catch {
            if endStart(failure: error) {
                fail(error.localizedDescription)
            }
            return
        }
        if endStart(failure: nil) {
            isRunning = true
        } else {
            stopSource()
        }
    }

    private func claimStart() -> Bool {
        state.withLock { state in
            state.isStarting = state.isWanted
            return state.isWanted
        }
    }

    /// False when `stop()` came during the start, or `start()` throws the
    /// failure.
    private func endStart(failure: Error?) -> Bool {
        state.withLock { state in
            state.isStarting = false
            if let failure, state.isWanted, state.isAwaited {
                state.failure = failure
                state.isWanted = false
            }
            return state.isWanted
        }
    }

    private func close() {
        retry?.cancel()
        retry = nil
        guard isRunning else { return }
        isRunning = false
        stopSource()
    }

    private func stopSource() {
        source.stop()
        beginRun()
    }

    /// The events of a source carry the number of its run: one that comes
    /// after the run ended counts for nothing.
    private func beginRun() {
        run += 1
        source.onEvent = { [weak self, run = self.run] event in
            self?.queue.async { self?.handle(event, of: run) }
        }
    }

    private func handle(_ event: MeetingAudioSourceEvent, of run: Int) {
        guard run == self.run, isRunning, state.withLock({ $0.isWanted }) else { return }
        switch event {
        case .inputChanged:
            onEvent?(event)
        case let .failed(message):
            isRunning = false
            beginRun()
            fail(message)
        }
    }

    private func fail(_ message: String) {
        onEvent?(.failed(message))
        let retry = DispatchWorkItem { [weak self] in
            self?.retry = nil
            self?.open()
        }
        self.retry = retry
        queue.asyncAfter(deadline: .now() + Self.retryInterval, execute: retry)
    }
}
