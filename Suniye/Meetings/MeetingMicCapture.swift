import AudioToolbox
import CoreAudio
import Foundation

enum MeetingAudioSourceEvent: Equatable, Sendable {
    /// The microphone moved to another input; the recording goes on.
    case inputChanged(deviceName: String)
    /// The source stopped and could not start again.
    case failed(String)
}

/// The end of a switch of the microphone track to another input.
enum MeetingInputSwitch: Equatable, Sendable {
    /// The new input gave its first frame. The names are the inputs before
    /// and after.
    case switched(from: String, to: String)
    /// The input did not open or gave no frame, or the track stopped first.
    /// The input that the track had stays its choice.
    case failed
}

/// An input that the microphone track can switch to now.
struct MeetingInputCandidate: Equatable, Sendable {
    let deviceID: String
    /// The input that the track records now.
    let fromName: String
    let toName: String
}

/// One meeting track. Blocks arrive as 16 kHz mono floats on a background
/// queue. A block holds all the audio that the source had when it handed the
/// block over: the recorder places each block by the time it arrives.
protocol MeetingAudioSource: AnyObject {
    var onSamples: (([Float]) -> Void)? { get set }
    var onEvent: ((MeetingAudioSourceEvent) -> Void)? { get set }
    func start() throws
    func stop()
    /// Answers `deviceID` when the track can switch to it now: the device is
    /// connected, is not the input that records, and did not fail a switch.
    /// Nothing opens.
    func candidate(_ deviceID: String, completion: @escaping @Sendable (MeetingInputCandidate?) -> Void)
    /// Moves the track to `choice` (nil: the automatic input choice) and
    /// answers when the new input gave its first frame, or failed.
    func useInput(_ choice: String?, completion: @escaping @Sendable (MeetingInputSwitch) -> Void)
}

extension MeetingAudioSource {
    func candidate(_ deviceID: String, completion: @escaping @Sendable (MeetingInputCandidate?) -> Void) {
        completion(nil)
    }

    func useInput(_ choice: String?, completion: @escaping @Sendable (MeetingInputSwitch) -> Void) {
        completion(.failed)
    }
}

/// The meeting's microphone track. It opens the same `MicrophoneStream` and
/// device choice as dictation's `AudioCaptureService`. Unlike a dictation, a
/// meeting outlives a device change: it reopens the input that the device
/// choice picks, with the microphone that the user picked when the meeting
/// started, or the one that `useInput` moved it to.
///
/// A switch owns the stream until the new input gives its first frame: the
/// other reopen paths wait, and a device change fails the switch. A failed
/// switch closes the new stream unread and opens the old choice again. A
/// stop ends a switch as failed and keeps the old choice.
final class MeetingMicCapture: MeetingAudioSource, @unchecked Sendable {
    @Locked var onSamples: (([Float]) -> Void)?
    @Locked var onEvent: ((MeetingAudioSourceEvent) -> Void)?

    /// An engine reports a harmless configuration change right after it
    /// starts; changes this soon after an open are not reopened.
    static let settleTime: TimeInterval = 2
    /// This many reopens with no sound between them end the track.
    static let maximumReopens = 20
    /// A closed lid with an external display gives exact zeros with no Core
    /// Audio event. After this long, the capture checks the device choice
    /// again, which skips a built-in mic that the lid switched off.
    static let digitalSilenceLimit: TimeInterval = 10
    /// A microphone gives frames also in silence. After a change of its
    /// sample rate or a restart of the audio service it can give none, with
    /// no notice: after this long, the capture opens it again.
    static let stallLimit: TimeInterval = 1

    private let queue = DispatchQueue(label: "dev.suniye.meeting.microphone", qos: .userInitiated)
    private let queueKey = DispatchSpecificKey<Void>()
    private let hardwareCatalog: AudioCaptureHardwareCatalogProtocol
    private let deviceMonitor: AudioDeviceMonitorProtocol
    private let driverFactory: AudioCaptureDriverFactoryProtocol
    private var preferredInputDeviceID: String?
    private let firstFrameDeadline: DispatchTimeInterval
    private let uptime: () -> TimeInterval

    private var running = false
    private var stream: MicrophoneStream?
    private var resampler: MeetingResampler?
    private var resample = MeetingRecordingResample(track: "microphone")
    /// The audio of the drain that runs now, handed on as one block when it ends.
    private var drained: [Float] = []
    private var openedAt: TimeInterval = 0
    /// Nil until the open stream gives its first frame.
    private var lastFrameAt: TimeInterval?
    private var reopensWithoutSound = 0
    private var digitalSilenceSince: TimeInterval?
    /// The input of the last stream that gave a frame, kept across a pause.
    private var confirmedRoute: AudioDeviceRoute?
    private var awaitsFirstFrame = false
    private var pendingSwitch: PendingSwitch?
    /// The pending switch's stream gave frames from another input: none of
    /// them reach the track.
    private var rejectsFrames = false
    private var failedDeviceIDs: Set<String> = []

    private struct PendingSwitch {
        let choice: String?
        let fromName: String
        let completion: @Sendable (MeetingInputSwitch) -> Void
    }

    init(
        hardwareCatalog: AudioCaptureHardwareCatalogProtocol = CoreAudioCaptureHardwareCatalog(),
        deviceMonitor: AudioDeviceMonitorProtocol = CoreAudioDeviceMonitor(),
        driverFactory: AudioCaptureDriverFactoryProtocol = DefaultAudioCaptureDriverFactory(),
        firstFrameDeadline: DispatchTimeInterval = .milliseconds(1_500),
        uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        preferredInputDeviceID: String? = nil
    ) {
        self.hardwareCatalog = hardwareCatalog
        self.deviceMonitor = deviceMonitor
        self.driverFactory = driverFactory
        self.firstFrameDeadline = firstFrameDeadline
        self.uptime = uptime
        self.preferredInputDeviceID = preferredInputDeviceID
        queue.setSpecific(key: queueKey, value: ())
    }

    deinit {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            closeInput()
        } else {
            queue.sync { closeInput() }
        }
    }

    func start() throws {
        try queue.sync {
            guard !running else { return }
            reopensWithoutSound = 0
            resample = MeetingRecordingResample(track: "microphone")
            try openInput()
            running = true
            deviceMonitor.onChange = { [weak self] reason in
                self?.queue.async { self?.handleDeviceChange(reason) }
            }
            deviceMonitor.start()
        }
    }

    func stop() {
        queue.sync {
            guard running else { return }
            running = false
            deviceMonitor.stop()
            deviceMonitor.onChange = nil
            if let pending = takePendingSwitch() {
                closeInput()
                pending.completion(.failed)
                return
            }
            stream?.drain()
            if let resampler {
                let tail = resample.samples { try resampler.flush() }
                if !tail.isEmpty {
                    onSamples?(tail)
                }
            }
            closeInput()
        }
    }

    func candidate(_ deviceID: String, completion: @escaping @Sendable (MeetingInputCandidate?) -> Void) {
        queue.async { [self] in
            guard let current = settledRoute(), deviceID != current.effectiveInputDeviceID, !failedDeviceIDs.contains(deviceID),
                  let route = try? hardwareCatalog.resolveDeviceRoute(preferredInputDeviceID: deviceID).route,
                  route.effectiveInputDeviceID == deviceID else {
                completion(nil)
                return
            }
            completion(MeetingInputCandidate(deviceID: deviceID, fromName: current.effectiveInputName, toName: route.effectiveInputName))
        }
    }

    func useInput(_ choice: String?, completion: @escaping @Sendable (MeetingInputSwitch) -> Void) {
        queue.async { [self] in
            guard let current = settledRoute() else {
                completion(.failed)
                return
            }
            guard let route = try? hardwareCatalog.resolveDeviceRoute(preferredInputDeviceID: choice).route,
                  choice == nil || route.effectiveInputDeviceID == choice else {
                completion(.failed)
                return
            }
            if route.effectiveInputDeviceID == current.effectiveInputDeviceID {
                preferredInputDeviceID = choice
                completion(.switched(from: current.effectiveInputName, to: current.effectiveInputName))
                return
            }
            stream?.drain()
            closeInput()
            pendingSwitch = PendingSwitch(choice: choice, fromName: current.effectiveInputName, completion: completion)
            do {
                try openInput(choice: choice)
                AppLogger.shared.log(.info, "meeting microphone switch started")
            } catch {
                AppLogger.shared.log(.error, "meeting microphone switch could not open error=\(error.localizedDescription)")
                failPendingSwitch()
            }
        }
    }

    // MARK: - Input lifecycle (on `queue`)

    private func openInput() throws {
        try openInput(choice: preferredInputDeviceID)
    }

    /// Opens the input that `choice` picks. The stream's fallback picks with
    /// the same choice, also when the track's choice changes later.
    private func openInput(choice: String?) throws {
        let resolution = try hardwareCatalog.resolveDeviceRoute(preferredInputDeviceID: choice)
        let stream = try MicrophoneStream(
            queue: queue,
            driverFactory: driverFactory,
            resolution: resolution,
            echoCancellationEnabled: false,
            firstFrameDeadline: firstFrameDeadline,
            resolveFallbackDevice: { [hardwareCatalog] in
                try hardwareCatalog.resolveDeviceRoute(preferredInputDeviceID: choice)
            }
        )
        stream.delegate = self
        self.stream = stream
        do {
            try stream.start()
        } catch {
            self.stream = nil
            throw error
        }
        stream.watchForFirstFrame()
    }

    private func closeInput() {
        stream?.stop()
        stream = nil
        resampler = nil
        rejectsFrames = false
        lastFrameAt = nil
    }

    /// The input that records now, when no switch runs and the stream gave
    /// its first frame.
    private func settledRoute() -> AudioDeviceRoute? {
        guard running, pendingSwitch == nil, !awaitsFirstFrame else { return nil }
        return confirmedRoute
    }

    private func takePendingSwitch() -> PendingSwitch? {
        defer { pendingSwitch = nil }
        return pendingSwitch
    }

    /// Closes the switch's stream unread and opens the old choice again. A
    /// failure to open the old choice ends the track.
    private func failPendingSwitch() {
        guard let pending = takePendingSwitch() else { return }
        if let choice = pending.choice {
            failedDeviceIDs.insert(choice)
        }
        closeInput()
        do {
            try openInput()
            AppLogger.shared.log(.info, "meeting microphone switch failed; the old input reopened")
            pending.completion(.failed)
        } catch {
            AppLogger.shared.log(.error, "meeting microphone switch failed and the old input could not reopen error=\(error.localizedDescription)")
            pending.completion(.failed)
            fail(error.localizedDescription)
        }
    }

    /// The first frame of a stream: it ends a pending switch, or tells of an
    /// input that the device choice moved to.
    private func confirm(_ route: AudioDeviceRoute) -> Bool {
        let previous = confirmedRoute
        if let pending = pendingSwitch {
            guard pending.choice == nil || route.effectiveInputDeviceID == pending.choice else {
                AppLogger.shared.log(.warning, "meeting microphone switch opened another input")
                rejectsFrames = true
                queue.async { [weak self] in self?.failPendingSwitch() }
                return false
            }
            pendingSwitch = nil
            preferredInputDeviceID = pending.choice
            confirmedRoute = route
            AppLogger.shared.log(.info, "meeting microphone switched input=\(route.inputTransport.rawValue)")
            pending.completion(.switched(from: pending.fromName, to: route.effectiveInputName))
            return true
        }
        confirmedRoute = route
        if let previous, previous.effectiveInputDeviceID != route.effectiveInputDeviceID {
            onEvent?(.inputChanged(deviceName: route.effectiveInputName))
        }
        return true
    }

    private func reopen(reason: String) {
        guard running else { return }
        reopensWithoutSound += 1
        guard reopensWithoutSound <= Self.maximumReopens else {
            fail("The microphone kept failing (\(reason)).")
            return
        }
        stream?.drain()
        closeInput()
        do {
            try openInput()
            AppLogger.shared.log(.info, "meeting microphone reopened reason=\(reason)")
        } catch {
            AppLogger.shared.log(.error, "meeting microphone could not reopen reason=\(reason) error=\(error.localizedDescription)")
            fail(error.localizedDescription)
        }
    }

    private func fail(_ message: String) {
        running = false
        deviceMonitor.stop()
        deviceMonitor.onChange = nil
        closeInput()
        onEvent?(.failed(message))
    }

    private func handleDeviceChange(_ reason: AudioDeviceChangeReason) {
        if let pendingSwitch {
            switch reason {
            case .defaultOutput, .inputMuted, .processorOverload:
                return
            case .devices where picksTheOpenInput(pendingSwitch.choice):
                return
            default:
                AppLogger.shared.log(.warning, "meeting microphone switch ended by a device change reason=\(reason.rawValue)")
                failPendingSwitch()
                return
            }
        }
        switch reason {
        case .selectedDeviceFormat, .serviceRestarted, .ioStoppedAbnormally:
            guard running else { return }
            reopen(reason: reason.rawValue)
        case .defaultInput, .devices, .selectedDeviceAlive, .selectedDeviceChanged:
            reopenIfTheDeviceChoiceChanged(reason: reason.rawValue)
        case .defaultOutput, .inputMuted, .processorOverload:
            return
        }
    }

    private func reopenIfTheDeviceChoiceChanged(reason: String) {
        guard running, pendingSwitch == nil, !picksTheOpenInput(preferredInputDeviceID) else { return }
        reopen(reason: reason)
    }

    private func picksTheOpenInput(_ choice: String?) -> Bool {
        let picked = try? hardwareCatalog.resolveDeviceRoute(preferredInputDeviceID: choice)
        return picked?.route.effectiveInputDeviceID == stream?.deviceRoute.effectiveInputDeviceID
    }

    private func noteDigitalSilence(_ isZero: Bool) {
        guard isZero else {
            digitalSilenceSince = nil
            return
        }
        let now = uptime()
        guard let since = digitalSilenceSince else {
            digitalSilenceSince = now
            return
        }
        if now - since >= Self.digitalSilenceLimit {
            digitalSilenceSince = nil
            // Later on the queue: a reopen closes the ring that the drain loop
            // reads now.
            queue.async { [weak self] in self?.reopenIfTheDeviceChoiceChanged(reason: "digital silence") }
        }
    }

    private func reopenIfStalled(_ stream: MicrophoneStream) {
        guard running, let lastFrameAt, uptime() - lastFrameAt >= Self.stallLimit else { return }
        self.lastFrameAt = nil
        // Later on the queue: a reopen closes the stream that drains now.
        queue.async { [weak self] in
            guard let self, stream === self.stream else { return }
            reopen(reason: "no audio")
        }
    }
}

extension MeetingMicCapture: MicrophoneStreamDelegate {
    func microphoneStream(_ stream: MicrophoneStream, didRead samples: UnsafeBufferPointer<Float>) -> Bool {
        guard stream === self.stream, let resampler, !rejectsFrames else { return false }
        if awaitsFirstFrame {
            awaitsFirstFrame = false
            guard confirm(stream.deviceRoute) else { return false }
        }
        lastFrameAt = uptime()
        let isZero = samples.allSatisfy { $0 == 0 }
        if !isZero {
            reopensWithoutSound = 0
        }
        noteDigitalSilence(isZero)
        drained += resample.samples { try resampler.process(samples) }
        return true
    }

    func microphoneStreamDidDrain(_ stream: MicrophoneStream) {
        reopenIfStalled(stream)
        guard !drained.isEmpty else { return }
        let block = drained
        drained = []
        onSamples?(block)
    }

    func microphoneStream(_ stream: MicrophoneStream, willFallBack cause: MicrophoneStream.FallbackCause) {
        switch cause {
        case let .startFailed(error):
            AppLogger.shared.log(.warning, "meeting microphone primary backend failed; trying the standard engine error=\(error.localizedDescription)")
        case .noFirstFrame:
            AppLogger.shared.log(.warning, "meeting microphone delivered no first frame; trying the standard engine")
        }
    }

    func microphoneStream(
        _ stream: MicrophoneStream,
        didStart plan: AudioCapturePlan,
        format: AudioCaptureFormat,
        fallback cause: MicrophoneStream.FallbackCause?
    ) throws {
        resampler = try MeetingResampler(inputSampleRate: format.sampleRate)
        openedAt = uptime()
        awaitsFirstFrame = true
        digitalSilenceSince = nil
        deviceMonitor.watch(deviceID: stream.inputDeviceID)
        AppLogger.shared.log(.info, "meeting microphone open input=\(stream.deviceRoute.inputTransport.rawValue) rate=\(format.sampleRate) backend=\(plan.backend.rawValue)")
    }

    func microphoneStreamConfigurationChanged(_ stream: MicrophoneStream) {
        guard stream === self.stream, running, uptime() - openedAt >= Self.settleTime else { return }
        guard pendingSwitch == nil else {
            failPendingSwitch()
            return
        }
        reopen(reason: "configuration change")
    }

    func microphoneStream(_ stream: MicrophoneStream, deliveredNoAudio standardEngineError: Error?) {
        guard stream === self.stream, running else { return }
        guard pendingSwitch == nil else {
            AppLogger.shared.log(.warning, "meeting microphone switch delivered no audio")
            failPendingSwitch()
            return
        }
        guard let standardEngineError else {
            AppLogger.shared.log(.error, "meeting microphone delivered no audio on the standard engine")
            fail("The microphone delivered no audio.")
            return
        }
        fail(standardEngineError.localizedDescription)
    }
}
