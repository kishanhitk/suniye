import AudioToolbox
import CoreAudio
import Foundation

/// The "Them" track: one mono Core Audio process tap over every app except
/// Suniye, in a private aggregate device that holds only the tap.
///
/// - Tap autostart stays off and `AudioDeviceStart` runs explicitly: autostart
///   waits for a tapped app and can make Zoom hang on join.
/// - The aggregate device takes the first free UID of two fixed ones, so a
///   crash cannot pile up hidden devices with fresh UIDs.
/// - An output route change does not rebuild the tap; the tap sits before the
///   output device, and a rebuild can lose the other side of the call.
/// - macOS asks for the system audio permission on the first start, and holds
///   that start until the user answers. No public API reports the answer: a
///   denied tap delivers silence, which the recorder reports after a while
///   without sound.
/// - A tap gives samples also while no app plays. After a restart of the audio
///   service it gives none, with no notice: after `stallLimit` it fails.
/// - On macOS 26, an app whose audio is late once is silent in the tap until it
///   starts its output again, with no notice. A new device on the same tap hears
///   it, but only when the old device is gone. Real silence looks the same, so
///   while the tap gives only zeros and another app plays, the device is
///   renewed, after longer and longer waits.
@available(macOS 14.4, *)
final class SystemAudioTap: MeetingAudioSource, @unchecked Sendable {
    enum TapError: LocalizedError {
        case coreAudio(String, OSStatus)
        case noTap
        case noAudio

        var errorDescription: String? {
            switch self {
            case let .coreAudio(step, status):
                return "Could not record system audio (\(step), Core Audio \(status))."
            case .noTap:
                return "Could not record system audio (no tap)."
            case .noAudio:
                return "Could not record system audio (no audio)."
            }
        }
    }

    static let aggregateUIDs = ["dev.suniye.meeting.system-audio", "dev.suniye.meeting.system-audio.2"]
    static let stallLimit: TimeInterval = 2
    private static let firstRenewalWait: TimeInterval = 1
    private static let longestRenewalWait: TimeInterval = 10
    private static let losesLateApps = ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 26

    @Locked var onSamples: (([Float]) -> Void)?
    @Locked var onEvent: ((MeetingAudioSourceEvent) -> Void)?

    private let queue = DispatchQueue(label: "dev.suniye.meeting.system-audio", qos: .userInitiated)
    private let ioQueue = DispatchQueue(label: "dev.suniye.meeting.system-audio.io", qos: .userInteractive)
    private let mixScratchCapacity = 16_384
    private let mixScratch: UnsafeMutablePointer<Float>

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var tapUID = ""
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var ringDrain: AudioRingDrain?
    private var resampler: MeetingResampler?
    private var resample = MeetingRecordingResample(track: "system")
    private var channelCount = 1
    private var interleaved = true
    /// The last read of the ring, or the end of the start.
    private var lastFrameAt: TimeInterval = 0
    /// The wait before the next renewal, and when it ends.
    private var renewalWait: TimeInterval = 0
    private var renewalDue: TimeInterval = 0
    private var renewals = 0

    init() {
        mixScratch = .allocate(capacity: mixScratchCapacity)
    }

    deinit {
        tearDown()
        mixScratch.deallocate()
    }

    func start() throws {
        try queue.sync {
            guard tapID == kAudioObjectUnknown else { return }
            resample = MeetingRecordingResample(track: "system")
            do {
                try build()
            } catch {
                tearDown()
                throw error
            }
        }
    }

    func stop() {
        queue.sync {
            drainRing()
            if let resampler {
                let tail = resample.samples { try resampler.flush() }
                if !tail.isEmpty {
                    onSamples?(tail)
                }
            }
            tearDown()
        }
    }

    // MARK: - Build and tear down (on `queue`)

    private func build() throws {
        let ownProcess = CoreAudioDeviceCatalog.ownProcessObject()
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: ownProcess.map { [$0] } ?? [])
        description.uuid = UUID()
        description.name = "Suniye meeting"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var newTap = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(description, &newTap), "create tap")
        guard newTap != kAudioObjectUnknown else { throw TapError.noTap }
        tapID = newTap
        tapUID = description.uuid.uuidString

        try openDevice()
        planRenewal(after: Self.firstRenewalWait)
        AppLogger.shared.log(.info, "meeting system audio tap started rate=\(resampler?.inputSampleRate ?? 0) channels=\(channelCount) excludedSelf=\(ownProcess != nil)")
    }

    /// Makes the device that reads the tap, and starts it. Reads the format
    /// again: the tap can have another sample rate than at its start.
    private func openDevice() throws {
        var format = AudioStreamBasicDescription()
        var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var formatAddress = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        try check(AudioObjectGetPropertyData(tapID, &formatAddress, 0, nil, &formatSize, &format), "read tap format")
        channelCount = max(1, Int(format.mChannelsPerFrame))
        interleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        resampler = try MeetingResampler(inputSampleRate: Int(format.mSampleRate))

        aggregateID = try createAggregate()

        let ringDrain = try AudioRingDrain(queue: queue)
        self.ringDrain = ringDrain
        try check(
            AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, ioQueue) { [weak self, weak ringDrain] _, inputData, _, _, _ in
                guard let ringDrain else { return }
                self?.write(inputData, into: ringDrain.ring)
            },
            "create IO proc"
        )
        try check(AudioDeviceStart(aggregateID, ioProcID), "start device")
        lastFrameAt = ProcessInfo.processInfo.systemUptime
        ringDrain.startTimer { [weak self] in
            self?.drainRing()
            self?.failIfStalled()
            self?.renewIfSilent()
        }
    }

    private func createAggregate() throws -> AudioObjectID {
        var lastStatus: OSStatus = noErr
        for uid in Self.aggregateUIDs {
            let description: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Suniye meeting audio",
                kAudioAggregateDeviceUIDKey: uid,
                kAudioAggregateDeviceIsPrivateKey: 1,
                kAudioAggregateDeviceIsStackedKey: 0,
                kAudioAggregateDeviceTapAutoStartKey: 0,
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapUIDKey: tapUID,
                    kAudioSubTapDriftCompensationKey: 1,
                ]],
            ]
            var device = AudioObjectID(kAudioObjectUnknown)
            lastStatus = AudioHardwareCreateAggregateDevice(description as CFDictionary, &device)
            if lastStatus == noErr, device != kAudioObjectUnknown {
                return device
            }
            AppLogger.shared.log(.warning, "meeting system audio aggregate create failed uid=\(uid) status=\(lastStatus)")
        }
        throw TapError.coreAudio("create aggregate device", lastStatus)
    }

    private func tearDown() {
        closeDevice()
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
        }
        tapID = AudioObjectID(kAudioObjectUnknown)
        if renewals > 0 {
            AppLogger.shared.log(.info, "meeting system audio tap ended renewals=\(renewals)")
        }
        renewals = 0
    }

    private func closeDevice() {
        ringDrain?.stopTimer()
        if aggregateID != kAudioObjectUnknown {
            if let ioProcID {
                AudioDeviceStop(aggregateID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        ioProcID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        ringDrain = nil
        resampler = nil
    }

    // MARK: - Audio (IO queue writes, `queue` drains)

    private func write(_ inputData: UnsafePointer<AudioBufferList>, into ring: OpaquePointer) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
        if !interleaved, buffers.count > 1 {
            let frames = Int(buffers[0].mDataByteSize) / MemoryLayout<Float>.size
            var channels: [UnsafePointer<Float>?] = []
            channels.reserveCapacity(buffers.count)
            for buffer in buffers {
                guard let data = buffer.mData else { return }
                channels.append(UnsafePointer(data.assumingMemoryBound(to: Float.self)))
            }
            channels.withUnsafeBufferPointer { pointers in
                _ = SuniyeAudioRingBufferWritePlanar(ring, pointers.baseAddress, UInt32(pointers.count), UInt32(frames))
            }
            return
        }
        guard let buffer = buffers.first, let data = buffer.mData else { return }
        let samples = data.assumingMemoryBound(to: Float.self)
        let total = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
        guard channelCount > 1 else {
            _ = SuniyeAudioRingBufferWrite(ring, samples, total)
            return
        }
        let frames = min(total / channelCount, mixScratchCapacity)
        for frame in 0 ..< frames {
            var sum: Float = 0
            for channel in 0 ..< channelCount {
                sum += samples[frame * channelCount + channel]
            }
            mixScratch[frame] = sum / Float(channelCount)
        }
        _ = SuniyeAudioRingBufferWrite(ring, mixScratch, frames)
    }

    private func drainRing() {
        guard let ringDrain, let resampler else { return }
        var drained: [Float] = []
        ringDrain.read { samples in
            lastFrameAt = ProcessInfo.processInfo.systemUptime
            if samples.contains(where: { $0 != 0 }) {
                planRenewal(after: Self.firstRenewalWait)
            }
            drained += resample.samples { try resampler.process(samples) }
            return true
        }
        if !drained.isEmpty {
            onSamples?(drained)
        }
    }

    private func failIfStalled() {
        guard ProcessInfo.processInfo.systemUptime - lastFrameAt >= Self.stallLimit else { return }
        fail(TapError.noAudio)
    }

    private func fail(_ error: Error) {
        tearDown()
        onEvent?(.failed(error.localizedDescription))
    }

    private func planRenewal(after wait: TimeInterval) {
        renewalWait = wait
        renewalDue = ProcessInfo.processInfo.systemUptime + wait
    }

    private func renewIfSilent() {
        guard Self.losesLateApps, ringDrain != nil, ProcessInfo.processInfo.systemUptime >= renewalDue else { return }
        guard CoreAudioDeviceCatalog.anotherProcessIsRunningOutput() else {
            planRenewal(after: Self.firstRenewalWait)
            return
        }
        planRenewal(after: min(renewalWait * 2, Self.longestRenewalWait))
        closeDevice()
        do {
            try openDevice()
            renewals += 1
        } catch {
            fail(error)
        }
    }

    // MARK: - Helpers

    private func check(_ status: OSStatus, _ step: String) throws {
        guard status == noErr else { throw TapError.coreAudio(step, status) }
    }
}
