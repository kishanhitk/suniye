import AVFoundation
import CoreAudio
import Foundation

// A process tap can give only zeros after an overload of the audio service, while the call still plays. This probe
// holds the audio service, the player or itself for some milliseconds, and looks for the cheapest repair.

setvbuf(stdout, nil, _IOLBF, 0)
let started = Date()
func say(_ text: String) { print(String(format: "%7.2f  ", Date().timeIntervalSince(started)) + text) }

// MARK: - The player: a tone with no end

if CommandLine.arguments.dropFirst().first == "player" {
    let engine = AVAudioEngine()
    let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    var phase = 0.0
    let node = AVAudioSourceNode(format: format) { _, _, frames, list in
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        for frame in 0 ..< Int(frames) {
            let value = Float(sin(phase)) * 0.2
            phase = (phase + 2 * Double.pi * 440 / 48_000).truncatingRemainder(dividingBy: 2 * Double.pi)
            for buffer in buffers { buffer.mData!.assumingMemoryBound(to: Float.self)[frame] = value }
        }
        return noErr
    }
    engine.attach(node)
    engine.connect(node, to: engine.mainMixerNode, format: format)
    try engine.start()
    while true { sleep(60) }
}

// MARK: - Core Audio properties

func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
}

func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ start: T) -> T? {
    var value = start, size = UInt32(MemoryLayout<T>.size), place = address(selector)
    return AudioObjectGetPropertyData(object, &place, 0, nil, &size, &value) == noErr ? value : nil
}

let system = AudioObjectID(kAudioObjectSystemObject)
func objects(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
    var place = address(selector), size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &place, 0, nil, &size) == noErr, size > 0 else { return [] }
    var list = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    return AudioObjectGetPropertyData(system, &place, 0, nil, &size, &list) == noErr ? list : []
}

func text(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String {
    var value: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size), place = address(selector)
    guard AudioObjectGetPropertyData(object, &place, 0, nil, &size, &value) == noErr, let value else { return "?" }
    return value.takeRetainedValue() as String
}

func processObject(_ pid: pid_t) -> AudioObjectID? {
    var pid = pid, object = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size), place = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
    let status = AudioObjectGetPropertyData(system, &place, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
    return status == noErr && object != 0 ? object : nil
}

/// The processes that macOS lists as playing.
func playing() -> String {
    let list = objects(kAudioHardwarePropertyProcessObjectList).filter { read($0, kAudioProcessPropertyIsRunningOutput, UInt32(0)) == 1 }
    return list.map { "\(read($0, kAudioProcessPropertyPID, pid_t(0)) ?? 0)" }.joined(separator: " ")
}

// MARK: - A tap

struct Settings {
    var name: String
    var drift = 1
    /// This output device is the main device of the aggregate.
    var clock: AudioObjectID?
    var only: AudioObjectID?
}

let watchQueue = DispatchQueue(label: "watch")

final class Tap {
    let settings: Settings
    private let lock = NSLock()
    private var samples: [Float] = []
    private var overloads = 0
    private var description = CATapDescription()
    private var tapID = AudioObjectID(0)
    private var aggregateID = AudioObjectID(0)
    private var proc: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "tap", qos: .userInteractive)

    init?(_ settings: Settings) {
        self.settings = settings
        if let only = settings.only {
            description = CATapDescription(monoMixdownOfProcesses: [only])
        } else {
            description = CATapDescription(monoGlobalTapButExcludeProcesses: processObject(getpid()).map { [$0] } ?? [])
        }
        description.uuid = UUID()
        description.name = "probe"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        let status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr else { say("!! \(settings.name): tap \(status)"); return nil }
        guard makeAggregate() else { return nil }
    }

    private func makeAggregate() -> Bool {
        let uid = "probe.\(UUID().uuidString)"
        var aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: uid, kAudioAggregateDeviceUIDKey: uid, kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceIsStackedKey: 0, kAudioAggregateDeviceTapAutoStartKey: 0,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: settings.drift]],
        ]
        if let clock = settings.clock {
            let clockUID = text(clock, kAudioDevicePropertyDeviceUID)
            aggregate[kAudioAggregateDeviceMainSubDeviceKey] = clockUID
            aggregate[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: clockUID]]
        }
        var status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID)
        guard status == noErr else { say("!! \(settings.name): aggregate \(status)"); return false }
        var overload = address(kAudioDeviceProcessorOverload)
        AudioObjectAddPropertyListenerBlock(aggregateID, &overload, watchQueue) { [weak self] _, _ in
            guard let self else { return }
            lock.lock(); overloads += 1; lock.unlock()
        }
        // A virtual output device has an input too, with 2 channels. The tap is the last buffer with 1 channel.
        status = AudioDeviceCreateIOProcIDWithBlock(&proc, aggregateID, queue) { [weak self] _, input, _, _, _ in
            guard let self else { return }
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard let buffer = buffers.last(where: { $0.mNumberChannels == 1 }), let data = buffer.mData else { return }
            let floats = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: Int(buffer.mDataByteSize) / MemoryLayout<Float>.size)
            lock.lock(); samples.append(contentsOf: floats); lock.unlock()
        }
        guard status == noErr else { say("!! \(settings.name): proc \(status)"); return false }
        status = AudioDeviceStart(aggregateID, proc)
        guard status == noErr else { say("!! \(settings.name): start \(status)"); return false }
        return true
    }

    private func dropAggregate() {
        AudioDeviceStop(aggregateID, proc)
        if let proc { AudioDeviceDestroyIOProcID(aggregateID, proc) }
        AudioHardwareDestroyAggregateDevice(aggregateID)
        proc = nil
    }

    func stop() {
        dropAggregate()
        AudioHardwareDestroyProcessTap(tapID)
    }

    func restartIO() -> Bool {
        AudioDeviceStop(aggregateID, proc)
        return AudioDeviceStart(aggregateID, proc) == noErr
    }

    func setDescriptionAgain() -> Bool {
        var place = address(kAudioTapPropertyDescription), value: CATapDescription? = description
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectSetPropertyData(tapID, &place, 0, nil, UInt32(MemoryLayout<CATapDescription?>.size), $0) }
        if status != noErr { say("!! description \(status)") }
        return status == noErr
    }

    func newAggregate() -> Bool {
        dropAggregate()
        return makeAggregate()
    }

    /// What the tap gave since the last call, and the notices about an overload.
    func take() -> ([Float], Int) {
        lock.lock()
        defer { samples = []; overloads = 0; lock.unlock() }
        return (samples, overloads)
    }
}

/// "sound" for a tone with no hole. A block has 10 ms.
func state(_ samples: [Float]) -> (text: String, hears: Bool) {
    guard samples.count >= 4_800 else { return ("NO SAMPLES (\(samples.count))", false) }
    let blocks = samples.count / 480
    let silent = (0 ..< blocks).filter { block in samples[block * 480 ..< block * 480 + 480].allSatisfy { $0 == 0 } }.count
    if silent == 0 { return ("sound", true) }
    return silent == blocks ? ("ZEROS", false) : ("\(silent * 10) of \(blocks * 10) ms are zeros", silent * 2 < blocks)
}

func check(_ tap: Tap, _ seconds: Double = 2) -> (text: String, hears: Bool) {
    _ = tap.take()
    Thread.sleep(forTimeInterval: seconds)
    return state(tap.take().0)
}

// MARK: - The player and the hiccups

let folder = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().path
func run(_ path: String, _ arguments: [String], wait: Bool = true) -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    do { try process.run() } catch { say("!! \(path): \(error)") }
    if wait { process.waitUntilExit() }
    return process
}

func pid(of name: String) -> pid_t {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    process.arguments = ["-x", name]
    process.standardOutput = pipe
    try? process.run()
    process.waitUntilExit()
    let lines = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n")
    return lines.first.flatMap { pid_t($0) } ?? 0
}

var player = run(CommandLine.arguments[0], ["player"], wait: false)
let service = pid(of: "coreaudiod")
enum Target: String, CaseIterable { case service, player, probe, all }
func hold(_ target: Target, _ milliseconds: Int) {
    let pids: [pid_t] = switch target {
    case .service: [service]
    case .player: [player.processIdentifier]
    case .probe: [getpid()]
    case .all: [service, player.processIdentifier, getpid()]
    }
    let done = run("/usr/bin/sudo", ["-n", "\(folder)/hiccup", "\(milliseconds)"] + pids.map(String.init))
    if done.terminationStatus != 0 { say("!! hiccup \(done.terminationStatus)") }
}

Thread.sleep(forTimeInterval: 3)
var output = read(system, kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0)) ?? 0
say("macOS \(ProcessInfo.processInfo.operatingSystemVersionString); output \(text(output, kAudioObjectPropertyName)); player \(player.processIdentifier); playing now: \(playing())")

// MARK: - 1. The tap of the app alone, and the repairs

let app = Settings(name: "app")
guard var tap = Tap(app) else { exit(1) }
Thread.sleep(forTimeInterval: 1)
let first = check(tap)
say("the tap hears: \(first.text)")
guard first.hears else { say("!! no sound at the start: the permission is missing"); exit(1) }

var deaths = 0, tries: [String: (tests: Int, dead: Int)] = [:], repairs: [String: (tests: Int, good: Int)] = [:]

func restore() {
    tap.stop()
    if let new = Tap(app) { tap = new }
    if check(tap).hears { return }
    say("a new tap hears nothing: the player starts again")
    player.terminate()
    player.waitUntilExit()
    player = run(CommandLine.arguments[0], ["player"], wait: false)
    Thread.sleep(forTimeInterval: 2)
    say("then the tap hears: \(check(tap).text)")
}

func repair() {
    let steps: [(String, () -> Bool)] = [
        ("IO stopped and started", { tap.restartIO() }),
        ("description set again", { tap.setDescriptionAgain() }),
        ("new aggregate, same tap", { tap.newAggregate() }),
        ("a second tap beside it", {
            guard let second = Tap(Settings(name: "second")) else { return false }
            Thread.sleep(forTimeInterval: 0.5)
            say("   the second tap hears: \(check(second).text)")
            second.stop()
            return true
        }),
        ("all new", { tap.stop(); guard let new = Tap(app) else { return false }; tap = new; return true }),
    ]
    // Each death starts with another step.
    for index in 0 ..< steps.count {
        let (name, step) = steps[(index + deaths - 1) % steps.count]
        let begin = Date(), done = step(), took = Date().timeIntervalSince(begin)
        Thread.sleep(forTimeInterval: 0.5)
        let after = check(tap)
        repairs[name, default: (0, 0)].tests += 1
        say(String(format: "   \(name)\(done ? "" : " FAILED") (%.0f ms): \(after.text)", took * 1_000))
        if after.hears { repairs[name]!.good += 1; return }
    }
}

let lengths: [Target: [Int]] = [.service: [10, 25, 50, 100, 200, 400], .player: [50, 100, 200, 400], .probe: [50, 100, 200, 400], .all: [50, 100, 200, 400]]
for round in 1 ... 4 {
    say("--- round \(round)")
    for target in Target.allCases {
        for length in lengths[target]! {
            let key = "\(target.rawValue) \(length) ms"
            _ = tap.take()
            hold(target, length)
            Thread.sleep(forTimeInterval: 0.8)
            let notices = tap.take().1
            let after = check(tap, 1.5)
            tries[key, default: (0, 0)].tests += 1
            guard !after.hears else {
                if after.text != "sound" { say("\(key): \(after.text), \(notices) notices") }
                continue
            }
            tries[key]!.dead += 1
            deaths += 1
            say("DEAD after \(key), \(notices) notices about an overload; playing: \(playing())")
            if deaths <= 3 { say("   8 s later: \(check(tap, 8).text)") }
            repair()
            if !check(tap, 1).hears { restore() }
        }
    }
}
say("--- the holds that killed the tap (dead of tests)")
for (key, value) in tries.sorted(by: { $0.key < $1.key }) { say("   \(key): \(value.dead) of \(value.tests)") }
say("--- the repairs (good of tests)")
for (key, value) in repairs { say("   \(key): \(value.good) of \(value.tests)") }

// MARK: - 2. Other forms of the tap at the same time

tap.stop()
say("--- other forms, all at once")
let forms = [app, Settings(name: "no drift compensation", drift: 0), Settings(name: "clock of the output device", clock: output), Settings(name: "only the player", only: processObject(player.processIdentifier))]
var taps = forms.compactMap { Tap($0) }
var dead: [String: Int] = [:], tests = 0
for _ in 1 ... 3 {
    for (target, length) in [(Target.service, 50), (.service, 100), (.service, 200), (.player, 100), (.player, 200), (.probe, 200), (.all, 100), (.all, 200)] {
        hold(target, length)
        Thread.sleep(forTimeInterval: 0.8)
        for tap in taps { _ = tap.take() }
        Thread.sleep(forTimeInterval: 1.5)
        let states = taps.map { ($0.settings.name, state($0.take().0)) }
        tests += 1
        guard states.contains(where: { !$0.1.hears }) else { continue }
        say("\(target.rawValue) \(length) ms: " + states.map { "\($0.0): \($0.1.text)" }.joined(separator: "; "))
        for (name, state) in states where !state.hears { dead[name, default: 0] += 1 }
        for tap in taps { tap.stop() }
        taps = forms.compactMap { Tap($0) }
        Thread.sleep(forTimeInterval: 0.5)
    }
}
say("   dead of \(tests): " + forms.map { "\($0.name) \(dead[$0.name] ?? 0)" }.joined(separator: ", "))
for tap in taps { tap.stop() }

// MARK: - 3. Does the caller hear a repair?

say("--- the sound of the call while taps come and go")
final class Loop {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var proc: AudioDeviceIOProcID?
    init() {
        AudioDeviceCreateIOProcIDWithBlock(&proc, output, DispatchQueue(label: "loop", qos: .userInteractive)) { [weak self] _, input, _, _, _ in
            guard let self, let buffer = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)).first, let data = buffer.mData else { return }
            let channels = Int(buffer.mNumberChannels), floats = data.assumingMemoryBound(to: Float.self)
            lock.lock()
            for frame in 0 ..< Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / channels { samples.append(floats[frame * channels]) }
            lock.unlock()
        }
        AudioDeviceStart(output, proc)
    }
    func take() -> [Float] { lock.lock(); defer { samples = []; lock.unlock() }; return samples }
}
/// The places where the tone does not go on, and the zeros in it.
func breaks(_ samples: [Float]) -> String {
    guard samples.count > 4_800 else { return "NO SAMPLES (\(samples.count))" }
    let level = samples.map(abs).max() ?? 0
    guard level > 0.001 else { return "NO SOUND" }
    let cosine = Float(cos(2 * Double.pi * 440 / 48_000))
    var count = 0, last = -48
    for index in 2 ..< samples.count where abs(samples[index] - 2 * cosine * samples[index - 1] + samples[index - 2]) > 0.02 * level {
        if index - last > 48 { count += 1 }
        last = index
    }
    return "\(count) breaks in \(samples.count / 48_000) s, \(samples.filter { $0 == 0 }.count / 48) ms of zeros"
}
let loop = Loop()
Thread.sleep(forTimeInterval: 1)
_ = loop.take()
Thread.sleep(forTimeInterval: 10)
say("   no change: \(breaks(loop.take()))")
for _ in 1 ... 10 {
    let new = Tap(app)
    Thread.sleep(forTimeInterval: 0.5)
    new?.stop()
    Thread.sleep(forTimeInterval: 0.5)
}
say("   10 times a new tap and its end: \(breaks(loop.take()))")
if let new = Tap(app) {
    Thread.sleep(forTimeInterval: 1)
    _ = loop.take()
    for _ in 1 ... 10 { _ = new.restartIO(); Thread.sleep(forTimeInterval: 1) }
    say("   10 times IO stopped and started: \(breaks(loop.take()))")
    for _ in 1 ... 10 { _ = new.newAggregate(); Thread.sleep(forTimeInterval: 1) }
    say("   10 times a new aggregate: \(breaks(loop.take()))")
    new.stop()
}

// MARK: - 4. A busy machine in place of a hold

say("--- a busy machine for 90 s")
if let busy = Tap(app) {
    for _ in 0 ..< 3 * ProcessInfo.processInfo.activeProcessorCount { _ = run("/usr/bin/sudo", ["-n", "nice", "-n", "-20", "/usr/bin/yes"], wait: false) }
    var seconds = 0, notices = 0
    while seconds < 90 {
        _ = busy.take()
        Thread.sleep(forTimeInterval: 3)
        seconds += 3
        let (samples, overloads) = busy.take(), now = state(samples)
        notices += overloads
        if !now.hears { say("   DEAD after \(seconds) s: \(now.text)"); break }
    }
    _ = run("/usr/bin/sudo", ["-n", "/usr/bin/pkill", "-x", "yes"])
    Thread.sleep(forTimeInterval: 2)
    say("   \(notices) notices about an overload in \(seconds) s; then the tap hears: \(check(busy).text)")
    busy.stop()
}
player.terminate()
say("done")
