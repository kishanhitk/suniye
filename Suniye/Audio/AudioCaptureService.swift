import AudioToolbox
import CoreAudio
import Foundation
import QuartzCore

enum AudioCaptureServiceError: LocalizedError, Equatable {
    case noInputDevice
    case builtInMicrophoneOff
    case invalidInputFormat
    case failedToSelectInput(Int32)
    case ringBufferUnavailable
    case operationFailed(String, Int32)

    var errorDescription: String? {
        switch self {
        case .noInputDevice:
            return "No microphone is available."
        case .builtInMicrophoneOff:
            return "The built-in microphone is off while the lid is closed."
        case .invalidInputFormat:
            return "The selected microphone has an invalid audio format."
        case let .failedToSelectInput(status):
            return "Could not select the microphone (Core Audio \(status))."
        case .ringBufferUnavailable:
            return "Could not prepare the audio buffer."
        case let .operationFailed(operation, status):
            return "\(operation) failed (Core Audio \(status))."
        }
    }
}

protocol AudioCaptureServiceProtocol: AnyObject {
    var onEvent: ((AudioCaptureEvent) -> Void)? { get set }

    func startCapture(
        sessionID: UUID,
        preferredInputDeviceID: String?,
        echoCancellationEnabled: Bool
    ) async throws -> AudioCaptureSession
    func stopCapture(sessionID: UUID, keepsReleaseTail: Bool) async -> CapturedAudio
    func snapshotSamples(sessionID: UUID, maxDurationSeconds: Double) async -> AudioSampleSnapshot?
    /// The samples recorded from `offset` on, at the capture's rate. Nil when
    /// the capture is not running.
    func samples(sessionID: UUID, from offset: Int) async -> AudioSampleSnapshot?
    func cancelCapture(sessionID: UUID, reason: AudioCaptureInterruption?) async
    func availableInputDevices() -> [AudioInputDevice]
    func routeSnapshot(preferredInputDeviceID: String?, echoCancellationEnabled: Bool) throws -> AudioRouteSnapshot
    func handleSystemSleep() async
    func handleSystemWake()
}

final class AudioCaptureService: AudioCaptureServiceProtocol, @unchecked Sendable {
    @Locked var onEvent: ((AudioCaptureEvent) -> Void)?

    private final class ActiveCapture {
        let id: UUID
        let stream: MicrophoneStream
        var route: AudioRouteSnapshot
        var samples: [Float] = []
        var interruption: AudioCaptureInterruption?
        var restartCount = 0
        /// Off while `startCapture` runs: its result carries the route.
        var reportsRouteChanges = false
        var lastLoudnessEmissionTime: CFTimeInterval = 0
        var loudnessSum: Double = 0
        var loudnessSquares: Double = 0
        var loudnessCount = 0
        var pendingStop: CheckedContinuation<CapturedAudio, Never>?

        init(id: UUID, stream: MicrophoneStream) {
            self.id = id
            self.stream = stream
            route = stream.plan.snapshot()
        }
    }

    private let controlQueue = DispatchQueue(label: "dev.suniye.audio.capture", qos: .userInitiated)
    private let controlQueueKey = DispatchSpecificKey<Void>()
    private let deviceMonitor: AudioDeviceMonitorProtocol
    private let hardwareCatalog: AudioCaptureHardwareCatalogProtocol
    private let driverFactory: AudioCaptureDriverFactoryProtocol
    private let maximumDurationSeconds: Double = 10 * 60
    private let firstFrameDeadline = DispatchTimeInterval.milliseconds(1_500)
    private let maximumRestarts = 2

    private var activeCapture: ActiveCapture?

    static let releaseTail: DispatchTimeInterval = .milliseconds(200)

    init(
        deviceMonitor: AudioDeviceMonitorProtocol = CoreAudioDeviceMonitor(),
        hardwareCatalog: AudioCaptureHardwareCatalogProtocol = CoreAudioCaptureHardwareCatalog(),
        driverFactory: AudioCaptureDriverFactoryProtocol = DefaultAudioCaptureDriverFactory()
    ) {
        self.deviceMonitor = deviceMonitor
        self.hardwareCatalog = hardwareCatalog
        self.driverFactory = driverFactory
        controlQueue.setSpecific(key: controlQueueKey, value: ())

        deviceMonitor.onChange = { [weak self] reason in
            self?.controlQueue.async {
                self?.handleDeviceChange(reason)
            }
        }
        deviceMonitor.start()
    }

    deinit {
        deviceMonitor.stop()
        let cleanup = {
            self.activeCapture?.stream.stop()
            self.activeCapture = nil
        }
        if DispatchQueue.getSpecific(key: controlQueueKey) != nil {
            cleanup()
        } else {
            controlQueue.sync(execute: cleanup)
        }
    }

    func startCapture(
        sessionID: UUID,
        preferredInputDeviceID: String?,
        echoCancellationEnabled: Bool
    ) async throws -> AudioCaptureSession {
        try await withCheckedThrowingContinuation { continuation in
            controlQueue.async {
                do {
                    self.discardActiveCapture()
                    let resolution = try self.hardwareCatalog.resolveDeviceRoute(
                        preferredInputDeviceID: preferredInputDeviceID
                    )
                    let stream = try MicrophoneStream(
                        queue: self.controlQueue,
                        driverFactory: self.driverFactory,
                        resolution: resolution,
                        echoCancellationEnabled: echoCancellationEnabled,
                        firstFrameDeadline: self.firstFrameDeadline
                    )
                    stream.delegate = self
                    let active = ActiveCapture(id: sessionID, stream: stream)
                    self.activeCapture = active
                    try stream.start()
                    active.reportsRouteChanges = true

                    self.deviceMonitor.watch(
                        deviceID: self.hardwareCatalog.deviceID(forUID: active.route.effectiveInputDeviceID)
                    )
                    stream.watchForFirstFrame()
                    AppLogger.shared.log(.info, "audio capture start session=\(sessionID.uuidString) \(active.route.privacySafeLogValue)")
                    continuation.resume(returning: AudioCaptureSession(id: sessionID, route: active.route))
                } catch {
                    self.discardActiveCapture()
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// With `keepsReleaseTail`, keeps recording for the release tail before it
    /// returns the audio: a shortcut often goes up while the last word is still
    /// being said.
    func stopCapture(sessionID: UUID, keepsReleaseTail: Bool) async -> CapturedAudio {
        await withCheckedContinuation { continuation in
            controlQueue.async {
                guard let active = self.activeCapture, active.id == sessionID, active.pendingStop == nil else {
                    continuation.resume(returning: CapturedAudio.interrupted(
                        sessionID: sessionID,
                        reason: .ioStoppedAbnormally
                    ))
                    return
                }
                guard active.interruption == nil, keepsReleaseTail else {
                    continuation.resume(returning: self.finalize(active: active, discard: false))
                    return
                }
                active.pendingStop = continuation
                active.stream.stopWatchingFirstFrame()
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + Self.releaseTail) { [weak self, weak active] in
                    self?.controlQueue.async {
                        guard let self, let active, self.activeCapture === active else { return }
                        _ = self.finalize(active: active, discard: false)
                    }
                }
            }
        }
    }

    /// Copies the most recent `maxDurationSeconds` of accumulated samples without
    /// disturbing the ongoing capture. Runs on the control queue, so it is
    /// consistent with the drain timer that appends samples.
    func snapshotSamples(sessionID: UUID, maxDurationSeconds: Double) async -> AudioSampleSnapshot? {
        await withCheckedContinuation { continuation in
            controlQueue.async {
                guard let active = self.activeCapture, active.id == sessionID, active.interruption == nil else {
                    continuation.resume(returning: nil)
                    return
                }
                let sampleRate = max(8_000, active.route.inputSampleRate)
                let maxCount = Int(Double(sampleRate) * max(0, maxDurationSeconds))
                continuation.resume(returning: AudioSampleSnapshot(
                    samples: Array(active.samples.suffix(maxCount)),
                    sampleRate: sampleRate
                ))
            }
        }
    }

    func samples(sessionID: UUID, from offset: Int) async -> AudioSampleSnapshot? {
        await withCheckedContinuation { continuation in
            controlQueue.async {
                guard let active = self.activeCapture, active.id == sessionID, active.interruption == nil else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: AudioSampleSnapshot(
                    samples: offset < active.samples.count ? Array(active.samples[max(0, offset)...]) : [],
                    sampleRate: active.route.inputSampleRate
                ))
            }
        }
    }

    func cancelCapture(sessionID: UUID, reason: AudioCaptureInterruption?) async {
        await withCheckedContinuation { continuation in
            controlQueue.async {
                guard let active = self.activeCapture, active.id == sessionID else {
                    continuation.resume()
                    return
                }
                if let reason {
                    active.interruption = reason
                }
                _ = self.finalize(active: active, discard: true)
                continuation.resume()
            }
        }
    }

    func availableInputDevices() -> [AudioInputDevice] {
        hardwareCatalog.availableInputDevices()
    }

    func routeSnapshot(preferredInputDeviceID: String?, echoCancellationEnabled: Bool) throws -> AudioRouteSnapshot {
        let resolution = try hardwareCatalog.resolveDeviceRoute(preferredInputDeviceID: preferredInputDeviceID)
        return AudioCapturePolicy.primaryPlan(
            for: resolution.route,
            echoCancellationEnabled: echoCancellationEnabled
        ).snapshot()
    }

    func handleSystemSleep() async {
        await withCheckedContinuation { continuation in
            controlQueue.async {
                self.interruptActiveCapture(.systemSleep)
                continuation.resume()
            }
        }
    }

    func handleSystemWake() {
        controlQueue.async {
            self.deviceMonitor.stop()
            self.deviceMonitor.start()
            self.onEvent?(.devicesChanged(self.hardwareCatalog.availableInputDevices()))
        }
    }

    /// An engine backend reads the microphone through AVAudioEngine, which
    /// posts its own configuration change when the rate or channel count
    /// changes. Voice processing changes the microphone's channel layout each
    /// time it turns on or off, so the notification alone means nothing. The
    /// input-only unit records at the microphone's rate: it restarts when that
    /// rate changes.
    private func handleFormatChange(_ active: ActiveCapture) {
        guard active.route.backend == .inputOnlyHAL else {
            AppLogger.shared.log(.info, "audio input format notice ignored session=\(active.id.uuidString) \(active.route.privacySafeLogValue)")
            return
        }
        if let microphone = try? hardwareCatalog.resolveDeviceRoute(preferredInputDeviceID: active.route.effectiveInputDeviceID).route,
           microphone.effectiveInputDeviceID == active.route.effectiveInputDeviceID,
           microphone.nominalInputSampleRate == active.route.inputSampleRate {
            return
        }
        restartInPlace(active, because: .formatChanged)
    }

    /// Starts the backend again on the same samples, at most `maximumRestarts`
    /// times in one dictation. One dictation holds one sample rate, so a
    /// backend that comes back at another rate after audio arrived stops it.
    private func restartInPlace(_ active: ActiveCapture, because cause: AudioCaptureInterruption) {
        guard activeCapture === active, active.interruption == nil else { return }
        if let interruption = lostInputInterruption(for: active, devices: hardwareCatalog.availableInputDevices()) {
            interruptActiveCapture(interruption)
            return
        }
        guard active.pendingStop == nil else {
            interruptActiveCapture(cause)
            return
        }
        guard active.restartCount < maximumRestarts else {
            AppLogger.shared.log(
                .error,
                "audio capture restart cap reached session=\(active.id.uuidString) cause=\(cause.rawValue) attempts=\(active.restartCount) \(active.route.privacySafeLogValue)"
            )
            interruptActiveCapture(cause)
            return
        }
        active.restartCount += 1
        let sampleRate = active.route.inputSampleRate
        do {
            try active.stream.restart()
        } catch {
            AppLogger.shared.log(
                .error,
                "audio capture restart failed session=\(active.id.uuidString) cause=\(cause.rawValue) attempt=\(active.restartCount) error=\(error.localizedDescription) \(active.route.privacySafeLogValue)"
            )
            interruptActiveCapture(
                lostInputInterruption(for: active, devices: hardwareCatalog.availableInputDevices()) ?? cause
            )
            return
        }
        AppLogger.shared.log(
            .warning,
            "audio capture restarted in place session=\(active.id.uuidString) cause=\(cause.rawValue) attempt=\(active.restartCount) \(active.route.privacySafeLogValue)"
        )
        if !active.samples.isEmpty, active.route.inputSampleRate != sampleRate {
            interruptActiveCapture(.formatChanged)
        }
    }

    private func accept(_ values: UnsafeBufferPointer<Float>, into active: ActiveCapture) -> Bool {
        let remainingCapacity = max(0, maximumSampleCount(for: active) - active.samples.count)
        let accepted = min(values.count, remainingCapacity)
        if accepted > 0 {
            let acceptedValues = UnsafeBufferPointer(rebasing: values[0 ..< accepted])
            active.samples.append(contentsOf: acceptedValues)
            updateLoudness(active: active, values: acceptedValues)
        }
        if accepted < values.count || active.samples.count >= maximumSampleCount(for: active) {
            interruptActiveCapture(.maximumDurationReached)
            return false
        }
        return true
    }

    /// The loudness of every finite sample since the last report, for the
    /// listening dots, at most 60 times a second. The RMS is taken around the
    /// samples' mean, so a microphone's DC offset never reads as voice. NaN or
    /// infinite samples are left out here; the capture outcome still reports
    /// them.
    private func updateLoudness(active: ActiveCapture, values: UnsafeBufferPointer<Float>) {
        for value in values where value.isFinite {
            let sample = Double(value)
            active.loudnessSum += sample
            active.loudnessSquares += sample * sample
            active.loudnessCount += 1
        }
        let now = CACurrentMediaTime()
        guard active.loudnessCount > 0, now - active.lastLoudnessEmissionTime >= 1.0 / 60.0 else { return }
        let count = Double(active.loudnessCount)
        let mean = active.loudnessSum / count
        let rms = Float(max(active.loudnessSquares / count - mean * mean, 0).squareRoot())
        active.lastLoudnessEmissionTime = now
        active.loudnessSum = 0
        active.loudnessSquares = 0
        active.loudnessCount = 0
        onEvent?(.loudnessUpdated(sessionID: active.id, loudness: AudioLevelMeter.loudness(rms: rms)))
    }

    private func maximumSampleCount(for active: ActiveCapture) -> Int {
        Int(Double(max(8_000, active.route.inputSampleRate)) * maximumDurationSeconds)
    }

    private func handleDeviceChange(_ reason: AudioDeviceChangeReason) {
        if reason == .serviceRestarted {
            deviceMonitor.stop()
            deviceMonitor.start()
        }
        let devices = hardwareCatalog.availableInputDevices()
        onEvent?(.devicesChanged(devices))

        guard let active else { return }
        let interruption: AudioCaptureInterruption?
        switch reason {
        case .defaultInput:
            let defaultInputID = devices.first(where: \.isDefault)?.id
            interruption = active.route.backend == .voiceProcessingEngine
                && defaultInputID != active.route.effectiveInputDeviceID ? .deviceChanged : nil
        case .defaultOutput:
            interruption = active.route.backend == .voiceProcessingEngine ? .deviceChanged : nil
        case .devices, .selectedDeviceAlive:
            interruption = lostInputInterruption(for: active, devices: devices)
        case .selectedDeviceFormat:
            handleFormatChange(active)
            interruption = nil
        case .selectedDeviceChanged:
            interruption = .deviceChanged
        case .serviceRestarted:
            interruption = .serviceRestarted
        case .inputMuted:
            interruption = hardwareCatalog.processInputIsMuted() == true ? .inputMuted : nil
        case .ioStoppedAbnormally:
            interruption = .ioStoppedAbnormally
        case .processorOverload:
            AppLogger.shared.log(.warning, "audio processor overload session=\(active.id.uuidString) \(active.route.privacySafeLogValue)")
            interruption = nil
        }
        if let interruption {
            interruptActiveCapture(interruption)
        }
    }

    private var active: ActiveCapture? {
        activeCapture
    }

    /// A dictation keeps the microphone it started with, even when the default
    /// input changes or a better one connects; the next dictation picks again.
    /// It stops only when its own microphone can no longer record. Voice
    /// processing records from the default input, so it stops on that change
    /// instead.
    private func lostInputInterruption(
        for active: ActiveCapture,
        devices: [AudioInputDevice]
    ) -> AudioCaptureInterruption? {
        devices.contains { $0.id == active.route.effectiveInputDeviceID && $0.isAvailable }
            ? nil
            : .deviceUnavailable
    }

    private func interruptActiveCapture(_ reason: AudioCaptureInterruption) {
        guard let active = activeCapture, active.interruption == nil else {
            return
        }
        if active.pendingStop != nil {
            AppLogger.shared.log(.info, "audio capture release tail ended early session=\(active.id.uuidString) reason=\(reason.rawValue)")
            _ = finalize(active: active, discard: false)
            return
        }
        active.interruption = reason
        active.stream.stop()
        active.stream.drain()
        AppLogger.shared.log(.warning, "audio capture interrupted session=\(active.id.uuidString) reason=\(reason.rawValue) frames=\(active.samples.count) \(active.route.privacySafeLogValue)")
        onEvent?(.interrupted(sessionID: active.id, reason: reason))
    }

    private func finalize(active: ActiveCapture, discard: Bool) -> CapturedAudio {
        // Taken first: the drain below can reach the length limit and come back
        // through interruptActiveCapture while this finalize still runs.
        let pendingStop = active.pendingStop
        active.pendingStop = nil
        active.stream.stop()
        active.stream.drain()
        let samples = discard ? [] : active.samples
        let captured: CapturedAudio
        if let interruption = active.interruption, interruption != .maximumDurationReached {
            captured = .interrupted(sessionID: active.id, reason: interruption, route: active.route)
        } else {
            captured = CapturedAudio(
                sessionID: active.id,
                samples: samples,
                sampleRate: active.route.inputSampleRate,
                route: active.route,
                droppedSampleCount: active.stream.droppedSampleCount
            )
        }
        activeCapture = nil
        deviceMonitor.watch(deviceID: nil)
        onEvent?(.loudnessUpdated(sessionID: active.id, loudness: AudioLevelMeter.silentLoudness))
        logFinalCapture(captured, discarded: discard)
        scheduleReleaseCheck(sessionID: active.id)
        pendingStop?.resume(returning: captured)
        return captured
    }

    private func discardActiveCapture() {
        guard let active = activeCapture else {
            return
        }
        _ = finalize(active: active, discard: true)
    }

    private func scheduleReleaseCheck(sessionID: UUID) {
        controlQueue.asyncAfter(deadline: .now() + .milliseconds(300)) {
            let released = self.hardwareCatalog.processIsRunningInput().map { !$0 }
            AppLogger.shared.log(
                released == false ? .warning : .info,
                "audio input release session=\(sessionID.uuidString) released=\(released.map(String.init) ?? "unknown")"
            )
        }
    }

    private func logFinalCapture(_ captured: CapturedAudio, discarded: Bool) {
        let health = captured.health
        AppLogger.shared.log(
            .info,
            String(
                format: "audio capture stop session=%@ outcome=%@ discarded=%@ frames=%d sr=%d duration=%.2fs rms=%.5f peak=%.5f clipped=%d invalid=%d dropped=%llu",
                captured.sessionID?.uuidString ?? "unknown",
                String(describing: captured.outcome),
                String(discarded),
                health.frameCount,
                captured.sampleRate,
                health.durationSeconds,
                health.rms,
                health.peak,
                health.clippedSampleCount,
                health.nonFiniteSampleCount,
                health.droppedSampleCount
            )
        )
    }
}

extension AudioCaptureService: MicrophoneStreamDelegate {
    func microphoneStream(_ stream: MicrophoneStream, didRead samples: UnsafeBufferPointer<Float>) -> Bool {
        guard let active = activeCapture(for: stream) else { return false }
        return accept(samples, into: active)
    }

    func microphoneStreamDidDrain(_ stream: MicrophoneStream) {}

    func microphoneStream(_ stream: MicrophoneStream, willFallBack cause: MicrophoneStream.FallbackCause) {}

    func microphoneStream(
        _ stream: MicrophoneStream,
        didStart plan: AudioCapturePlan,
        format: AudioCaptureFormat,
        fallback cause: MicrophoneStream.FallbackCause?
    ) {
        guard let active = activeCapture(for: stream) else { return }
        active.route = plan.snapshot(format: format)
        guard let cause else { return }
        if active.reportsRouteChanges {
            onEvent?(.routeChanged(sessionID: active.id, route: active.route))
        }
        AppLogger.shared.log(.warning, "audio backend fallback session=\(active.id.uuidString) reason=\(cause.error.localizedDescription) \(active.route.privacySafeLogValue)")
    }

    /// The engine stopped itself on a configuration change.
    func microphoneStreamConfigurationChanged(_ stream: MicrophoneStream) {
        guard let active = activeCapture(for: stream) else { return }
        restartInPlace(active, because: .engineConfigurationChanged)
    }

    func microphoneStream(_ stream: MicrophoneStream, deliveredNoAudio standardEngineError: Error?) {
        guard activeCapture(for: stream) != nil else { return }
        interruptActiveCapture(.noAudioArriving)
    }

    private func activeCapture(for stream: MicrophoneStream) -> ActiveCapture? {
        guard let active = activeCapture, active.stream === stream else { return nil }
        return active
    }
}
