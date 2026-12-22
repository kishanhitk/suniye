// A fake call: it holds the microphone and plays files, as a call app does. Suniye takes the name of the call from the
// name of this program. It ends with the last file.
import AVFoundation

let files = try CommandLine.arguments.dropFirst().map { try AVAudioFile(forReading: URL(fileURLWithPath: $0)) }
let engine = AVAudioEngine(), player = AVAudioPlayerNode()
engine.attach(player)
engine.connect(player, to: engine.mainMixerNode, format: files[0].processingFormat)
engine.inputNode.installTap(onBus: 0, bufferSize: 4_096, format: nil) { _, _ in }
try engine.start()
files.dropLast().forEach { player.scheduleFile($0, at: nil) }
player.scheduleFile(files[files.count - 1], at: nil, completionCallbackType: .dataPlayedBack) { _ in exit(0) }
player.play()
print("the call started")
RunLoop.main.run()
