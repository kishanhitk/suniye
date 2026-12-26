// mic: controls the test microphone "Test Voice".
//   mic voice off               stops the voice
//   mic running                 says whether an app reads the microphone
//   mic go <call.wav>           starts the voice and plays the call to the default output at the same moment, until both end
import AVFoundation
import CoreAudio
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("mic: \(message)\n".utf8))
    exit(1)
}

func testVoice() -> AudioObjectID {
    var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size)
    var devices = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &devices)
    for device in devices {
        var nameAddress = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        if AudioObjectGetPropertyData(device, &nameAddress, 0, nil, &nameSize, &name) == noErr,
           name?.takeRetainedValue() as String? == "Test Voice" {
            return device
        }
    }
    fail("no Test Voice device")
}

func setVoice(_ on: Bool) {
    var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
    var muted: UInt32 = on ? 0 : 1
    let status = AudioObjectSetPropertyData(testVoice(), &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &muted)
    guard status == noErr else { fail("mute not set: \(status)") }
}

func isRunning() -> Bool {
    var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var running: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    AudioObjectGetPropertyData(testVoice(), &address, 0, nil, &size, &running)
    return running != 0
}

func stamp() -> String {
    String(format: "%.3f", Date().timeIntervalSince1970)
}

let arguments = CommandLine.arguments
switch arguments.count > 1 ? arguments[1] : "" {
case "voice" where arguments.count > 2 && arguments[2] == "off":
    setVoice(false)
case "running":
    print(isRunning() ? "running" : "not running")
case "go" where arguments.count > 2:
    let player: AVAudioPlayer
    do {
        player = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: arguments[2]))
    } catch {
        fail("no call file: \(error)")
    }
    player.prepareToPlay()
    for signal in [SIGTERM, SIGINT] {
        Foundation.signal(signal) { _ in
            setVoice(false)
            exit(0)
        }
    }
    setVoice(true)
    player.play()
    print("voice and call started at \(stamp()); the call is \(String(format: "%.2f", player.duration)) s")
    fflush(stdout)
    while player.isPlaying {
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    }
    setVoice(false)
    print("call ended at \(stamp())")
default:
    fail("usage: mic voice off | mic running | mic go <call.wav>")
}
