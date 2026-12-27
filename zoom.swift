// A fake call: it holds the microphone and plays files, as a call app does. Suniye takes the name of the call from the
// name of this program. It ends with the last file. With HOLD_SECONDS, the call goes silent after the last file: its
// sound output stops, it keeps the microphone, and it ends after that many seconds.
import AVFoundation

setvbuf(stdout, nil, _IOLBF, 0)
func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID {
    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var device = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
    return device
}

let files = try CommandLine.arguments.dropFirst().map { try AVAudioFile(forReading: URL(fileURLWithPath: $0)) }
let hold = Double(ProcessInfo.processInfo.environment["HOLD_SECONDS"] ?? "") ?? 0
var engine: AVAudioEngine? = AVAudioEngine()
let player = AVAudioPlayerNode()
var microphone: AudioUnit?

engine!.attach(player)
engine!.connect(player, to: engine!.mainMixerNode, format: files[0].processingFormat)
if hold <= 0 {
    engine!.inputNode.installTap(onBus: 0, bufferSize: 4_096, format: nil) { _, _ in }
} else {
    // The microphone through a HAL unit with its output off, so that the process runs no output after the engine stops.
    var description = AudioComponentDescription(
        componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
        componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
    guard let component = AudioComponentFindNext(nil, &description) else { fatalError("no HAL unit") }
    var made = AudioComponentInstanceNew(component, &microphone)
    guard made == noErr, let microphone else { fatalError("no HAL unit: \(made)") }
    func set<T>(_ property: AudioUnitPropertyID, _ scope: AudioUnitScope, _ element: AudioUnitElement, _ value: T) {
        var value = value
        let status = AudioUnitSetProperty(microphone, property, scope, element, &value, UInt32(MemoryLayout<T>.size))
        guard status == noErr else { fatalError("HAL unit property \(property): \(status)") }
    }
    set(kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, UInt32(1))
    set(kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, UInt32(0))
    set(kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, defaultDevice(kAudioHardwarePropertyDefaultInputDevice))
    made = AudioUnitInitialize(microphone)
    guard made == noErr else { fatalError("the HAL unit did not initialize: \(made)") }
    made = AudioOutputUnitStart(microphone)
    guard made == noErr else { fatalError("the microphone did not start: \(made)") }
}
try engine!.start()
files.dropLast().forEach { player.scheduleFile($0, at: nil) }
player.scheduleFile(files[files.count - 1], at: nil, completionCallbackType: .dataPlayedBack) { _ in
    guard hold > 0 else { exit(0) }
    DispatchQueue.main.async {
        engine?.stop()
        engine = nil
        print("the sound stopped")
        DispatchQueue.main.asyncAfter(deadline: .now() + hold) { exit(0) }
    }
}
player.play()
print("the call started; default input \(defaultDevice(kAudioHardwarePropertyDefaultInputDevice)), output \(defaultDevice(kAudioHardwarePropertyDefaultOutputDevice))")
RunLoop.main.run()
