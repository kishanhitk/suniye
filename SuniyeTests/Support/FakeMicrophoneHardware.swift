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

    struct Microphone {
        let id: String
        let name: String
        let objectID: AudioObjectID
        let transport: AudioDeviceTransport
    }

    static let builtIn = Microphone(id: microphoneID, name: "MacBook Pro Microphone", objectID: 73, transport: .builtIn)

    @Locked var onChange: ((AudioDeviceChangeReason) -> Void)?
    /// The microphone's sample rate now. A unit records at the rate it read when it started.
    @Locked var sampleRate = 48_000
    /// Whether the microphone is the system default input.
    @Locked var microphoneIsDefault = true
    /// Backends whose audio unit fails to start, with this Core Audio status.
    @Locked var failingBackends: [AudioCaptureBackend: OSStatus] = [:]
    /// Backends whose audio unit starts but never calls back with audio.
    @Locked var silentBackends: Set<AudioCaptureBackend> = []
    /// The connected inputs. A missing preferred input resolves to the first.
    @Locked var microphones = [builtIn]
    /// Inputs whose audio units run but give no audio, while they are in this set.
    @Locked var silentMicrophones: Set<String> = []
    /// The peak level of the tone that the units write.
    @Locked var level: Float = 0.3
    /// The tone level of an input, in place of `level`.
    @Locked var levels: [String: Float] = [:]
    /// The 20 ms blocks that a unit writes each 20 ms, to feed audio faster
    /// than real time.
    @Locked var blocksPerTick = 1
    /// Each audio unit start, in order, failed ones included.
    @Locked private(set) var startedBackends: [AudioCaptureBackend] = []
    /// The input of each audio unit start, in order.
    @Locked private(set) var startedMicrophones: [String] = []
    @Locked private(set) var watchedDeviceID: AudioObjectID?
    /// The 20 ms blocks that all units wrote into the ring.
    @Locked private(set) var deliveredBlockCount = 0
    /// The route requests while no microphone was connected.
    @Locked private(set) var missingMicrophoneCount = 0
    /// The units up to this number write no more.
    @Locked private var stalledUnitCount = 0

    /// The audio units that run give no more audio, with no notification: what
    /// a change of the sample rate does to them.
    func stallRunningUnits() {
        stalledUnitCount = startedBackends.count
    }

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
        let microphones = microphones
        return microphones.indices.map { index in
            let microphone = microphones[index]
            return AudioInputDevice(id: microphone.id, name: microphone.name, isDefault: index == 0 && microphoneIsDefault, transport: microphone.transport)
        }
    }

    func resolveDeviceRoute(preferredInputDeviceID: String?) throws -> CoreAudioRouteResolution {
        let microphones = microphones
        guard !microphones.isEmpty else {
            missingMicrophoneCount += 1
            throw AudioCaptureServiceError.noInputDevice
        }
        let index = microphones.firstIndex { $0.id == preferredInputDeviceID } ?? 0
        let microphone = microphones[index]
        return CoreAudioRouteResolution(
            inputDeviceID: microphone.objectID,
            route: AudioDeviceRoute(
                preferredInputDeviceID: preferredInputDeviceID,
                effectiveInputDeviceID: microphone.id,
                effectiveInputName: microphone.name,
                inputTransport: microphone.transport,
                outputTransport: .builtIn,
                nominalInputSampleRate: sampleRate,
                inputChannelCount: 1,
                standIn: nil,
                inputIsSystemDefault: index == 0 && microphoneIsDefault
            )
        )
    }

    func deviceID(forUID uid: String) -> AudioObjectID? {
        microphones.first { $0.id == uid }?.objectID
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
        let microphone = microphones.first { $0.objectID == inputDeviceID }?.id
        startedBackends.append(plan.backend)
        startedMicrophones.append(microphone ?? "")
        if let status = failingBackends[plan.backend] {
            throw AudioCaptureServiceError.operationFailed("Start \(plan.backend.rawValue)", status)
        }
        let unit = startedBackends.count
        let driver = ToneDriver(
            backend: plan.backend,
            sampleRate: sampleRate,
            level: microphone.flatMap { levels[$0] } ?? level,
            blocksPerTick: blocksPerTick,
            ring: ring,
            isStalled: { [weak self] in
                guard let self else { return false }
                return unit <= stalledUnitCount || microphone.map(silentMicrophones.contains) == true
            },
            onBlock: silentBackends.contains(plan.backend) ? nil : { [weak self] in self?.deliveredBlockCount += 1 }
        )
        return AudioCaptureDriverStart(driver: driver, format: driver.format)
    }
}

/// An audio unit that writes a 220 Hz tone, `blocksPerTick` blocks of 20 ms
/// each 20 ms, on its own thread.
private final class ToneDriver: AudioCaptureDriver {
    let backend: AudioCaptureBackend
    let format: AudioCaptureFormat
    private let queue = DispatchQueue(label: "dev.suniye.tests.tone-driver")
    private var timer: DispatchSourceTimer?

    /// With no `onBlock`, the unit starts but writes nothing.
    init(
        backend: AudioCaptureBackend,
        sampleRate: Int,
        level: Float,
        blocksPerTick: Int,
        ring: OpaquePointer,
        isStalled: @escaping () -> Bool,
        onBlock: (() -> Void)?
    ) {
        self.backend = backend
        format = AudioCaptureFormat(sampleRate: sampleRate, channelCount: 1)
        guard let onBlock else { return }
        let frames = sampleRate / 50
        let block = (0 ..< frames).map { level * sinf(2 * .pi * 220 * Float($0) / Float(sampleRate)) }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(20))
        timer.setEventHandler {
            guard !isStalled() else { return }
            for _ in 0 ..< blocksPerTick {
                block.withUnsafeBufferPointer { _ = SuniyeAudioRingBufferWrite(ring, $0.baseAddress, frames) }
                onBlock()
            }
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
