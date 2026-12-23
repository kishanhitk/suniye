import AVFoundation
import CoreAudio
import Foundation

// Which Core Audio calls wait while macOS asks for the permission to record system audio.
// A line "> name" is the start of a call, "name: ..." its result. While the question is open, "them: start 1" waits all
// the time. The calls start 0.3 s apart, and the calls on the own device of the call track come last, so that a call
// that waits there cannot hold the others.

setvbuf(stdout, nil, _IOLBF, 0)
let started = ProcessInfo.processInfo.systemUptime
func now() -> Double { ProcessInfo.processInfo.systemUptime - started }
func say(_ text: String) { print(String(format: "%7.3f  ", now()) + text) }

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func with<R>(_ body: (inout T) -> R) -> R { lock.withLock { body(&value) } }
}

typealias Call = (name: String, work: () -> String)

/// Runs `work` on a thread of its own and says how long it took.
func timed(_ name: String, _ work: @escaping () -> String) {
    Thread.detachNewThread {
        let start = now(), isDone = Box(false)
        say("> \(name)")
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if !isDone.with({ $0 }) { say("\(name): NO ANSWER after 2 s") }
        }
        let result = work()
        isDone.with { $0 = true }
        say("\(name): \(Int((now() - start) * 1000)) ms  \(result)")
    }
}

func run(_ phase: String, _ calls: [Call]) {
    for call in calls {
        timed("\(phase): \(call.name)", call.work)
        Thread.sleep(forTimeInterval: 0.3)
    }
}

func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

let system = AudioObjectID(kAudioObjectSystemObject)

func number(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String {
    var value: UInt32 = 0, size = UInt32(4), place = address(selector)
    let status = AudioObjectGetPropertyData(object, &place, 0, nil, &size, &value)
    return status == noErr ? "\(value)" : "status \(status)"
}

func text(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String {
    var value: Unmanaged<CFString>?, size = UInt32(MemoryLayout<CFString?>.size), place = address(selector)
    let status = AudioObjectGetPropertyData(object, &place, 0, nil, &size, &value)
    return status == noErr ? (value?.takeRetainedValue() as String? ?? "nil") : "status \(status)"
}

func objects(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
    var size: UInt32 = 0, place = address(selector)
    guard AudioObjectGetPropertyDataSize(system, &place, 0, nil, &size) == noErr else { return [] }
    var list = [AudioObjectID](repeating: 0, count: Int(size) / 4)
    guard AudioObjectGetPropertyData(system, &place, 0, nil, &size, &list) == noErr else { return [] }
    return Array(list.prefix(Int(size) / 4))
}

func translate(_ uid: String) -> AudioObjectID {
    var name = uid as CFString, object = AudioObjectID(0), size = UInt32(4), place = address(kAudioHardwarePropertyTranslateUIDToDevice)
    let status = withUnsafeMutablePointer(to: &name) {
        AudioObjectGetPropertyData(system, &place, UInt32(MemoryLayout<CFString>.size), $0, &size, &object)
    }
    return status == noErr ? object : 0
}

/// The last answers of the system object, and the devices before the call track started.
let devices = Box<[AudioObjectID]>([]), own = Box<[AudioObjectID]>([]), first = Box<[AudioObjectID]?>(nil)

/// The devices of the call track. When their UIDs get no answer: the devices that are new since the start.
func ownDevices() -> [AudioObjectID] {
    let found = own.with { $0 }
    guard found.isEmpty, let first = first.with({ $0 }) else { return found }
    return devices.with { $0 }.filter { !first.contains($0) }
}

func otherDevices() -> [AudioObjectID] {
    let known = ownDevices()
    return devices.with { $0 }.filter { !known.contains($0) }
}

/// What the app asks at a change of the devices, in the call detector and at the start of a dictation.
let generalCalls: [Call] = [
    ("system object, own devices by UID", {
        let found = SystemAudioTap.aggregateUIDs.map(translate)
        own.with { $0 = found.filter { $0 != 0 } }
        return "\(found)"
    }),
    ("system object, list of devices", {
        let list = objects(kAudioHardwarePropertyDevices)
        devices.with { $0 = list }
        return "\(list)"
    }),
    ("system object, default input", { number(system, kAudioHardwarePropertyDefaultInputDevice) }),
    ("system object, default output", { number(system, kAudioHardwarePropertyDefaultOutputDevice) }),
    ("processes that use the microphone", {
        let list = objects(kAudioHardwarePropertyProcessObjectList)
        let recording = list.filter { number($0, kAudioProcessPropertyIsRunningInput) == "1" }.map { text($0, kAudioProcessPropertyBundleID) }
        return "\(list.count) processes, \(recording)"
    }),
    ("the app's list of microphones", { "\(CoreAudioDeviceCatalog.availableInputDevices().map(\.name))" }),
    ("the app's choice of the microphone", {
        (try? CoreAudioCaptureHardwareCatalog().resolveDeviceRoute(preferredInputDeviceID: nil))?.route.effectiveInputName ?? "none"
    }),
]

func deviceCalls(_ device: AudioObjectID) -> [Call] {
    [
        ("device \(device), name", { text(device, kAudioObjectPropertyName) }),
        ("device \(device), UID", { text(device, kAudioDevicePropertyDeviceUID) }),
        ("device \(device), transport", { number(device, kAudioDevicePropertyTransportType) }),
        ("device \(device), alive", { number(device, kAudioDevicePropertyDeviceIsAlive) }),
        ("device \(device), listener", {
            var place = address(kAudioDevicePropertyDeviceIsAlive)
            let block: AudioObjectPropertyListenerBlock = { _, _ in }
            let added = AudioObjectAddPropertyListenerBlock(device, &place, .global(), block)
            return "added \(added) removed \(AudioObjectRemovePropertyListenerBlock(device, &place, .global(), block))"
        }),
        ("device \(device), input channels", { "\(CoreAudioDeviceCatalog.inputChannelCount(for: device))" }),
    ]
}

/// Opens the microphone as a dictation does, waits for its first data, and closes it. Then a feedback sound.
func dictationCalls(_ route: CoreAudioRouteResolution) -> [Call] {
    [
        ("a second capture of the microphone", {
            guard let drain = try? AudioRingDrain(queue: .global()) else { return "no ring" }
            let begin = now()
            do {
                let plan = AudioCapturePolicy.primaryPlan(for: route.route, echoCancellationEnabled: false)
                let start = try DefaultAudioCaptureDriverFactory().startDriver(for: plan, inputDeviceID: route.inputDeviceID, ring: drain.ring) {}
                let opened = now()
                var samples = 0
                while samples == 0, now() - opened < 5 { drain.read { samples += $0.count; return true }; usleep(5_000) }
                let heard = now()
                start.driver.stop()
                return String(format: "open %.0f ms, first data after %.0f ms (%d), stop %.0f ms", (opened - begin) * 1000, (heard - opened) * 1000, samples, (now() - heard) * 1000)
            } catch { return "\(error)" }
        }),
        ("a feedback sound", {
            guard let sound = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: "/System/Library/Sounds/Tink.aiff")) else { return "no sound" }
            sound.volume = 0
            return "play returned \(sound.play())"
        }),
    ]
}

final class Track {
    let name: String, source: MeetingAudioSource
    private let counts = Box((second: 0, total: 0))
    init(_ name: String, _ source: MeetingAudioSource) {
        self.name = name; self.source = source
        source.onSamples = { [counts] samples in counts.with { $0.second += samples.count; $0.total += samples.count } }
        source.onEvent = { say("\(name) track: event \($0)") }
    }
    func start(_ title: String) {
        timed("\(name): \(title)") { do { try self.source.start(); return "ok" } catch { return "\(error)" } }
    }
    func stop() { timed("\(name): stop") { self.source.stop(); return "" } }
    func perSecond() -> Int { counts.with { let n = $0.second; $0.second = 0; return n } }
    var total: Int { counts.with { $0.total } }
}

let allowed = DispatchSemaphore(value: 0)
AVCaptureDevice.requestAccess(for: .audio) { say("microphone allowed: \($0)"); allowed.signal() }
allowed.wait()

Thread.detachNewThread {
    let route: CoreAudioRouteResolution
    do { route = try CoreAudioCaptureHardwareCatalog().resolveDeviceRoute(preferredInputDeviceID: nil) } catch { say("no microphone \(error)"); exit(1) }
    let you = Track("you", MeetingMicCapture()), them = Track("them", SystemAudioTap()), again = Track("again", SystemAudioTap())
    let ticker = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "ticker", qos: .userInteractive))
    ticker.schedule(deadline: .now() + 1, repeating: 1)
    ticker.setEventHandler { say("samples in the last second: you \(you.perSecond()), them \(them.perSecond()), again \(again.perSecond())") }
    ticker.resume()

    say("--- before")
    you.start("start")
    Thread.sleep(forTimeInterval: 2)
    run("before", generalCalls); run("before", otherDevices().flatMap(deviceCalls)); run("before", dictationCalls(route))
    first.with { $0 = devices.with { $0 } }
    Thread.sleep(forTimeInterval: 3)

    say("--- the question is open")
    them.start("start 1")
    Thread.sleep(forTimeInterval: 2)
    run("open", generalCalls); run("open", otherDevices().flatMap(deviceCalls)); run("open", dictationCalls(route))
    Thread.sleep(forTimeInterval: 5)
    you.stop()
    Thread.sleep(forTimeInterval: 3)
    you.start("start again")
    Thread.sleep(forTimeInterval: 3)

    let hidden = ownDevices()
    say("--- the question is open, the own devices \(hidden)")
    run("open", hidden.flatMap(deviceCalls))
    Thread.sleep(forTimeInterval: 35)

    // Does the end of the own device end the call that waits?
    timed("destroy the own device") {
        hidden.isEmpty ? "no own device known" : hidden.map { "device \($0) status \(AudioHardwareDestroyAggregateDevice($0))" }.joined(separator: ", ")
    }
    Thread.sleep(forTimeInterval: 10)
    say("--- a second start, with a new source")
    again.start("start")
    Thread.sleep(forTimeInterval: 5)
    say("ANSWER NOW")
    Thread.sleep(forTimeInterval: 25)

    say("--- after the answer")
    run("after", generalCalls); run("after", otherDevices().flatMap(deviceCalls)); run("after", ownDevices().flatMap(deviceCalls))
    Thread.sleep(forTimeInterval: 2)
    again.stop(); you.stop()
    Thread.sleep(forTimeInterval: 3)
    say("samples: you \(you.total), them \(them.total), again \(again.total)")
    say("END")
    // Not exit(): a call that still waits must not hold the end.
    fflush(stdout)
    _exit(0)
}
RunLoop.main.run()
