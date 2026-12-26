import CoreAudio
import Foundation

// Which properties AudioObjectHasProperty reports for the listeners of CoreAudioDeviceMonitor, and which notices a
// listener gets that is added without that question: at a change of the rate, and at a restart of the audio service.

setvbuf(stdout, nil, _IOLBF, 0)
let started = Date()
func say(_ text: String) { print(String(format: "%6.2f  ", Date().timeIntervalSince(started)) + text) }
let system = AudioObjectID(kAudioObjectSystemObject), queue = DispatchQueue(label: "notices")

func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

func name(_ device: AudioObjectID) -> String {
    var value: Unmanaged<CFString>?, size = UInt32(MemoryLayout<CFString?>.size), place = address(kAudioObjectPropertyName)
    AudioObjectGetPropertyData(device, &place, 0, nil, &size, &value)
    return value?.takeRetainedValue() as String? ?? "?"
}

func listen(_ object: AudioObjectID, _ objectName: String, _ properties: [(AudioObjectPropertySelector, String)], _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) {
    for (selector, property) in properties {
        var place = address(selector, scope)
        let has = AudioObjectHasProperty(object, &place)
        let status = AudioObjectAddPropertyListenerBlock(object, &place, queue) { _, _ in say("   notice: \(objectName), \(property)") }
        say("\(objectName), \(property): has property \(has), listener added \(status)")
    }
}

func setRate(_ device: AudioObjectID, _ hertz: Double) {
    var value = hertz, place = address(kAudioDevicePropertyNominalSampleRate)
    say("--- the rate becomes \(Int(hertz)), status \(AudioObjectSetPropertyData(device, &place, 0, nil, 8, &value))")
}

print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
listen(system, "system", [
    (kAudioHardwarePropertyDevices, "devices"), (kAudioHardwarePropertyDefaultInputDevice, "default input"),
    (kAudioHardwarePropertyDefaultOutputDevice, "default output"), (kAudioHardwarePropertyServiceRestarted, "service restarted"),
    (kAudioHardwarePropertyProcessInputMute, "process input mute"),
])
for device in CoreAudioDeviceCatalog.allDeviceIDs() {
    listen(device, name(device), [
        (kAudioDevicePropertyDeviceIsAlive, "alive"), (kAudioDevicePropertyNominalSampleRate, "rate"),
        (kAudioDevicePropertyDeviceHasChanged, "has changed"), (kAudioDevicePropertyIOStoppedAbnormally, "stopped abnormally"),
        (kAudioDeviceProcessorOverload, "overload"),
    ])
    listen(device, name(device), [
        (kAudioDevicePropertyNominalSampleRate, "rate in the input scope"),
        (kAudioDevicePropertyStreamConfiguration, "stream configuration in the input scope"),
    ], kAudioObjectPropertyScopeInput)
}

let route = try CoreAudioCaptureHardwareCatalog().resolveDeviceRoute(preferredInputDeviceID: nil)
say("the microphone is \(route.route.effectiveInputName)")
let track = MeetingMicCapture()
track.onEvent = { say("   event of the track: \($0)") }
do { try track.start() } catch { say("the track does not start: \(error)") }
sleep(3)
setRate(route.inputDeviceID, 24_000)
sleep(3)
setRate(route.inputDeviceID, 48_000)
sleep(3)
say("--- the audio service restarts")
let kill = Process()
kill.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
kill.arguments = ["-n", "/usr/bin/killall", "coreaudiod"]
try kill.run()
kill.waitUntilExit()
sleep(6)
say("END")
fflush(stdout)
_exit(0)
