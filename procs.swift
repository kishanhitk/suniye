// procs: the processes in the Core Audio process list, with their input and output state. For a disposable machine.
import CoreAudio
import Darwin

func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
}
func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
    var a = address(selector), value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(object, &a, 0, nil, &size, &value) == noErr ? value : nil
}
var a = address(kAudioHardwarePropertyProcessObjectList), size: UInt32 = 0
AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size)
var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &objects)
func devices(_ object: AudioObjectID, _ scope: AudioObjectPropertyScope) -> String {
    var a = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyDevices, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(object, &a, 0, nil, &size) == noErr else { return "?" }
    var list = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(object, &a, 0, nil, &size, &list) == noErr else { return "?" }
    return list.map(String.init).joined(separator: ",")
}
for object in objects {
    var pa = address(kAudioProcessPropertyPID), pid: pid_t = 0, ps = UInt32(MemoryLayout<pid_t>.size)
    AudioObjectGetPropertyData(object, &pa, 0, nil, &ps, &pid)
    var ba = address(kAudioProcessPropertyBundleID), bundle: Unmanaged<CFString>?, bs = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    let id = AudioObjectGetPropertyData(object, &ba, 0, nil, &bs, &bundle) == noErr ? (bundle?.takeRetainedValue() as String? ?? "") : "?"
    var name = [CChar](repeating: 0, count: 256)
    proc_name(pid, &name, 256)
    let input = uint32(object, kAudioProcessPropertyIsRunningInput).map(String.init) ?? "?"
    let output = uint32(object, kAudioProcessPropertyIsRunningOutput).map(String.init) ?? "?"
    guard input == "1" || output == "1" else { continue }
    print("\(object) pid \(pid) \(String(cString: name)) bundle '\(id)' input \(input) output \(output) devices in [\(devices(object, kAudioObjectPropertyScopeInput))] out [\(devices(object, kAudioObjectPropertyScopeOutput))]")
}
