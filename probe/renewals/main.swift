import AVFoundation
import CoreAudio
import Foundation

// While the call track of a recording gives only zeros, Suniye opens its audio device again every 10 s on macOS 26: up to
// 360 times in an hour. This probe opens it 600 times in a row on one process tap, as the app does, with its two fixed
// names. It shows what that costs: the memory and the threads of the audio service, the time of each opening, and
// whether the tap still hears the player, also after a hold of the player.

setvbuf(stdout, nil, _IOLBF, 0)
let began = Date()
func say(_ text: String) { print(String(format: "%7.2f  ", Date().timeIntervalSince(began)) + text) }

if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "player" {
    let engine = AVAudioEngine(), format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    var phase = 0.0
    let node = AVAudioSourceNode(format: format) { _, _, frames, list in
        for frame in 0 ..< Int(frames) {
            let value = Float(sin(phase)) * 0.2
            phase = (phase + 2 * Double.pi * 440 / 48_000).truncatingRemainder(dividingBy: 2 * Double.pi)
            for buffer in UnsafeMutableAudioBufferListPointer(list) { buffer.mData!.assumingMemoryBound(to: Float.self)[frame] = value }
        }
        return noErr
    }
    engine.attach(node)
    engine.connect(node, to: engine.mainMixerNode, format: format)
    try engine.start()
    dispatchMain()
}

func output(_ path: String, _ arguments: [String]) -> String {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardOutput = pipe
    try? process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

let system = AudioObjectID(kAudioObjectSystemObject)
func count(_ selector: AudioObjectPropertySelector) -> Int {
    var place = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    return AudioObjectGetPropertyDataSize(system, &place, 0, nil, &size) == noErr ? Int(size) / 4 : -1
}

func service() -> String {
    let pid = output("/usr/bin/pgrep", ["-x", "coreaudiod"])
    let memory = output("/bin/ps", ["-o", "rss=", "-p", pid]), threads = output("/bin/ps", ["-M", "-p", pid]).split(separator: "\n").count - 1
    return "coreaudiod \((Int(memory) ?? 0) / 1024) MB, \(threads) threads; \(count(kAudioHardwarePropertyDevices)) devices, \(count(kAudioHardwarePropertyTapList)) taps"
}

final class Device {
    static let names = ["dev.suniye.probe.system-audio", "dev.suniye.probe.system-audio.2"]
    private(set) var id = AudioObjectID(0)
    private var proc: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "device", qos: .userInteractive), lock = NSLock()
    private var peak: Float = 0, frames = 0

    init?(_ tap: String) {
        var status: OSStatus = 0
        for name in Self.names where id == 0 {
            let form: [String: Any] = [
                kAudioAggregateDeviceNameKey: "probe", kAudioAggregateDeviceUIDKey: name, kAudioAggregateDeviceIsPrivateKey: 1,
                kAudioAggregateDeviceIsStackedKey: 0, kAudioAggregateDeviceTapAutoStartKey: 0,
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tap, kAudioSubTapDriftCompensationKey: 1]],
            ]
            status = AudioHardwareCreateAggregateDevice(form as CFDictionary, &id)
        }
        guard id != 0 else { say("!! no device: \(status)"); return nil }
        status = AudioDeviceCreateIOProcIDWithBlock(&proc, id, queue) { [weak self] _, input, _, _, _ in
            guard let self, let buffer = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)).first, let data = buffer.mData else { return }
            let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: Int(buffer.mDataByteSize) / 4)
            lock.lock()
            peak = max(peak, samples.reduce(0) { max($0, abs($1)) })
            frames += samples.count
            lock.unlock()
        }
        guard status == noErr, AudioDeviceStart(id, proc) == noErr else { say("!! the device does not start"); return nil }
    }

    func close() {
        AudioDeviceStop(id, proc)
        if let proc { AudioDeviceDestroyIOProcID(id, proc) }
        AudioHardwareDestroyAggregateDevice(id)
    }

    /// Waits for the first sound: its delay in ms, or nil after 1 s.
    func firstSound() -> Double? {
        let start = Date()
        while Date().timeIntervalSince(start) < 1 {
            lock.lock()
            let heard = peak > 0.01
            lock.unlock()
            if heard { return Date().timeIntervalSince(start) * 1000 }
            usleep(2_000)
        }
        return nil
    }
}

let player = Process()
player.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
player.arguments = ["player"]
try player.run()
sleep(2)

let form = CATapDescription(monoGlobalTapButExcludeProcesses: [])
form.uuid = UUID()
form.isPrivate = true
form.muteBehavior = .unmuted
var tap = AudioObjectID(0)
guard AudioHardwareCreateProcessTap(form, &tap) == noErr, var device = Device(form.uuid.uuidString) else { exit(1) }
say("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
guard device.firstSound() != nil else { say("!! no sound at the start: the permission is missing"); exit(1) }
say("start: \(service())")

var opening: [Double] = [], sound: [Double] = [], failed = 0, dead = 0, repaired = 0
for turn in 1 ... 600 {
    // Every tenth time the player is late first, so the device goes silent, and the next one must hear it again.
    if turn % 10 == 0 {
        kill(player.processIdentifier, SIGSTOP)
        usleep(100_000)
        kill(player.processIdentifier, SIGCONT)
        dead += 1
    }
    let start = Date()
    device.close()
    guard let new = Device(form.uuid.uuidString) else { failed += 1; sleep(1); continue }
    device = new
    opening.append(Date().timeIntervalSince(start) * 1000)
    if let delay = device.firstSound() {
        sound.append(delay)
        if turn % 10 == 0 { repaired += 1 }
    } else {
        failed += 1
        say("!! no sound after opening \(turn)")
    }
    if turn % 100 == 0 {
        let (a, b) = (opening.sorted(), sound.sorted())
        say("\(turn) openings: \(failed) failed, sound again after \(repaired) of \(dead) holds; close and open \(Int(a[a.count / 2])) ms, at most \(Int(a.last!)); then the first sound \(b.isEmpty ? "never" : "\(Int(b[b.count / 2])) ms, at most \(Int(b.last!))"); \(service())")
        opening = []
        sound = []
    }
}
device.close()
AudioHardwareDestroyProcessTap(tap)
sleep(2)
say("end: \(service())")
player.terminate()
