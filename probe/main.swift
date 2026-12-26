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

func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
    var place = address(selector), size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(object, &place, 0, nil, &size) == noErr, size > 0 else { return [] }
    var list = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    return AudioObjectGetPropertyData(object, &place, 0, nil, &size, &list) == noErr ? list : []
}

func ids(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] { objects(AudioObjectID(kAudioObjectSystemObject), selector) }

/// The value of a property, or a question mark when the object does not have it.
func show<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ start: T) -> String { read(object, selector, start).map { "\($0)" } ?? "?" }

func outputChannels(_ object: AudioObjectID) -> Int { channels(object, kAudioObjectPropertyScopeOutput) }

func channels(_ object: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Int {
    var place = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: scope, mElement: kAudioObjectPropertyElementMain), size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(object, &place, 0, nil, &size) == noErr, size > 0 else { return 0 }
    let memory = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { memory.deallocate() }
    let list = memory.bindMemory(to: AudioBufferList.self, capacity: 1)
    guard AudioObjectGetPropertyData(object, &place, 0, nil, &size, list) == noErr else { return 0 }
    return UnsafeMutableAudioBufferListPointer(list).reduce(0) { $0 + Int($1.mNumberChannels) }
}

func text(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String {
    var value: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size), place = address(selector)
    guard AudioObjectGetPropertyData(object, &place, 0, nil, &size, &value) == noErr, let value else { return "?" }
    return value.takeRetainedValue() as String
}

func device(_ uid: String) -> AudioObjectID? { ids(kAudioHardwarePropertyDevices).first { text($0, kAudioDevicePropertyDeviceUID) == uid } }
func rate(_ object: AudioObjectID) -> Int { Int(read(object, kAudioDevicePropertyNominalSampleRate, Float64(0)) ?? 0) }
var defaultOutput: AudioObjectID { read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0)) ?? 0 }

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

// MARK: - Raw taps

/// The settings of a tap and its aggregate. The app has the first ones.
struct Settings {
    var name: String
    var drift = 1
    var quality: UInt32?
    /// Frames that the sub-tap waits before it hands its audio over.
    var latency = 0
    /// The frames of one block of the aggregate.
    var block: UInt32?
    /// This output device is the main device of the aggregate.
    var clock: AudioObjectID?
    var stereo = false
}

final class RawTap {
    let settings: Settings
    private let lock = NSLock()
    private var samples: [Float] = []
    private(set) var tapID = AudioObjectID(0)
    private(set) var aggregateID = AudioObjectID(0)
    private var proc: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "raw", qos: .userInteractive)
    private(set) var hertz = 0

    init?(_ settings: Settings) {
        self.settings = settings
        let uid = "probe.\(UUID().uuidString)"
        let description = settings.stereo ? CATapDescription(stereoGlobalTapButExcludeProcesses: []) : CATapDescription(monoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.name = uid
        description.isPrivate = true
        description.muteBehavior = .unmuted
        var status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr else { say("!! \(settings.name): tap \(status)"); return nil }
        var tap: [String: Any] = [kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: settings.drift]
        if let quality = settings.quality { tap[kAudioSubTapDriftCompensationQualityKey] = quality }
        if settings.latency > 0 { tap[kAudioSubTapExtraInputLatencyKey] = settings.latency }
        var aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: uid, kAudioAggregateDeviceUIDKey: uid, kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceIsStackedKey: 0, kAudioAggregateDeviceTapAutoStartKey: 0, kAudioAggregateDeviceTapListKey: [tap],
        ]
        if let clock = settings.clock {
            let clockUID = text(clock, kAudioDevicePropertyDeviceUID)
            aggregate[kAudioAggregateDeviceMainSubDeviceKey] = clockUID
            aggregate[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: clockUID]]
        }
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID)
        guard status == noErr else { say("!! \(settings.name): aggregate \(status)"); return nil }
        let blockStatus = settings.block.map { write(aggregateID, kAudioDevicePropertyBufferFrameSize, $0) }
        hertz = rate(aggregateID)
        // A virtual output device has an input too, with 2 or 16 channels. The tap is the last buffer with its channels.
        let channels = settings.stereo ? 2 : 1
        status = AudioDeviceCreateIOProcIDWithBlock(&proc, aggregateID, queue) { [weak self] _, input, _, _, _ in
            guard let self else { return }
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard let buffer = buffers.last(where: { $0.mNumberChannels == channels }), let data = buffer.mData else { return }
            let floats = data.assumingMemoryBound(to: Float.self)
            lock.lock()
            for frame in 0 ..< Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / channels {
                samples.append(channels == 1 ? floats[frame] : (floats[2 * frame] + floats[2 * frame + 1]) / 2)
            }
            lock.unlock()
        }
        guard status == noErr else { say("!! \(settings.name): proc \(status)"); return nil }
        status = AudioDeviceStart(aggregateID, proc)
        guard status == noErr else { say("!! \(settings.name): start \(status)"); return nil }
        let sub = objects(aggregateID, kAudioAggregateDevicePropertySubTapList).first ?? 0
        say("   made \(settings.name): rate \(hertz); drift compensation \(show(sub, kAudioSubTapPropertyDriftCompensation, UInt32(0))), its quality \(show(sub, kAudioSubTapPropertyDriftCompensationQuality, UInt32(0))), extra latency \(show(sub, kAudioSubTapPropertyExtraLatency, Float64(0))); blocks of \(show(aggregateID, kAudioDevicePropertyBufferFrameSize, UInt32(0))) frames\(blockStatus.map { ", set with status \($0)" } ?? "")")
    }

    /// The samples since the last call.
    func take() -> [Float] {
        lock.lock()
        defer { samples = []; lock.unlock() }
        return samples
    }

    func stop() {
        AudioDeviceStop(aggregateID, proc)
        if let proc { AudioDeviceDestroyIOProcID(aggregateID, proc) }
        AudioHardwareDestroyAggregateDevice(aggregateID)
        AudioHardwareDestroyProcessTap(tapID)
    }
}

/// The holes in a 440 Hz tone of constant loudness (the time in which it has less than half of its level), and the
/// places where the wave does not go on.
func breaks(_ samples: [Float], _ rate: Double) -> String {
    guard samples.count > 1_000 else { return "NO SAMPLES (\(samples.count))" }
    let rms = (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
    guard rms > 0.0005 else { return "NO SOUND" }
    let turn = 2 * Double.pi * 440 / rate, cosine = Float(cos(turn)), sine = Float(sin(turn))
    // Two samples of a pure tone give its level, and the two before a sample give the sample.
    let levels = (1 ..< samples.count).map { index -> Float in
        let now = samples[index], before = samples[index - 1]
        return max(0, now * now + before * before - 2 * cosine * now * before).squareRoot() / sine
    }
    let level = levels.sorted()[levels.count * 9 / 10], together = Int(rate / 1_000)
    var count = 0, last = -together, low = 0, run = 0, runs: [Double] = []
    for index in 2 ..< samples.count {
        if abs(samples[index] - 2 * cosine * samples[index - 1] + samples[index - 2]) > 0.02 * level {
            if index - last > together { count += 1 }
            last = index
        }
        if levels[index - 1] < level / 2 { run += 1 } else {
            if run >= 4 { runs.append(Double(run) / rate * 1_000); low += run }
            run = 0
        }
    }
    if run >= 4 { runs.append(Double(run) / rate * 1_000); low += run }
    let seconds = Double(samples.count) / rate
    let holes = runs.isEmpty ? "no holes" : String(format: "%.1f holes a second, %.1f%% of the time, median %.1f ms, longest %.1f ms", Double(runs.count) / seconds, 100 * Double(low) / Double(samples.count), runs.sorted()[runs.count / 2], runs.max()!)
    return String(format: "%@; %.1f breaks a second; level %.3f", holes, Double(count) / seconds, level)
}

// MARK: - The test

/// One track of the app, with the samples that it hands over and the longest time between two blocks.
final class Track {
    let source: MeetingAudioSource
    private let lock = NSLock()
    private var samples: [Float] = [], last = Date(), pause = 0.0, firstBlock: Date?, firstSound: Date?

    init?(_ source: MeetingAudioSource) {
        self.source = source
        source.onSamples = { [weak self] block in
            guard let self else { return }
            let now = Date()
            lock.lock()
            samples += block
            pause = max(pause, now.timeIntervalSince(last))
            last = now
            if firstBlock == nil { firstBlock = now }
            if firstSound == nil, block.contains(where: { abs($0) > 0.005 }) { firstSound = now }
            lock.unlock()
        }
        source.onEvent = { say("   app event: \($0)") }
        do { try source.start() } catch { say("!! the app's track did not start: \(error)"); return nil }
    }

    func take() -> (samples: [Float], pause: Double) {
        lock.lock()
        defer { samples = []; pause = 0; last = Date(); lock.unlock() }
        return (samples, max(pause, Date().timeIntervalSince(last)))
    }

    /// Builds the track again, as Restart Call Audio does, and says how long it took.
    func restart() {
        let from = Date()
        source.stop()
        lock.lock(); firstBlock = nil; firstSound = nil; lock.unlock()
        do { try source.start() } catch { say("!! the app's track did not start again: \(error)"); return }
        var block: Date?, sound: Date?
        for _ in 0 ..< 400 where sound == nil {
            usleep(5_000)
            lock.lock(); block = firstBlock; sound = firstSound; lock.unlock()
        }
        let ms = { (at: Date?) in at.map { "\(Int($0.timeIntervalSince(from) * 1_000)) ms" } ?? "NEVER in 2 s" }
        say("the app built its track again: the first block after \(ms(block)), the first sound after \(ms(sound))")
    }

    func stop() { source.stop() }
}

/// What arrived in a time.
struct Window { let title: String, output: String, took: Double, app: (samples: [Float], pause: Double), raws: [(RawTap, [Float])] }

/// Collects for `seconds`. `change` runs at their start.
func collect(_ title: String, _ seconds: Double, _ app: Track, _ raws: [RawTap] = [], _ change: () -> Void = {}) -> Window {
    _ = app.take()
    raws.forEach { _ = $0.take() }
    let from = Date()
    change()
    while Date().timeIntervalSince(from) < seconds { usleep(10_000) }
    let mine = app.take(), took = Date().timeIntervalSince(from), theirs = raws.map { ($0, $0.take()) }
    return Window(title: title, output: "the output is \(text(defaultOutput, kAudioObjectPropertyName)) at \(rate(defaultOutput)); the tone plays on \(outputs(of: player.processIdentifier))", took: took, app: mine, raws: theirs)
}

func report(_ window: Window) {
    let mine = window.app
    say("\(window.title): \(window.output)")
    say(String(format: "   APP, %d samples in %.1f s (right: %d), longest pause %d ms: ", mine.samples.count, window.took, Int(window.took * 16_000), Int(mine.pause * 1_000)) + breaks(mine.samples, 16_000))
    for (raw, samples) in window.raws { say("   \(raw.settings.name) at \(raw.hertz): \(breaks(samples, Double(raw.hertz)))") }
}

func measure(_ title: String, _ seconds: Double, _ app: Track, _ raws: [RawTap] = [], _ change: () -> Void = {}) {
    report(collect(title, seconds, app, raws, change))
}

/// The tone moves from `from` to `to` and back while all taps run. Then the app builds its tap again.
func move(_ from: AudioObjectID, _ fromRate: Int, _ to: AudioObjectID, _ toRate: Int) {
    print("\n=== \(text(from, kAudioObjectPropertyName)) at \(fromRate) -> \(text(to, kAudioObjectPropertyName)) at \(toRate) -> back")
    setRate(from, fromRate); setRate(to, toRate); setDefault(from)
    usleep(700_000)
    guard let app = Track(SystemAudioTap()) else { return }
    let raws = [
        Settings(name: "as the app"),
        Settings(name: "no drift compensation", drift: 0),
        Settings(name: "drift compensation at its best", quality: UInt32(kAudioAggregateDriftCompensationMaxQuality)),
        Settings(name: "latency of 1024 frames", latency: 1_024),
        Settings(name: "latency of 4096 frames", latency: 4_096),
        Settings(name: "blocks of 2048 frames", block: 2_048),
        Settings(name: "the first output is the clock", clock: from),
        Settings(name: "stereo", stereo: true),
    ].compactMap(RawTap.init)
    usleep(1_000_000)
    measure("start", 3, app, raws)
    setDefault(to)
    usleep(1_000_000)
    let windows = [collect("moved, seconds 1 to 6", 5, app, raws), collect("moved, seconds 6 to 11", 5, app, raws)]
    windows.forEach(report)
    app.restart()
    usleep(500_000)
    measure("moved, with the new tap of the app", 5, app, raws)
    setDefault(from)
    usleep(1_000_000)
    measure("back", 5, app, raws)
    app.stop()
    raws.forEach { $0.stop() }
}

/// Records the spoken text through the app's tap and writes it as the app does, at 16 kHz. With `to`, the output moves after 5 s.
func speech(_ name: String, _ from: AudioObjectID, _ to: AudioObjectID?) throws {
    setRate(from, 48_000); setDefault(from)
    usleep(500_000)
    guard let app = Track(SystemAudioTap()) else { return }
    let player = try play("speech.aiff")
    if let to {
        sleep(5)
        setDefault(to)
    }
    // The text takes about 70 s. A device that does not run would keep the player for ever.
    for _ in 0 ..< 240 where player.isRunning { usleep(500_000) }
    if player.isRunning {
        say("!! the player did not end by itself in 2 minutes")
        player.terminate()
    }
    usleep(500_000)
    let samples = app.take().samples
    app.stop()
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    let file = try AVAudioFile(forWriting: URL(fileURLWithPath: "\(name).wav"), settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16])
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(1, samples.count)))!
    buffer.frameLength = AVAudioFrameCount(samples.count)
    buffer.floatChannelData![0].update(from: samples, count: samples.count)
    try file.write(from: buffer)
    let loud = { (part: ArraySlice<Float>) in part.isEmpty ? 0 : (part.reduce(0) { $0 + $1 * $1 } / Float(part.count)).squareRoot() }
    say("speech \(name): \(samples.count / 16_000) s; loudness of the first 5 s \(loud(samples.prefix(80_000))), then \(loud(samples.dropFirst(80_000))); it ended on \(text(defaultOutput, kAudioObjectPropertyName)) with \(outputChannels(defaultOutput)) output channels")
}

func play(_ path: String) throws -> Process {
    let player = Process()
    player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
    player.arguments = [path]
    player.standardOutput = FileHandle.nullDevice
    player.standardError = FileHandle.nullDevice
    try player.run()
    return player
}

/// The output device goes away in the middle of the recording, as a headset does that loses its connection. An
/// aggregate device over `under` is the headset.
func vanish(_ under: AudioObjectID, _ hertz: Int, _ other: AudioObjectID) {
    print("\n=== the output device goes away")
    setRate(under, hertz); setRate(other, 48_000); setDefault(other)
    var headset = AudioObjectID(0)
    let underUID = text(under, kAudioDevicePropertyDeviceUID)
    let status = AudioHardwareCreateAggregateDevice([
        kAudioAggregateDeviceNameKey: "Headset", kAudioAggregateDeviceUIDKey: "probe.headset", kAudioAggregateDeviceIsPrivateKey: 0, kAudioAggregateDeviceIsStackedKey: 0,
        kAudioAggregateDeviceMainSubDeviceKey: underUID, kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: underUID]],
    ] as CFDictionary, &headset)
    guard status == noErr else { say("!! no headset: \(status)"); return }
    usleep(500_000)
    setDefault(headset)
    usleep(700_000)
    guard let app = Track(SystemAudioTap()) else { AudioHardwareDestroyAggregateDevice(headset); return }
    let raws = [Settings(name: "as the app")].compactMap(RawTap.init)
    usleep(1_000_000)
    measure("on the headset", 3, app, raws)
    AudioHardwareDestroyAggregateDevice(headset)
    usleep(1_000_000)
    measure("the headset is gone, seconds 1 to 6", 5, app, raws)
    app.restart()
    usleep(500_000)
    measure("the headset is gone, with the new tap of the app", 3, app, raws)
    app.stop()
    raws.forEach { $0.stop() }
}

/// The audio service of the Mac stops and starts again in the middle of the recording. All device IDs are new after it.
func serviceRestart(_ source: MeetingAudioSource, _ path: String) throws {
    print("\n=== the audio service restarts")
    guard let app = Track(source) else { return }
    usleep(1_000_000)
    measure("before", 3, app)
    let kill = Process()
    kill.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
    kill.arguments = ["-n", "/usr/bin/killall", "coreaudiod"]
    try kill.run()
    kill.waitUntilExit()
    say("killall coreaudiod: exit \(kill.terminationStatus)")
    sleep(5)
    guard let a = device("BlackHole2ch_UID") else { say("!! the devices did not come back"); return }
    setDefault(a)
    say("the player from before is \(player.isRunning ? "running" : "gone"), it plays on \(outputs(of: player.processIdentifier))")
    player.terminate()
    player = try play(path)
    sleep(1)
    measure("after, with a new player", 5, app)
    app.restart()
    usleep(500_000)
    measure("after, with the new track", 3, app)
    app.stop()
}

/// The microphone track. A BlackHole device gives its own output back as input, so the tone is what the microphone hears.
func microphone(_ a: AudioObjectID, _ b: AudioObjectID) {
    let uid = "BlackHole2ch_UID", other = "BlackHole16ch_UID"
    print("\n=== microphones at other rates")
    setDefault(a)
    for hertz in [48_000, 44_100, 24_000, 16_000, 8_000] {
        setRate(a, hertz)
        usleep(700_000)
        guard let mic = Track(MeetingMicCapture(preferredInputDeviceID: uid)) else { continue }
        usleep(700_000)
        measure("the microphone runs at \(hertz)", 3, mic)
        mic.stop()
    }

    print("\n=== the rate of the microphone changes (a headset that changes to its call mode and back)")
    setRate(a, 48_000)
    usleep(700_000)
    if let mic = Track(MeetingMicCapture(preferredInputDeviceID: uid)) {
        // The change can stop the player of the tone for a moment too. A hole that this tap also has is no hole of the app.
        let source = [Settings(name: "the tone itself")].compactMap(RawTap.init)
        usleep(700_000)
        measure("start", 3, mic, source)
        for hertz in [24_000, 48_000, 16_000, 44_100] {
            measure("the change to \(hertz)", 4, mic, source) { setRate(a, hertz) }
            measure("after it", 3, mic, source)
        }
        mic.stop()
        source.forEach { $0.stop() }
    }

    print("\n=== the track moves to another microphone")
    setRate(a, 48_000); setRate(b, 24_000)
    var both = AudioObjectID(0)
    let status = AudioHardwareCreateAggregateDevice([
        kAudioAggregateDeviceNameKey: "Both", kAudioAggregateDeviceUIDKey: "probe.both", kAudioAggregateDeviceIsPrivateKey: 0, kAudioAggregateDeviceIsStackedKey: 1,
        kAudioAggregateDeviceMainSubDeviceKey: uid,
        kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid], [kAudioSubDeviceUIDKey: other, kAudioSubDeviceDriftCompensationKey: 1]],
    ] as CFDictionary, &both)
    guard status == noErr else { say("!! no device that plays on both: \(status)"); return }
    usleep(500_000)
    setDefault(both)
    usleep(700_000)
    say("rates: \(rate(a)) and \(rate(b))")
    if let mic = Track(MeetingMicCapture(preferredInputDeviceID: uid)) {
        usleep(700_000)
        measure("on the first microphone", 3, mic)
        measure("the move", 4, mic) { mic.source.useInput(other) { say("   answer: \($0)") } }
        measure("on the second microphone", 3, mic)
        measure("the move to a microphone that is not there", 4, mic) { mic.source.useInput("not there") { say("   answer: \($0)") } }
        measure("after it", 3, mic)
        mic.stop()
    }
    setDefault(a)
    AudioHardwareDestroyAggregateDevice(both)
    usleep(500_000)

    print("\n=== the microphone goes away")
    setRate(a, 48_000); setRate(b, 48_000)
    let inputStatus = write(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, a)
    if inputStatus != noErr { say("!! the default input did not change (status \(inputStatus))") }
    var headset = AudioObjectID(0)
    let made = AudioHardwareCreateAggregateDevice([
        kAudioAggregateDeviceNameKey: "Headset", kAudioAggregateDeviceUIDKey: "probe.headset", kAudioAggregateDeviceIsPrivateKey: 0, kAudioAggregateDeviceIsStackedKey: 0,
        kAudioAggregateDeviceMainSubDeviceKey: uid, kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]],
    ] as CFDictionary, &headset)
    guard made == noErr else { say("!! no headset: \(made)"); return }
    usleep(500_000)
    if let mic = Track(MeetingMicCapture(preferredInputDeviceID: "probe.headset")) {
        usleep(700_000)
        measure("on the headset", 3, mic)
        measure("the headset goes", 4, mic) { AudioHardwareDestroyAggregateDevice(headset) }
        measure("after it", 3, mic)
        mic.stop()
    }
}

/// Calls `heard` for each notice of `selector` in `scope`.
func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope, _ name: String, _ heard: @escaping () -> Void) {
    var place = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    let status = AudioObjectAddPropertyListenerBlock(object, &place, watchQueue) { _, _ in heard() }
    if status != noErr { say("no listener for \(name): \(status)") }
}

/// Which notices arrive when the rate of a device changes, by the scope that the listener asks for: with no user of the
/// device, and while the app's microphone track records from it.
func rateNotices(_ id: AudioObjectID) {
    let name = text(id, kAudioObjectPropertyName), first = rate(id)
    var place = address(kAudioDevicePropertyAvailableNominalSampleRates), size: UInt32 = 0
    AudioObjectGetPropertyDataSize(id, &place, 0, nil, &size)
    var ranges = [AudioValueRange](repeating: AudioValueRange(), count: Int(size) / MemoryLayout<AudioValueRange>.size)
    AudioObjectGetPropertyData(id, &place, 0, nil, &size, &ranges)
    print("\n=== the rate of \(name) (uid \(text(id, kAudioDevicePropertyDeviceUID))) changes; its rates: \(ranges.map { Int($0.mMinimum) })")
    guard let second = ranges.map({ Int($0.mMinimum) }).first(where: { $0 != first && $0 >= 16_000 }) else { say("it has one rate"); return }
    var heard: [String] = []
    for (selector, property) in [
        (kAudioDevicePropertyNominalSampleRate, "nominal rate"), (kAudioDevicePropertyStreamConfiguration, "stream configuration"),
        (kAudioDevicePropertyDeviceHasChanged, "device has changed"), (kAudioDevicePropertyDeviceIsAlive, "alive"),
        (kAudioDevicePropertyIOStoppedAbnormally, "stopped abnormally"),
    ] {
        for (scope, where_) in [(kAudioObjectPropertyScopeGlobal, "global"), (kAudioObjectPropertyScopeInput, "input"), (kAudioObjectPropertyScopeOutput, "output")] {
            let notice = "\(property) in \(where_)"
            listen(id, selector, scope, notice) { heard.append(notice) }
        }
    }
    let change = { (title: String) in
        for hertz in [second, first] {
            watchQueue.sync { heard = [] }
            setRate(id, hertz)
            usleep(1_500_000)
            say("\(title), to \(hertz): \(watchQueue.sync { heard.isEmpty ? "NO NOTICE" : heard.joined(separator: ", ") })")
        }
    }
    change("nobody records")
    guard channels(id, kAudioObjectPropertyScopeInput) > 0 else { say("it has no input"); return }
    guard let mic = Track(MeetingMicCapture(preferredInputDeviceID: text(id, kAudioDevicePropertyDeviceUID))) else { return }
    usleep(2_500_000)
    change("the app records")
    mic.stop()
}

/// What the app can hear, and from when its two tracks start again, after the audio service stops and starts.
func restartNotices(_ path: String) throws {
    print("\n=== the audio service restarts: notices, and new tracks")
    let system = AudioObjectID(kAudioObjectSystemObject)
    let from = Date()
    let ms = { Int(Date().timeIntervalSince(from) * 1_000) }
    let properties = [
        (kAudioHardwarePropertyServiceRestarted, "service restarted"), (kAudioHardwarePropertyDevices, "devices"),
        (kAudioHardwarePropertyDefaultInputDevice, "default input"), (kAudioHardwarePropertyDefaultOutputDevice, "default output"),
    ]
    let inputs = { ids(kAudioHardwarePropertyDevices).filter { channels($0, kAudioObjectPropertyScopeInput) > 0 }.count }
    for (selector, name) in properties {
        listen(system, selector, kAudioObjectPropertyScopeGlobal, name) {
            say("   notice after \(ms()) ms: \(name); inputs: \(inputs())")
            guard selector == kAudioHardwarePropertyServiceRestarted else { return }
            for (selector, name) in properties { listen(system, selector, kAudioObjectPropertyScopeGlobal, name) { say("   notice of a new listener after \(ms()) ms: \(name); inputs: \(inputs())") } }
        }
    }
    let kill = Process()
    kill.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
    kill.arguments = ["-n", "/usr/bin/killall", "coreaudiod"]
    try kill.run()
    kill.waitUntilExit()
    say("killall coreaudiod: exit \(kill.terminationStatus) after \(ms()) ms")
    var player = try play(path)
    defer { player.terminate() }
    // A new track every 250 ms, until one gives audio.
    for (name, make) in [("microphone", { MeetingMicCapture() as MeetingAudioSource }), ("call", { SystemAudioTap() as MeetingAudioSource })] {
        for _ in 0 ..< 60 {
            // The player can fail while the service is away.
            if !player.isRunning { player = try play(path) }
            let start = ms()
            guard let track = Track(make()) else { usleep(250_000); continue }
            usleep(1_000_000)
            let count = track.take().samples.count
            track.stop()
            say("a new \(name) track, started after \(start) ms: \(count) samples in 1 s")
            if count > 8_000 { break }
        }
    }
}

/// The call track while no app plays a sound.
func quiet() {
    print("\n=== no app plays a sound")
    guard let app = Track(SystemAudioTap()) else { return }
    usleep(1_000_000)
    _ = app.take()
    sleep(3)
    let window = app.take()
    say("\(window.samples.count) samples in 3 s, longest pause \(Int(window.pause * 1_000)) ms, the loudest is \(window.samples.map(abs).max() ?? 0)")
    app.stop()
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
for id in ids(kAudioHardwarePropertyDevices) { say("device \(text(id, kAudioObjectPropertyName)) uid \(text(id, kAudioDevicePropertyDeviceUID)) at \(rate(id)), \(outputChannels(id)) output channels, blocks of \(show(id, kAudioDevicePropertyBufferFrameSize, UInt32(0))) frames") }
guard let a = device("BlackHole2ch_UID"), let b = device("BlackHole16ch_UID") else { say("!! no virtual devices"); exit(2) }
let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tone.wav")
try toneFile(file)
if CommandLine.arguments.contains("notices") {
    setRate(a, 48_000); setRate(b, 48_000); setDefault(a)
    quiet()
    for id in [a, b] + [device("AVIODevice"), device("NullAudioDevice_UID")].compactMap({ $0 }) { rateNotices(id) }
    try restartNotices(file.path)
    say("done")
    exit(0)
}
setRate(a, 48_000); setRate(b, 48_000); setDefault(a)
var player = try play(file.path)
sleep(1)
watch(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, "default output") { text(defaultOutput, kAudioObjectPropertyName) }

if CommandLine.arguments.contains("microphone") {
    microphone(a, b)
    try serviceRestart(MeetingMicCapture(preferredInputDeviceID: "BlackHole2ch_UID"), file.path)
} else {
    move(a, 48_000, b, 48_000)
    move(a, 48_000, b, 24_000)
    // The other device of the machine. The spoken text moves there when it has as many channels as `a`: the mono tap
    // gets quieter with each channel of the output.
    let c = device("AVIODevice")
    if let c { move(a, 48_000, c, 48_000) }
    vanish(b, 24_000, a)
    player.terminate()
    player.waitUntilExit()
    try speech("stays", a, nil)
    try speech("moves", a, c.flatMap { outputChannels($0) == outputChannels(a) ? $0 : nil } ?? b)
    player = try play(file.path)
    sleep(1)
    try serviceRestart(SystemAudioTap(), file.path)
}
player.terminate()
say("done")
