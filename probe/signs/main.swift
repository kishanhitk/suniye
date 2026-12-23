import AVFoundation
import CoreAudio
import Foundation

// A process tap can give only zeros after a hiccup of the player or of the audio service (probe/dead). This probe looks
// for a sign of that state other than the zeros, for what else ends it, and for the price of a new aggregate device.

setvbuf(stdout, nil, _IOLBF, 0)
let started = Date()
func say(_ text: String) { print(String(format: "%7.2f  ", Date().timeIntervalSince(started)) + text) }

// MARK: - The player: a tone with no end. SIGUSR1 = silence or the tone, SIGUSR2 = the output stops and starts.

if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "player" {
    let frequency = Double(CommandLine.arguments[2])!
    let engine = AVAudioEngine()
    let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    var phase = 0.0, silent = false
    let node = AVAudioSourceNode(format: format) { _, _, frames, list in
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        for frame in 0 ..< Int(frames) {
            let value = silent ? 0 : Float(sin(phase)) * 0.2
            phase = (phase + 2 * Double.pi * frequency / 48_000).truncatingRemainder(dividingBy: 2 * Double.pi)
            for buffer in buffers { buffer.mData!.assumingMemoryBound(to: Float.self)[frame] = value }
        }
        return noErr
    }
    engine.attach(node)
    engine.connect(node, to: engine.mainMixerNode, format: format)
    try engine.start()
    signal(SIGUSR1, SIG_IGN)
    signal(SIGUSR2, SIG_IGN)
    let mute = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main), restart = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: .main)
    mute.setEventHandler { silent.toggle() }
    restart.setEventHandler {
        engine.stop()
        Thread.sleep(forTimeInterval: 0.3)
        try? engine.start()
    }
    mute.resume()
    restart.resume()
    dispatchMain()
}

// MARK: - Core Audio properties

func code(_ value: UInt32) -> String {
    String(decoding: [24, 16, 8, 0].map { UInt8(value >> $0 & 0xFF) }, as: UTF8.self)
}

func selector(_ text: String) -> AudioObjectPropertySelector { text.utf8.reduce(0) { $0 << 8 | UInt32($1) } }

func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ start: T) -> T? {
    var value = start, size = UInt32(MemoryLayout<T>.size), place = address(selector)
    return AudioObjectGetPropertyData(object, &place, 0, nil, &size, &value) == noErr ? value : nil
}

func list(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
    var place = address(selector), size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(object, &place, 0, nil, &size) == noErr, size > 0 else { return [] }
    var found = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    return AudioObjectGetPropertyData(object, &place, 0, nil, &size, &found) == noErr ? found : []
}

func text(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String {
    var value: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size), place = address(selector)
    guard AudioObjectGetPropertyData(object, &place, 0, nil, &size, &value) == noErr, let value else { return "?" }
    return value.takeRetainedValue() as String
}

let system = AudioObjectID(kAudioObjectSystemObject)
func processObject(_ pid: pid_t) -> AudioObjectID? {
    var pid = pid, object = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size), place = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
    let status = AudioObjectGetPropertyData(system, &place, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
    return status == noErr && object != 0 ? object : nil
}

/// The plain values of an object, as bytes. Selectors that give a pointer are left out.
func values(_ object: AudioObjectID, _ codes: [String], _ scopes: [AudioObjectPropertyScope] = [kAudioObjectPropertyScopeGlobal]) -> [String: String] {
    var found: [String: String] = [:]
    for name in codes {
        for scope in scopes {
            var place = address(selector(name), scope), size: UInt32 = 0
            guard AudioObjectHasProperty(object, &place), AudioObjectGetPropertyDataSize(object, &place, 0, nil, &size) == noErr, size > 0, size < 4_096 else { continue }
            var bytes = [UInt8](repeating: 0, count: Int(size))
            guard AudioObjectGetPropertyData(object, &place, 0, nil, &size, &bytes) == noErr else { continue }
            let key = scopes.count > 1 ? "\(name)/\(code(scope))" : name
            if size == 4 {
                found[key] = "\(bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })"
            } else if size == 8 {
                found[key] = "\(bytes.withUnsafeBytes { $0.loadUnaligned(as: Double.self) })"
            } else {
                found[key] = bytes.prefix(Int(size)).map { String(format: "%02x", $0) }.joined()
            }
        }
    }
    return found
}

let deviceCodes = ["livn", "goin", "gone", "oink", "fsiz", "vfsz", "ncyc", "asrt", "ltnc", "saft", "nsrt", "clkd", "ring", "dflt", "appm", "stm#", "atap", "grup", "agrp", "tap#"]
let bothScopes = [kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyScopeInput, kAudioObjectPropertyScopeOutput]

// MARK: - A tap

let notes = Notes()
/// The notices of Core Audio since the last call.
final class Notes {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    let queue = DispatchQueue(label: "notes")

    func watch(_ object: AudioObjectID, _ name: String) -> AudioObjectPropertyListenerBlock {
        let block: AudioObjectPropertyListenerBlock = { [weak self] count, addresses in
            guard let self else { return }
            lock.lock()
            for index in 0 ..< Int(count) { counts["\(name) \(code(addresses[index].mSelector))", default: 0] += 1 }
            lock.unlock()
        }
        var any = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertySelectorWildcard, mScope: kAudioObjectPropertyScopeWildcard, mElement: kAudioObjectPropertyElementWildcard)
        AudioObjectAddPropertyListenerBlock(object, &any, queue, block)
        return block
    }

    func unwatch(_ object: AudioObjectID, _ block: @escaping AudioObjectPropertyListenerBlock) {
        var any = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertySelectorWildcard, mScope: kAudioObjectPropertyScopeWildcard, mElement: kAudioObjectPropertyElementWildcard)
        AudioObjectRemovePropertyListenerBlock(object, &any, queue, block)
    }

    func take() -> String {
        lock.lock()
        defer { counts = [:]; lock.unlock() }
        return counts.isEmpty ? "none" : counts.sorted { $0.key < $1.key }.map { "\($0.key) x\($0.value)" }.joined(separator: ", ")
    }
}

struct Cycle {
    var now: AudioTimeStamp
    var input: AudioTimeStamp
    var frames: Int
    var buffers: Int
}

/// One aggregate device over a tap.
final class Aggregate {
    let id: AudioObjectID
    private var proc: AudioDeviceIOProcID?
    private let lock = NSLock()
    private var samples: [Float] = []
    private var cycles: [Cycle] = []
    private let queue = DispatchQueue(label: "aggregate", qos: .userInteractive)

    init?(tapUID: String, uid: String) {
        let form: [String: Any] = [
            kAudioAggregateDeviceNameKey: "probe", kAudioAggregateDeviceUIDKey: uid, kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceIsStackedKey: 0, kAudioAggregateDeviceTapAutoStartKey: 0,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID, kAudioSubTapDriftCompensationKey: 1]],
        ]
        var device = AudioObjectID(0)
        let status = AudioHardwareCreateAggregateDevice(form as CFDictionary, &device)
        id = device
        guard status == noErr, device != 0 else { say("!! aggregate \(uid): \(status)"); return nil }
        AudioDeviceCreateIOProcIDWithBlock(&proc, id, queue) { [weak self] now, input, inputTime, _, _ in
            guard let self else { return }
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard let buffer = buffers.first, let data = buffer.mData else { return }
            let floats = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: Int(buffer.mDataByteSize) / MemoryLayout<Float>.size)
            lock.lock()
            samples.append(contentsOf: floats)
            cycles.append(Cycle(now: now.pointee, input: inputTime.pointee, frames: floats.count, buffers: buffers.count))
            lock.unlock()
        }
        let start = AudioDeviceStart(id, proc)
        if start != noErr { say("!! start \(start)") }
    }

    func stop() {
        AudioDeviceStop(id, proc)
        if let proc { AudioDeviceDestroyIOProcID(id, proc) }
        AudioHardwareDestroyAggregateDevice(id)
        proc = nil
    }

    func take() -> ([Float], [Cycle]) {
        lock.lock()
        defer { samples = []; cycles = []; lock.unlock() }
        return (samples, cycles)
    }

    func listen(_ seconds: Double) -> [Float] {
        _ = take()
        Thread.sleep(forTimeInterval: seconds)
        return take().0
    }
}

func makeTap() -> (AudioObjectID, String)? {
    let form = CATapDescription(monoGlobalTapButExcludeProcesses: processObject(getpid()).map { [$0] } ?? [])
    form.uuid = UUID()
    form.name = "probe"
    form.isPrivate = true
    form.muteBehavior = .unmuted
    var tap = AudioObjectID(0)
    let status = AudioHardwareCreateProcessTap(form, &tap)
    guard status == noErr else { say("!! tap \(status)"); return nil }
    return (tap, form.uuid.uuidString)
}

func newUID() -> String { "probe.\(UUID().uuidString)" }

/// How strong a tone is in the samples: about 0.2 for a tone of the player.
func level(_ samples: [Float], _ frequency: Double) -> Double {
    guard samples.count > 4_800 else { return -1 }
    var real = 0.0, imaginary = 0.0
    for (index, sample) in samples.enumerated() {
        let angle = 2 * Double.pi * frequency * Double(index) / 48_000
        real += Double(sample) * cos(angle)
        imaginary += Double(sample) * sin(angle)
    }
    return 2 * (real * real + imaginary * imaginary).squareRoot() / Double(samples.count)
}

func hears(_ samples: [Float], _ frequency: Double = 440) -> Bool { level(samples, frequency) > 0.02 }
func word(_ samples: [Float]) -> String {
    if samples.count < 4_800 { return "NO SAMPLES (\(samples.count))" }
    if samples.allSatisfy({ $0 == 0 }) { return "ZEROS" }
    return "440 Hz \(hears(samples) ? "yes" : "NO"), 880 Hz \(hears(samples, 880) ? "yes" : "NO")"
}

// MARK: - Programs beside this one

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

let service = pid(of: "coreaudiod")
func hold(_ pids: [pid_t], _ milliseconds: Int) {
    let done = run("/usr/bin/sudo", ["-n", "\(folder)/hiccup", "\(milliseconds)"] + pids.map(String.init))
    if done.terminationStatus != 0 { say("!! hiccup \(done.terminationStatus)") }
}

func startPlayer(_ frequency: Int) -> Process {
    let player = run(CommandLine.arguments[0], ["player", "\(frequency)"], wait: false)
    Thread.sleep(forTimeInterval: 2)
    return player
}

var player = startPlayer(440)
Thread.sleep(forTimeInterval: 1)
let output = read(system, kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0)) ?? 0
say("macOS \(ProcessInfo.processInfo.operatingSystemVersionString); output \(text(output, kAudioObjectPropertyName)); player \(player.processIdentifier)")
guard let (tapID, tapUID) = makeTap(), var aggregate = Aggregate(tapUID: tapUID, uid: newUID()) else { exit(1) }
Thread.sleep(forTimeInterval: 1)
let first = aggregate.listen(1)
say("the tap hears: \(word(first))")
guard hears(first) else { say("!! no sound at the start: the permission is missing"); exit(1) }

func renew() {
    aggregate.stop()
    if let new = Aggregate(tapUID: tapUID, uid: newUID()) { aggregate = new }
    Thread.sleep(forTimeInterval: 0.5)
}

/// Holds the player until the tap gives zeros. False: the tap goes on.
func endSound() -> Bool {
    for _ in 1 ... 5 {
        hold([player.processIdentifier], 100)
        Thread.sleep(forTimeInterval: 0.7)
        if !hears(aggregate.listen(0.5)) { return true }
    }
    say("!! 5 holds of the player did not end the sound")
    return false
}

// MARK: - 1. A sign of the dead state

var timebase = mach_timebase_info_data_t()
mach_timebase_info(&timebase)
func milliseconds(_ host: UInt64) -> Double { Double(host) * Double(timebase.numer) / Double(timebase.denom) / 1e6 }
func milliseconds(_ a: UInt64, _ b: UInt64) -> Double { a >= b ? milliseconds(a - b) : -milliseconds(b - a) }

func range(_ values: [Double]) -> String {
    let sorted = values.sorted()
    guard let low = sorted.first, let high = sorted.last else { return "-" }
    return String(format: "%.3f / %.3f / %.3f", low, sorted[sorted.count / 2], high)
}

func describe(_ cycles: [Cycle]) -> String {
    guard cycles.count > 2 else { return "\(cycles.count) cycles" }
    let pairs = zip(cycles, cycles.dropFirst())
    let steps = Dictionary(grouping: pairs.map { Int(($1.input.mSampleTime - $0.input.mSampleTime).rounded()) }, by: { $0 }).mapValues(\.count).sorted { $0.value > $1.value }.prefix(4)
    let flags = Set(cycles.map(\.input.mFlags.rawValue)), nowFlags = Set(cycles.map(\.now.mFlags.rawValue)), shapes = Set(cycles.map { "\($0.buffers)x\($0.frames)" })
    let anchor = cycles.map { $0.input.mSampleTime - milliseconds($0.input.mHostTime) * 48 }
    return "\(cycles.count) cycles of \(shapes.sorted()); flags \(flags.sorted()) now \(nowFlags.sorted()); sample steps \(steps.map { "\($0.key) x\($0.value)" }); "
        + "host step \(range(pairs.map { milliseconds($1.input.mHostTime, $0.input.mHostTime) })); now - input \(range(cycles.map { milliseconds($0.now.mHostTime, $0.input.mHostTime) })) ms; "
        + "rate \(range(cycles.map(\.input.mRateScalar))); anchor \(range(anchor))"
}

func everything() -> [String: String] {
    var all: [String: String] = [:]
    for (key, value) in values(aggregate.id, deviceCodes, bothScopes) { all["aggregate \(key)"] = value }
    for (key, value) in values(tapID, ["tfmt", "clas", "bcls"]) { all["tap \(key)"] = value }
    for sub in list(aggregate.id, kAudioAggregateDevicePropertySubTapList) {
        for (key, value) in values(sub, deviceCodes + ["xltc", "drft", "drfq", "tfmt"], bothScopes) { all["subtap \(key)"] = value }
    }
    for (key, value) in values(output, deviceCodes, bothScopes) { all["output \(key)"] = value }
    if let process = processObject(player.processIdentifier) {
        for (key, value) in values(process, ["pir?", "piri", "piro", "pdv#"], bothScopes) { all["player \(key)"] = value }
    }
    return all
}

say("--- 1. signs: the state before and after a hold")
let watched = [(tapID, "tap"), (output, "output"), (system, "system")] + (processObject(player.processIdentifier).map { [($0, "player")] } ?? [])
for (object, name) in watched { _ = notes.watch(object, name) }
for (name, pids, length) in [("player", [player.processIdentifier], 50), ("player", [player.processIdentifier], 200), ("service", [service], 100), ("probe", [getpid()], 200), ("player", [player.processIdentifier], 100)] {
    let block = notes.watch(aggregate.id, "aggregate")
    var subBlocks: [(AudioObjectID, AudioObjectPropertyListenerBlock)] = []
    for sub in list(aggregate.id, kAudioAggregateDevicePropertySubTapList) { subBlocks.append((sub, notes.watch(sub, "subtap"))) }
    _ = aggregate.take()
    Thread.sleep(forTimeInterval: 1)
    let before = aggregate.take().1, valuesBefore = everything()
    _ = notes.take()
    hold(pids, length)
    Thread.sleep(forTimeInterval: 0.3)
    let during = aggregate.take().1
    Thread.sleep(forTimeInterval: 0.7)
    _ = aggregate.take()
    Thread.sleep(forTimeInterval: 1)
    let (samples, after) = aggregate.take(), heard = notes.take(), valuesAfter = everything()
    say("\(name) \(length) ms: \(word(samples))")
    say("   before: \(describe(before))")
    say("   during: \(describe(during))")
    say("   after:  \(describe(after))")
    say("   notices: \(heard)")
    let changed = Set(valuesBefore.keys).union(valuesAfter.keys).filter { valuesBefore[$0] != valuesAfter[$0] }.sorted()
    say("   changed values: " + (changed.isEmpty ? "none of \(valuesBefore.count)" : changed.map { "\($0): \(valuesBefore[$0] ?? "-") -> \(valuesAfter[$0] ?? "-")" }.joined(separator: "; ")))
    notes.unwatch(aggregate.id, block)
    for (sub, block) in subBlocks { notes.unwatch(sub, block) }
    if !hears(samples) { renew() }
}

// MARK: - 2. What ends the dead state

say("--- 2. what brings the sound back, with no repair")
let ring = "/System/Library/Sounds/Ping.aiff"
let events: [(String, () -> Void)] = [
    ("nothing, 20 s", { Thread.sleep(forTimeInterval: 20) }),
    ("another program plays a short sound", { _ = run("/usr/bin/afplay", [ring]); Thread.sleep(forTimeInterval: 1) }),
    ("the player stops and starts its output", { _ = run("/bin/kill", ["-USR2", "\(player.processIdentifier)"]); Thread.sleep(forTimeInterval: 1.5) }),
    ("another program records", { let other = Aggregate(tapUID: tapUID, uid: newUID()); Thread.sleep(forTimeInterval: 1); other?.stop() }),
    ("another hold of the player", { hold([player.processIdentifier], 100); Thread.sleep(forTimeInterval: 1) }),
]
for _ in 1 ... 2 {
    for (name, event) in events {
        guard endSound() else { continue }
        _ = aggregate.take()
        event()
        let meanwhile = aggregate.take().0
        say("\(name): meanwhile \(word(meanwhile)); then \(word(aggregate.listen(1)))")
        renew()
    }
}

// MARK: - 3. Silence, two players, two aggregates

say("--- 3. a hold while the player gives silence")
for (name, held) in [("no hold", false), ("hold", true), ("hold", true), ("no hold", false)] {
    _ = run("/bin/kill", ["-USR1", "\(player.processIdentifier)"])
    Thread.sleep(forTimeInterval: 1)
    let quiet = word(aggregate.listen(1))
    if held { hold([player.processIdentifier], 100) }
    Thread.sleep(forTimeInterval: 1)
    _ = run("/bin/kill", ["-USR1", "\(player.processIdentifier)"])
    Thread.sleep(forTimeInterval: 0.5)
    say("\(name): in the silence \(quiet); after it \(word(aggregate.listen(1)))")
    renew()
}

say("--- 3. two players at the same time")
let second = startPlayer(880)
renew()
say("both: \(word(aggregate.listen(1)))")
for (name, held) in [("440", player), ("880", second), ("440", player), ("880", second)] {
    hold([held.processIdentifier], 100)
    Thread.sleep(forTimeInterval: 0.7)
    let after = word(aggregate.listen(1))
    renew()
    say("the player of \(name) Hz held: \(after); a new aggregate: \(word(aggregate.listen(1)))")
}
second.terminate()
second.waitUntilExit()

say("--- 3. a second aggregate on the same tap, before the first one ends")
for round in 1 ... 4 {
    let dead = round > 2 ? endSound() : false
    guard let other = Aggregate(tapUID: tapUID, uid: newUID()) else { continue }
    Thread.sleep(forTimeInterval: 0.3)
    let both = "the first \(word(aggregate.listen(0.7))), the second \(word(other.listen(0.7)))"
    aggregate.stop()
    aggregate = other
    say("\(dead ? "dead" : "alive"): \(both); then the second alone \(word(aggregate.listen(1)))")
    if !hears(aggregate.listen(0.5)) { renew() }
}

say("--- 3. the two fixed names of the app, 30 times")
var failures = 0, took: [Double] = []
let names = ["probe.fixed.1", "probe.fixed.2"]
for _ in 1 ... 30 {
    let begin = Date()
    aggregate.stop()
    if let new = Aggregate(tapUID: tapUID, uid: names[0]) ?? Aggregate(tapUID: tapUID, uid: names[1]) { aggregate = new } else { failures += 1 }
    took.append(Date().timeIntervalSince(begin) * 1_000)
    Thread.sleep(forTimeInterval: 0.2)
}
say("\(failures) failed; milliseconds \(range(took)); then \(word(aggregate.listen(1)))")

// MARK: - 4. Does the caller hear a new aggregate?

say("--- 4. the sound of the call while aggregates come and go")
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
/// The places where the tone does not go on, in seconds.
func breaks(_ samples: [Float]) -> [Double] {
    let level = samples.map(abs).max() ?? 0
    guard samples.count > 4_800, level > 0.001 else { return [-1] }
    let cosine = Float(cos(2 * Double.pi * 440 / 48_000))
    var found: [Double] = [], last = -480
    for index in 2 ..< samples.count where abs(samples[index] - 2 * cosine * samples[index - 1] + samples[index - 2]) > 0.02 * level {
        if index - last > 480 { found.append(Double(index) / 48_000) }
        last = index
    }
    return found
}
let loop = Loop()
Thread.sleep(forTimeInterval: 1)
let works: [(String, () -> Void)] = [
    ("nothing", {}),
    ("a new aggregate on the same tap", {
        aggregate.stop()
        if let new = Aggregate(tapUID: tapUID, uid: newUID()) { aggregate = new }
    }),
    ("nothing", {}),
    ("a second aggregate, then the end of the first", {
        guard let new = Aggregate(tapUID: tapUID, uid: newUID()) else { return }
        Thread.sleep(forTimeInterval: 0.1)
        aggregate.stop()
        aggregate = new
    }),
    ("nothing", {}),
]
for (name, work) in works {
    _ = loop.take()
    for _ in 1 ... 45 {
        work()
        Thread.sleep(forTimeInterval: 1)
    }
    let heard = loop.take(), found = breaks(heard)
    say("45 times \(name): \(found.count) breaks in \(heard.count / 48_000) s, at \(found.prefix(12).map { String(format: "%.2f", $0) }); then \(word(aggregate.listen(1)))")
}

aggregate.stop()
AudioHardwareDestroyProcessTap(tapID)
player.terminate()
say("done")
