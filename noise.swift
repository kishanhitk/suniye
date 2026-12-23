// noise <name of an output device>: plays the quiet noise of a room into it until it is killed. For a disposable machine.
import AVFoundation
import CoreAudio

func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T) -> Bool {
    var place = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size = UInt32(MemoryLayout<T>.size)
    return AudioObjectGetPropertyData(object, &place, 0, nil, &size, &value) == noErr
}

func devices() -> [AudioObjectID] {
    var place = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &place, 0, nil, &size)
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &place, 0, nil, &size, &ids)
    return ids
}

let wanted = CommandLine.arguments[1]
let found = devices().first {
    var name: Unmanaged<CFString>?
    return read($0, kAudioObjectPropertyName, &name) && name?.takeRetainedValue() as String? == wanted
}
guard var device = found else { fatalError("no device \(wanted)") }
let engine = AVAudioEngine(), format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
let noise = AVAudioSourceNode(format: format) { _, _, frames, list in
    for buffer in UnsafeMutableAudioBufferListPointer(list) {
        let samples = buffer.mData!.assumingMemoryBound(to: Float.self)
        // About -48 dBFS.
        for i in 0 ..< Int(frames) { samples[i] = Float.random(in: -0.007 ... 0.007) }
    }
    return noErr
}
let status = AudioUnitSetProperty(engine.outputNode.audioUnit!, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, UInt32(MemoryLayout<AudioObjectID>.size))
guard status == noErr else { fatalError("the device cannot be used (status \(status))") }
engine.attach(noise)
engine.connect(noise, to: engine.mainMixerNode, format: format)
try engine.start()
print("noise into \(wanted)")
RunLoop.main.run()
