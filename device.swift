// device: shows the default audio devices, or sets the sample rate of the default microphone. For a disposable machine.
import CoreAudio
import Foundation

func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
}

func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ start: T) -> T {
    var value = start, size = UInt32(MemoryLayout<T>.size), place = address(selector)
    _ = AudioObjectGetPropertyData(object, &place, 0, nil, &size, &value)
    return value
}

func name(_ object: AudioObjectID) -> String {
    var value: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size), place = address(kAudioObjectPropertyName)
    guard AudioObjectGetPropertyData(object, &place, 0, nil, &size, &value) == noErr, let value else { return "?" }
    return value.takeRetainedValue() as String
}

let system = AudioObjectID(kAudioObjectSystemObject)
let microphone = read(system, kAudioHardwarePropertyDefaultInputDevice, AudioObjectID(0))
let output = read(system, kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0))
if CommandLine.arguments.count > 1, var hertz = Float64(CommandLine.arguments[1]) {
    var place = address(kAudioDevicePropertyNominalSampleRate)
    let status = AudioObjectSetPropertyData(microphone, &place, 0, nil, UInt32(MemoryLayout<Float64>.size), &hertz)
    if status != noErr { print("!! the rate did not change (status \(status))") }
    usleep(300_000)
}
for (role, device) in [("microphone", microphone), ("output", output)] {
    print("\(role): \(name(device)) at \(Int(read(device, kAudioDevicePropertyNominalSampleRate, Float64(0)))) Hz", terminator: "; ")
}
print()
