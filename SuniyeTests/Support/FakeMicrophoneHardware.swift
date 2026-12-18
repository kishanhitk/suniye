import AudioToolbox
import CoreAudio
import Foundation
@testable import Suniye

/// The Mac's audio hardware under the real `AudioCaptureService`: one built-in
/// microphone, its Core Audio notifications, and the audio units that record
/// from it. A unit that starts writes a tone into the capture ring every 20 ms
/// until it stops.
final class FakeMicrophoneHardware: AudioCaptureDriverFactoryProtocol,
    AudioDeviceMonitorProtocol,
    AudioCaptureHardwareCatalogProtocol,
    @unchecked Sendable {
    static let microphoneID = "BuiltInMicrophoneDevice"
    private static let microphoneObjectID: AudioObjectID = 73

    @Locked var onChange: ((AudioDeviceChangeReason) -> Void)?
    /// The microphone's sample rate now. A unit records at the rate it read when it started.
    @Locked var sampleRate = 48_000
    /// Whether the microphone is the system default input.
    @Locked var microphoneIsDefault = true
    /// Backends whose audio unit fails to start, with this Core Audio status.
    @Locked var failingBackends: [AudioCaptureBackend: OSStatus] = [:]
    /// Backends whose audio unit starts but never calls back with audio.
    @Locked var silentBackends: Set<AudioCaptureBackend> = []
    /// Each audio unit start, in order, failed ones included.
    @Locked private(set) var startedBackends: [AudioCaptureBackend] = []
    @Locked private(set) var watchedDeviceID: AudioObjectID?
    /// The 20 ms blocks that all units wrote into the ring.
    @Locked private(set) var deliveredBlockCount = 0

    /// Posts a Core Audio notification as the listeners on the system and on
    /// the watched microphone deliver it.
    func notify(_ reason: AudioDeviceChangeReason) {
        onChange?(reason)
    }

    // MARK: AudioDeviceMonitorProtocol

    func start() {}
    func stop() {}

    func watch(deviceID: AudioObjectID?) {
        watchedDeviceID = deviceID
    }

    // MARK: AudioCaptureHardwareCatalogProtocol

    func availableInputDevices() -> [AudioInputDevice] {
        [AudioInputDevice(id: Self.microphoneID, name: "MacBook Pro Microphone", isDefault: microphoneIsDefault, transport: .builtIn)]
    }

    func resolveDeviceRoute(preferredInputDeviceID: String?) throws -> CoreAudioRouteResolution {
        CoreAudioRouteResolution(
            inputDeviceID: Self.microphoneObjectID,
            route: AudioDeviceRoute(
                preferredInputDeviceID: preferredInputDeviceID,
                effectiveInputDeviceID: Self.microphoneID,
                effectiveInputName: "MacBook Pro Microphone",
                inputTransport: .builtIn,
                outputTransport: .builtIn,
                nominalInputSampleRate: sampleRate,
                inputChannelCount: 1,
                standIn: nil,
                inputIsSystemDefault: microphoneIsDefault
            )
        )
    }

    func deviceID(forUID uid: String) -> AudioObjectID? {
        uid == Self.microphoneID ? Self.microphoneObjectID : nil
    }

    func processIsRunningInput() -> Bool? {
        false
    }

    func processInputIsMuted() -> Bool? {
        false
    }

    // MARK: AudioCaptureDriverFactoryProtocol

    func startDriver(
        for plan: AudioCapturePlan,
        inputDeviceID: AudioObjectID,
        ring: OpaquePointer,
        onConfigurationChange: @escaping () -> Void
    ) throws -> AudioCaptureDriverStart {
        let sampleRate = sampleRate
        startedBackends.append(plan.backend)
        if let status = failingBackends[plan.backend] {
            throw AudioCaptureServiceError.operationFailed("Start \(plan.backend.rawValue)", status)
        }
        let driver = ToneDriver(
            backend: plan.backend,
            sampleRate: sampleRate,
            ring: ring,
            onBlock: silentBackends.contains(plan.backend) ? nil : { [weak self] in self?.deliveredBlockCount += 1 }
        )
        return AudioCaptureDriverStart(driver: driver, format: driver.format)
    }
}

/// An audio unit that writes a 220 Hz tone, 20 ms at a time, on its own thread.
private final class ToneDriver: AudioCaptureDriver {
    let backend: AudioCaptureBackend
    let format: AudioCaptureFormat
    private let queue = DispatchQueue(label: "dev.suniye.tests.tone-driver")
    private var timer: DispatchSourceTimer?

    /// With no `onBlock`, the unit starts but writes nothing.
    init(backend: AudioCaptureBackend, sampleRate: Int, ring: OpaquePointer, onBlock: (() -> Void)?) {
        self.backend = backend
        format = AudioCaptureFormat(sampleRate: sampleRate, channelCount: 1)
        guard let onBlock else { return }
        let frames = sampleRate / 50
        let block = (0 ..< frames).map { 0.3 * sinf(2 * .pi * 220 * Float($0) / Float(sampleRate)) }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(20))
        timer.setEventHandler {
            block.withUnsafeBufferPointer { _ = SuniyeAudioRingBufferWrite(ring, $0.baseAddress, frames) }
            onBlock()
        }
        self.timer = timer
        timer.resume()
    }

    deinit {
        stop()
    }

    /// Returns once no write runs, as a real unit's stop does: the ring may be reset after it.
    func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
        }
    }
}
