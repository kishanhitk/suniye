// A fake call: it holds the microphone and plays files, as a call app does. Suniye takes the name of the call from the
// name of this program. It ends with the last file. With HOLD_SECONDS, the call goes silent after the last file: its
// sound output stops, it keeps the microphone, and it ends after that many seconds.
import AVFoundation

setvbuf(stdout, nil, _IOLBF, 0)
let files = try CommandLine.arguments.dropFirst().map { try AVAudioFile(forReading: URL(fileURLWithPath: $0)) }
let hold = Double(ProcessInfo.processInfo.environment["HOLD_SECONDS"] ?? "") ?? 0
var engine: AVAudioEngine? = AVAudioEngine()
let player = AVAudioPlayerNode()
var queue: AudioQueueRef?

engine!.attach(player)
engine!.connect(player, to: engine!.mainMixerNode, format: files[0].processingFormat)
if hold <= 0 {
    engine!.inputNode.installTap(onBus: 0, bufferSize: 4_096, format: nil) { _, _ in }
} else {
    // The microphone through an audio queue, so that the engine that plays can stop while the input runs on.
    var format = AudioStreamBasicDescription(
        mSampleRate: 16_000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
        mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
    let made = AudioQueueNewInput(&format, { _, queue, buffer, _, _, _ in AudioQueueEnqueueBuffer(queue, buffer, 0, nil) }, nil, nil, nil, 0, &queue)
    guard made == noErr, let queue else { fatalError("no microphone queue: \(made)") }
    for _ in 0..<3 {
        var buffer: AudioQueueBufferRef?
        AudioQueueAllocateBuffer(queue, 3_200, &buffer)
        if let buffer { AudioQueueEnqueueBuffer(queue, buffer, 0, nil) }
    }
    let started = AudioQueueStart(queue, nil)
    guard started == noErr else { fatalError("the microphone queue did not start: \(started)") }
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
print("the call started")
RunLoop.main.run()
