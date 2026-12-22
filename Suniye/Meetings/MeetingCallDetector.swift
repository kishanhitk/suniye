import Foundation

/// Reads which call apps and browsers hold the microphone.
@MainActor
protocol MicrophoneUserReading: AnyObject {
    /// True while any input device runs, for any process.
    var anyInputRunning: Bool { get }
    /// Called when an input device starts or stops running.
    var onInputActivityChanged: (() -> Void)? { get set }
    func startListening()
    func stopListening()
    func read() -> [MicrophoneUser]
    /// True when a window title of the browser names a call service.
    func showsMeeting(_ browser: MeetingCallApp) -> Bool
    /// The UIDs of the input devices that the app's processes record from
    /// now. Nil when a read fails, no process of the app records, a process
    /// that records reports no device, or a process that cannot be
    /// identified may record.
    func inputDevices(of app: MeetingCallApp) -> [String]?
}

/// Runs `MeetingCallWatch` on reads of the apps that hold the microphone.
///
/// It reads nothing while no input device runs and no app holds the
/// microphone, and nothing during a Suniye dictation. It reads when an input
/// device starts or stops, every `timingReadInterval` while an app's use of
/// the microphone waits for its delay or a call waits to start again, and
/// every `readInterval` otherwise.
@MainActor
final class MeetingCallDetector {
    static let timingReadInterval: Duration = .seconds(1)
    static let readInterval: Duration = .seconds(5)

    var onEvent: ((MeetingCallWatch.Event) -> Void)?

    private let reader: MicrophoneUserReading
    private let uptime: () -> TimeInterval
    private var watch = MeetingCallWatch()
    private var loop: Task<Void, Never>?
    private var isRunning = false
    private var isDictating = false
    /// From a sleep to the unlock after the wake, nothing reads: a call must
    /// not start a recording or a card on the lock screen.
    private(set) var isAsleep = false

    init(reader: MicrophoneUserReading, uptime: @escaping () -> TimeInterval) {
        self.reader = reader
        self.uptime = uptime
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        reader.onInputActivityChanged = { [weak self] in self?.readIfNeeded() }
        reader.startListening()
        readIfNeeded()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        reader.stopListening()
        reader.onInputActivityChanged = nil
        stopLoop()
        watch.forgetHolders()
    }

    func recordingStarted(call: MeetingCallApp?, service: MeetingCallService?) {
        send(watch.recordingStarted(call: call, service: service, at: uptime()))
    }

    func recordingStopped(keepsCallForWake: Bool = false) {
        watch.recordingStopped(keepsCallForWake: keepsCallForWake)
    }

    /// `offered` is the call of the offer that the sleep closed.
    func systemWillSleep(offered: MeetingCallApp?) {
        isAsleep = true
        watch.systemWillSleep(offered: offered)
        stopLoop()
    }

    /// Reads again. The call that a sleep stopped the recording of starts
    /// again.
    func systemDidWake() {
        isAsleep = false
        watch.systemDidWake()
        readIfNeeded()
    }

    /// After a recording stopped: the call that waited for the stop. While
    /// asleep, it starts at the first read after the unlock.
    func sendWaitingCall() {
        let events = watch.waitingCallStarted()
        guard isAsleep else {
            send(events)
            return
        }
        for case let .callStarted(app, _) in events {
            watch.postponeCall(app)
        }
    }

    func keepRecording() {
        send(watch.keepRecording(at: uptime()))
    }

    /// The call that the recording follows while it goes on.
    var followedCall: MeetingCallApp? {
        watch.followedCall
    }

    func inputDevices(of app: MeetingCallApp) -> [String]? {
        reader.inputDevices(of: app)
    }

    func postponeCall(_ app: MeetingCallApp) {
        watch.postponeCall(app)
    }

    func followWaitingCall(_ app: MeetingCallApp) {
        send(watch.followWaitingCall(app, at: uptime()))
    }

    /// Reads now, as a timed read does: true when `app` holds the microphone
    /// in a confirmed call that did not let go since its delay ended. During
    /// a dictation it answers from the last read, and from a sleep to the
    /// unlock it answers false.
    func holdsConfirmedCall(_ app: MeetingCallApp) -> Bool {
        guard !isAsleep else { return false }
        if !isDictating {
            read()
        }
        return watch.holdsConfirmedCall(app.bundleID)
    }

    /// A dictation's capture can hide a call app that takes the microphone
    /// while it records, so the detector reads again when it ends.
    func dictationChanged(active: Bool) {
        isDictating = active
        readIfNeeded()
    }

    private var shouldRead: Bool {
        isRunning && !isDictating && !isAsleep && (reader.anyInputRunning || watch.isWatching)
    }

    private var interval: Duration {
        watch.isTiming ? Self.timingReadInterval : Self.readInterval
    }

    /// Reads now, and starts the reads that follow again from now.
    private func readIfNeeded() {
        stopLoop()
        guard shouldRead else { return }
        read()
        loop = Task { [weak self] in
            while let interval = self?.interval {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                guard self.shouldRead else {
                    self.loop = nil
                    return
                }
                self.read()
            }
        }
    }

    private func stopLoop() {
        loop?.cancel()
        loop = nil
    }

    private func read() {
        send(watch.update(reader.read(), at: uptime(), showsMeeting: reader.showsMeeting))
    }

    private func send(_ events: [MeetingCallWatch.Event]) {
        for event in events {
            onEvent?(event)
        }
    }
}
