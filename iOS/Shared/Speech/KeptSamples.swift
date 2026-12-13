import Foundation

/// The audio of a dictation at 16 kHz, for Nano.
struct KeptSamples {
    private let resampler: StreamingResampler
    private(set) var samples: [Int16] = []

    init(sampleRate: Double) throws {
        resampler = try StreamingResampler(from: Int(sampleRate), to: CohereTranscribe.sampleRate)
    }

    /// Nano takes the whole dictation in one clip.
    var fitsNano: Bool { samples.count <= NanoModel.maxSamples }

    /// - Parameter piece: mono 16-bit samples at the rate of `init`.
    mutating func append(_ piece: Data) throws {
        let input = piece.withUnsafeBytes { bytes in
            bytes.bindMemory(to: Int16.self).map { Float($0) / 32_768 }
        }
        for value in try resampler.convert(input) {
            samples.append(Int16(min(max((value * 32_768).rounded(), -32_768), 32_767)))
        }
    }
}
