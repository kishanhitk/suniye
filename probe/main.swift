import AVFoundation
import CoreAudio
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let started = Date()
func say(_ text: String) { print(String(format: "%6.2f  ", Date().timeIntervalSince(started)) + text) }

// MARK: - Core Audio properties

func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
}

func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ start: T) -> T? {
    var value = start, size = UInt32(MemoryLayout<T>.size), place = address(selector)
    return AudioObjectGetPropertyData(object, &place, 0, nil, &size, &value) == noErr ? value : nil
}

@discardableResult
func write<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: T) -> OSStatus {
    var value = value, place = address(selector)
    return AudioObjectSetPropertyData(object, &place, 0, nil, UInt32(MemoryLayout<T>.size), &value)
}

func ids(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
    var place = address(selector), size: UInt32 = 0
    let system = AudioObjectID(kAudioObjectSystemObject)
    guard AudioObjectGetPropertyDataSize(system, &place, 0, nil, &size) == noErr, size > 0 else { return [] }
    var list = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    return AudioObjectGetPropertyData(system, &place, 0, nil, &size, &list) == noErr ? list : []
}

func text(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String {
    var value: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size), place = address(selector)
    guard AudioObjectGetPropertyData(object, &place, 0, nil, &size, &value) == noErr, let value else { return "?" }
    return value.takeRetainedValue() as String
}

func device(_ uid: String) -> AudioObjectID? { ids(kAudioHardwarePropertyDevices).first { text($0, kAudioDevicePropertyDeviceUID) == uid } }
func rate(_ object: AudioObjectID) -> Int { Int(read(object, kAudioDevicePropertyNominalSampleRate, Float64(0)) ?? 0) }
func tapRate(_ tap: AudioObjectID) -> Int { Int(read(tap, kAudioTapPropertyFormat, AudioStreamBasicDescription())?.mSampleRate ?? 0) }
var defaultOutput: AudioObjectID { read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0)) ?? 0 }

/// The rate of the input stream that the aggregate shows for its tap.
func streamRate(_ aggregate: AudioObjectID) -> Int {
    var format = AudioStreamBasicDescription(), size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    var place = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamFormat, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
    return AudioObjectGetPropertyData(aggregate, &place, 0, nil, &size, &format) == noErr ? Int(format.mSampleRate) : 0
}

/// The names of the output devices that the process `pid` plays on.
func outputs(of pid: pid_t) -> String {
    var pid = pid, process = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size), place = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &place, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &process) == noErr, process != 0 else { return "no audio process" }
    place = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyDevices, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    size = 0
    guard AudioObjectGetPropertyDataSize(process, &place, 0, nil, &size) == noErr, size > 0 else { return "none" }
    var list = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(process, &place, 0, nil, &size, &list) == noErr else { return "?" }
    return list.map { "\(text($0, kAudioObjectPropertyName)) at \(rate($0))" }.joined(separator: ", ")
}

func setRate(_ object: AudioObjectID, _ hertz: Int) {
    let status = write(object, kAudioDevicePropertyNominalSampleRate, Float64(hertz))
    for _ in 0 ..< 40 where rate(object) != hertz { usleep(50_000) }
    if rate(object) != hertz { say("!! \(text(object, kAudioObjectPropertyName)) stays at \(rate(object)), not \(hertz) (status \(status))") }
}

func setDefault(_ object: AudioObjectID) {
    let status = write(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, object)
    for _ in 0 ..< 40 where defaultOutput != object { usleep(50_000) }
    if defaultOutput != object { say("!! the default output did not change (status \(status))") }
}

let watchQueue = DispatchQueue(label: "watch")
func watch(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ name: String, _ value: @escaping () -> String) {
    var place = address(selector)
    let status = AudioObjectAddPropertyListenerBlock(object, &place, watchQueue) { _, _ in say("   event: \(name) -> \(value())") }
    if status != noErr { say("!! no listener for \(name): \(status)") }
}

// MARK: - A raw tap with the same settings as the app's

final class RawTap {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var first: AudioTimeStamp?, last: AudioTimeStamp?
    private(set) var tapID = AudioObjectID(0)
    private(set) var aggregateID = AudioObjectID(0)
    private var proc: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "raw", qos: .userInteractive)
    /// The rate that the tap reports when it is new: the app trusts this one.
    private(set) var label = 0
    private var channels: [Int] = []

    /// With `clock`, that output device is the main device of the aggregate.
    init?(clock: AudioObjectID? = nil) {
        let uid = "probe.\(UUID().uuidString)"
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.name = uid
        description.isPrivate = true
        description.muteBehavior = .unmuted
        var status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr else { say("!! raw tap: \(status)"); return nil }
        label = tapRate(tapID)
        var aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: uid, kAudioAggregateDeviceUIDKey: uid, kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceIsStackedKey: 0, kAudioAggregateDeviceTapAutoStartKey: 0,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: 1]],
        ]
        if let clock {
            let clockUID = text(clock, kAudioDevicePropertyDeviceUID)
            aggregate[kAudioAggregateDeviceMainSubDeviceKey] = clockUID
            aggregate[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: clockUID]]
        }
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID)
        guard status == noErr else { say("!! raw aggregate: \(status)"); return nil }
        if clock != nil { label = tapRate(tapID) }
        // A virtual output device has an input too, with 2 or 16 channels. The tap is mono.
        status = AudioDeviceCreateIOProcIDWithBlock(&proc, aggregateID, queue) { [weak self] _, input, time, _, _ in
            guard let self else { return }
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            lock.lock()
            defer { lock.unlock() }
            channels = buffers.map { Int($0.mNumberChannels) }
            guard let buffer = buffers.first(where: { $0.mNumberChannels == 1 }), let data = buffer.mData else { return }
            samples.append(contentsOf: UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: Int(buffer.mDataByteSize) / MemoryLayout<Float>.size))
            if first == nil { first = time.pointee }
            last = time.pointee
        }
        guard status == noErr else { say("!! raw proc: \(status)"); return nil }
        status = AudioDeviceStart(aggregateID, proc)
        guard status == noErr else { say("!! raw start: \(status)"); return nil }
    }

    /// The samples since the last call, the frames in a second by the times of their blocks, and the channels of the
    /// buffers in a block.
    func take() -> (samples: [Float], byTimes: Double, channels: [Int]) {
        lock.lock()
        defer { samples = []; first = nil; last = nil; lock.unlock() }
        guard let first, let last, last.mHostTime > first.mHostTime else { return (samples, 0, channels) }
        let seconds = Double(AudioConvertHostTimeToNanos(last.mHostTime - first.mHostTime)) / 1e9
        return (samples, (last.mSampleTime - first.mSampleTime) / seconds, channels)
    }

    /// What a program records that trusts the label, against what arrives.
    func report(_ name: String, _ got: (samples: [Float], byTimes: Double, channels: [Int])) {
        let actual = Int(read(aggregateID, kAudioDevicePropertyActualSampleRate, Float64(0)) ?? 0)
        say("   \(name) label \(label), arrives at \(Int(got.byTimes.rounded())); by the label: \(tone(got.samples, Double(label))); by the arrival: \(tone(got.samples, got.byTimes)); now: tap format \(tapRate(tapID)), aggregate \(rate(aggregateID)), its input stream \(streamRate(aggregateID)), its actual rate \(actual); channels of the buffers \(got.channels)")
    }

    func stop() {
        AudioDeviceStop(aggregateID, proc)
        if let proc { AudioDeviceDestroyIOProcID(aggregateID, proc) }
        AudioHardwareDestroyAggregateDevice(aggregateID)
        AudioHardwareDestroyProcessTap(tapID)
    }
}

/// The tone in `samples` when they have `rate` samples in a second. Zeros between the samples count too: a stream
/// that is filled up with silence has the right number of samples.
func tone(_ samples: [Float], _ rate: Double) -> String {
    guard samples.count > 100 else { return "NO SAMPLES" }
    let rms = (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
    guard rms > 0.0005 else { return "NO SOUND, the speed is not measured" }
    var crossings = 0, zeros = 0
    for index in 1 ..< samples.count {
        if samples[index - 1] < 0 && samples[index] >= 0 { crossings += 1 }
        if abs(samples[index]) < 1e-4 { zeros += 1 }
    }
    let hertz = Int((Double(crossings) * rate / Double(samples.count)).rounded())
    return String(format: "%d Hz, %.1f%% zeros, loudness %.3f", hertz, 100 * Double(zeros) / Double(samples.count), rms)
}

// MARK: - The test

struct Step { let name: String; let change: () -> Void }

/// Starts the app's tap and a raw one, then measures 3 seconds after each step. The tone is 440 Hz.
func run(_ title: String, _ before: () -> Void, _ steps: [Step]) {
    print("\n=== \(title)")
    before()
    usleep(700_000)
    let app = SystemAudioTap()
    let lock = NSLock()
    var got: [Float] = []
    app.onSamples = { block in lock.lock(); got += block; lock.unlock() }
    app.onEvent = { say("   app event: \($0)") }
    do { try app.start() } catch { say("!! the app's tap did not start: \(error)"); return }
    guard let raw = RawTap() else { app.stop(); return }
    watch(raw.tapID, kAudioTapPropertyFormat, "tap format") { "\(tapRate(raw.tapID))" }
    watch(raw.aggregateID, kAudioDevicePropertyNominalSampleRate, "aggregate rate") { "\(rate(raw.aggregateID))" }
    for step in [Step(name: "start", change: {})] + steps {
        step.change()
        usleep(1_000_000)
        lock.lock(); got = []; lock.unlock()
        _ = raw.take()
        let from = Date()
        usleep(3_000_000)
        let seconds = Date().timeIntervalSince(from)
        lock.lock(); let appSamples = got; lock.unlock()
        let rawGot = raw.take(), playsOn = outputs(of: player.processIdentifier)
        let fresh = RawTap(), clocked = RawTap(clock: defaultOutput)
        usleep(500_000)
        _ = fresh?.take()
        _ = clocked?.take()
        usleep(1_000_000)
        let freshGot = fresh?.take(), clockedGot = clocked?.take()
        say("\(step.name)")
        say("   default output: \(text(defaultOutput, kAudioObjectPropertyName)) at \(rate(defaultOutput)); the tone plays on: \(playsOn)")
        say("   APP:         \(Int(Double(appSamples.count) / seconds)) samples a second (right: 16000); \(tone(appSamples, 16_000)) (right: 440 Hz, under 1% zeros)")
        raw.report("same, raw:  ", rawGot)
        if let fresh, let freshGot { fresh.report("new tap:    ", freshGot) }
        if let clocked, let clockedGot { clocked.report("new, clocked:", clockedGot) }
        fresh?.stop()
        clocked?.stop()
    }
    app.stop()
    raw.stop()
}

func toneFile(_ url: URL) throws {
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false)!
    let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16])
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000)!
    buffer.frameLength = 48_000
    for index in 0 ..< 48_000 { for channel in 0 ..< 2 { buffer.floatChannelData![channel][index] = 0.3 * sinf(2 * .pi * 440 * Float(index) / 48_000) } }
    for _ in 0 ..< 600 { try file.write(from: buffer) }
}

say("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
for id in ids(kAudioHardwarePropertyDevices) { say("device \(text(id, kAudioObjectPropertyName)) uid \(text(id, kAudioDevicePropertyDeviceUID)) at \(rate(id))") }
guard let a = device("BlackHole2ch_UID"), let b = device("BlackHole16ch_UID") else { say("!! no virtual devices"); exit(2) }
let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tone.wav")
try toneFile(file)
setRate(a, 48_000); setRate(b, 48_000); setDefault(a)
let player = Process()
player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
player.arguments = [file.path]
player.standardOutput = FileHandle.nullDevice
player.standardError = FileHandle.nullDevice
try player.run()
sleep(1)
watch(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, "default output") { text(defaultOutput, kAudioObjectPropertyName) }

for hertz in [44_100, 24_000, 16_000] {
    run("the recording starts with the output at \(hertz)", { setRate(a, hertz); setDefault(a) }, [])
}
run("the rate of the same output changes (a headset that changes to its call mode and back)", { setRate(a, 48_000); setDefault(a) }, [
    Step(name: "48000 -> 24000", change: { setRate(a, 24_000) }),
    Step(name: "24000 -> 48000", change: { setRate(a, 48_000) }),
    Step(name: "48000 -> 44100", change: { setRate(a, 44_100) }),
])
run("another output with another rate (a headset connects, then goes)", { setRate(a, 48_000); setRate(b, 24_000); setDefault(a) }, [
    Step(name: "output A at 48000 -> output B at 24000", change: { setDefault(b) }),
    Step(name: "output B at 24000 -> output A at 48000", change: { setDefault(a) }),
])
run("the recording starts in the call mode, then the headset goes", { setRate(a, 48_000); setRate(b, 16_000); setDefault(b) }, [
    Step(name: "output B at 16000 -> output A at 48000", change: { setDefault(a) }),
    Step(name: "output A at 48000 -> output B at 16000", change: { setDefault(b) }),
])
for delay in [0, 100, 300] {
    run("the rate changes \(delay) ms after the start of the recording", { setRate(a, 48_000); setDefault(a); DispatchQueue.global().asyncAfter(deadline: .now() + 0.7 + Double(delay) / 1_000) { setRate(a, 24_000) } }, [])
}
player.terminate()
say("done")
