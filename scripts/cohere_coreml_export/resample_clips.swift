// Writes each mono WAV clip as raw float32 samples at 16 kHz (<name>.f32), resampled by
// the app's AudioResampler, so that a check decodes the samples the Mac engines decode.
//
//     swiftc -O -parse-as-library resample_clips.swift ../../Suniye/SpeechModels/Engines/AudioResampler.swift -o resample_clips
//     ./resample_clips <output folder> <clip.wav> [<clip.wav> ...]
import AVFoundation
import Foundation

struct Failure: Error, CustomStringConvertible {
    let description: String
}

@main
enum ResampleClips {
    static func read(_ url: URL) throws -> (samples: [Float], rate: Int) {
        let file = try AVAudioFile(forReading: url)
        guard file.processingFormat.channelCount == 1 else {
            throw Failure(description: "\(url.lastPathComponent) is not mono")
        }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw Failure(description: "no buffer for \(url.lastPathComponent)")
        }
        try file.read(into: buffer)
        return (try AudioResampler.monoSamples(of: buffer), Int(file.processingFormat.sampleRate))
    }

    static func main() throws {
        let arguments = CommandLine.arguments.dropFirst()
        guard let folder = arguments.first, arguments.count > 1 else {
            FileHandle.standardError.write(Data("usage: resample_clips <output folder> <clip.wav>...\n".utf8))
            exit(2)
        }
        let output = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for path in arguments.dropFirst() {
            let clip = URL(fileURLWithPath: path)
            let (samples, rate) = try read(clip)
            let resampled = try AudioResampler.resample(samples, from: rate, to: 16_000)
            let target = output.appendingPathComponent(clip.deletingPathExtension().lastPathComponent + ".f32")
            try resampled.withUnsafeBytes { Data($0) }.write(to: target)
        }
        print("wrote \(arguments.count - 1) clips to \(output.path)")
    }
}
