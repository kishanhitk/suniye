// A fake call: it holds the microphone and plays files, as a call app does. Suniye takes the name of the call from the
// name of this program. It ends with the last file. With HOLD_SECONDS, the call goes silent after the last file: its
// sound output stops, it keeps the microphone, and it ends after that many seconds.
import AVFoundation

setvbuf(stdout, nil, _IOLBF, 0)

let paths = Array(CommandLine.arguments.dropFirst())
let hold = Double(ProcessInfo.processInfo.environment["HOLD_SECONDS"] ?? "") ?? 0

if hold <= 0 {
    let files = try paths.map { try AVAudioFile(forReading: URL(fileURLWithPath: $0)) }
    let engine = AVAudioEngine(), player = AVAudioPlayerNode()
    engine.attach(player)
    engine.connect(player, to: engine.mainMixerNode, format: files[0].processingFormat)
    engine.inputNode.installTap(onBus: 0, bufferSize: 4_096, format: nil) { _, _ in }
    try engine.start()
    files.dropLast().forEach { player.scheduleFile($0, at: nil) }
    player.scheduleFile(files[files.count - 1], at: nil, completionCallbackType: .dataPlayedBack) { _ in exit(0) }
    player.play()
} else {
    // The microphone through an audio queue, which has no output; the sound through players, which stop.
    var format = AudioStreamBasicDescription(
        mSampleRate: 16_000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
        mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
    var queue: AudioQueueRef?
    let made = AudioQueueNewInput(&format, { _, queue, buffer, _, _, _ in AudioQueueEnqueueBuffer(queue, buffer, 0, nil) }, nil, nil, nil, 0, &queue)
    guard made == noErr, let queue else { fatalError("no microphone queue: \(made)") }
    for _ in 0..<3 {
        var buffer: AudioQueueBufferRef?
        AudioQueueAllocateBuffer(queue, 3_200, &buffer)
        if let buffer { AudioQueueEnqueueBuffer(queue, buffer, 0, nil) }
    }
    let started = AudioQueueStart(queue, nil)
    guard started == noErr else { fatalError("the microphone queue did not start: \(started)") }
    let players = try paths.map { try AVAudioPlayer(contentsOf: URL(fileURLWithPath: $0)) }
    func play(_ index: Int) {
        guard index < players.count else {
            players.forEach { $0.stop() }
            print("the sound stopped")
            DispatchQueue.main.asyncAfter(deadline: .now() + hold) { exit(0) }
            return
        }
        players[index].play()
        DispatchQueue.main.asyncAfter(deadline: .now() + players[index].duration) { play(index + 1) }
    }
    play(0)
}
print("the call started")
RunLoop.main.run()
