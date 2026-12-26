import Accelerate
import Foundation

/// The features that the Cohere Transcribe encoder takes for one clip, as the model's feature
/// extractor computes them: preemphasis, a centered short-time Fourier transform with zero
/// padding, mel filters, log, then each mel bin set to mean 0 and standard deviation 1 over the
/// clip. The extractor drops the last frame, so this does too.
nonisolated final class LogMelFrontEnd {
    let bins: Int
    private let hop: Int
    private let preemphasis: Float
    private let fftSize: Int
    private let fftBins: Int
    /// The window over a whole FFT frame: a symmetric Hann window in the middle, zeros around it.
    private let window: [Float]
    /// `fftBins` rows of `bins` weights: the mel filters, transposed for one multiply per clip.
    private let filtersByFrequency: [Float]
    private let fft: vDSP.FFT<DSPSplitComplex>

    private static let logGuard: Float = 0x1p-24
    private static let deviationGuard: Float = 1e-5

    enum Failure: Error {
        case badSettings
    }

    /// - Parameter filters: `bins` rows of `fftSize / 2 + 1` weights.
    init(filters: [Float], bins: Int, fftSize: Int, windowLength: Int, hop: Int, preemphasis: Float) throws {
        guard fftSize > 0 else { throw Failure.badSettings }
        let log2Size = Int(log2(Double(fftSize)))
        guard 1 << log2Size == fftSize, (1 ... fftSize).contains(windowLength), hop > 0,
              filters.count == bins * (fftSize / 2 + 1),
              let fft = vDSP.FFT(log2n: vDSP_Length(log2Size), radix: .radix2, ofType: DSPSplitComplex.self)
        else { throw Failure.badSettings }
        self.bins = bins
        self.hop = hop
        self.preemphasis = preemphasis
        self.fftSize = fftSize
        fftBins = fftSize / 2 + 1
        self.fft = fft
        let left = (fftSize - windowLength) / 2
        var window = [Float](repeating: 0, count: fftSize)
        for index in 0 ..< windowLength {
            window[left + index] = Float(0.5 - 0.5 * cos(2 * Double.pi * Double(index) / Double(windowLength - 1)))
        }
        self.window = window
        var transposed = [Float](repeating: 0, count: filters.count)
        vDSP_mtrans(filters, 1, &transposed, 1, vDSP_Length(fftSize / 2 + 1), vDSP_Length(bins))
        filtersByFrequency = transposed
    }

    /// How many feature rows a clip of `sampleCount` samples gives.
    func frameCount(sampleCount: Int) -> Int {
        sampleCount / hop
    }

    /// One row of `bins` values for each `hop` samples, row after row. Nil for a clip with fewer
    /// than two rows, which has no standard deviation.
    func features(of samples: [Float]) -> [Float]? {
        let frames = frameCount(sampleCount: samples.count)
        guard frames >= 2 else { return nil }
        let power = powerSpectra(of: emphasized(samples), frames: frames)
        var mel = [Float](repeating: 0, count: frames * bins)
        mel.withUnsafeMutableBufferPointer { values in
            let base = values.baseAddress!
            vDSP_mmul(power, 1, filtersByFrequency, 1, base, 1, vDSP_Length(frames), vDSP_Length(bins), vDSP_Length(fftBins))
            var logGuard = Self.logGuard
            vDSP_vsadd(base, 1, &logGuard, base, 1, vDSP_Length(values.count))
            var count = Int32(values.count)
            vvlogf(base, base, &count)
        }
        normalize(&mel, frames: frames)
        return mel
    }

    private func emphasized(_ samples: [Float]) -> [Float] {
        var result = samples
        // result[i] = samples[i] - preemphasis * samples[i - 1], from the second sample on.
        samples.withUnsafeBufferPointer { source in
            result.withUnsafeMutableBufferPointer { target in
                guard let from = source.baseAddress, let to = target.baseAddress, samples.count > 1 else { return }
                var factor = -preemphasis
                vDSP_vsma(from, 1, &factor, from + 1, 1, to + 1, 1, vDSP_Length(samples.count - 1))
            }
        }
        return result
    }

    /// `frames` rows of `fftBins` powers. Frame `i` is centered on sample `i * hop`, with zeros
    /// outside the clip.
    private func powerSpectra(of signal: [Float], frames: Int) -> [Float] {
        var power = [Float](repeating: 0, count: frames * fftBins)
        var frame = [Float](repeating: 0, count: fftSize)
        let half = fftSize / 2
        var real = [Float](repeating: 0, count: half)
        var imaginary = [Float](repeating: 0, count: half)
        var outReal = [Float](repeating: 0, count: half)
        var outImaginary = [Float](repeating: 0, count: half)
        real.withUnsafeMutableBufferPointer { realIn in
            imaginary.withUnsafeMutableBufferPointer { imaginaryIn in
                outReal.withUnsafeMutableBufferPointer { realOut in
                    outImaginary.withUnsafeMutableBufferPointer { imaginaryOut in
                        var input = DSPSplitComplex(realp: realIn.baseAddress!, imagp: imaginaryIn.baseAddress!)
                        var output = DSPSplitComplex(realp: realOut.baseAddress!, imagp: imaginaryOut.baseAddress!)
                        for index in 0 ..< frames {
                            fill(&frame, from: signal, start: index * hop - half)
                            frame.withUnsafeBufferPointer { values in
                                values.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                                    vDSP_ctoz($0, 2, &input, 1, vDSP_Length(half))
                                }
                            }
                            fft.forward(input: input, output: &output)
                            power.withUnsafeMutableBufferPointer { rows in
                                store(output, into: rows.baseAddress! + index * fftBins)
                            }
                        }
                    }
                }
            }
        }
        return power
    }

    /// The windowed samples `start ..< start + fftSize` of `signal`, zero where they fall outside.
    private func fill(_ frame: inout [Float], from signal: [Float], start: Int) {
        let from = max(start, 0)
        let to = min(start + fftSize, signal.count)
        frame.withUnsafeMutableBufferPointer { values in
            vDSP.fill(&values, with: 0)
            guard from < to else { return }
            signal.withUnsafeBufferPointer { source in
                window.withUnsafeBufferPointer { weights in
                    let offset = from - start
                    vDSP_vmul(source.baseAddress! + from, 1, weights.baseAddress! + offset, 1,
                              values.baseAddress! + offset, 1, vDSP_Length(to - from))
                }
            }
        }
    }

    /// The forward real FFT returns twice each value. Its first element holds the zero frequency
    /// in the real part and the highest frequency in the imaginary part.
    private func store(_ spectrum: DSPSplitComplex, into row: UnsafeMutablePointer<Float>) {
        let half = fftSize / 2
        let zero = spectrum.realp[0] / 2
        let highest = spectrum.imagp[0] / 2
        withUnsafePointer(to: spectrum) { vDSP_zvmags($0, 1, row, 1, vDSP_Length(half)) }
        var quarter: Float = 0.25
        vDSP_vsmul(row, 1, &quarter, row, 1, vDSP_Length(half))
        row[0] = zero * zero
        row[half] = highest * highest
    }

    /// Each bin, over all frames: (value - mean) / (standard deviation + guard), with the
    /// standard deviation of a sample (divided by frames - 1).
    private func normalize(_ mel: inout [Float], frames: Int) {
        mel.withUnsafeMutableBufferPointer { values in
            let base = values.baseAddress!
            let stride = vDSP_Stride(bins)
            let count = vDSP_Length(frames)
            for bin in 0 ..< bins {
                let column = base + bin
                var mean: Float = 0
                vDSP_meanv(column, stride, &mean, count)
                var negativeMean = -mean
                vDSP_vsadd(column, stride, &negativeMean, column, stride, count)
                var squares: Float = 0
                vDSP_svesq(column, stride, &squares, count)
                var divisor = (squares / Float(frames - 1)).squareRoot() + Self.deviationGuard
                vDSP_vsdiv(column, stride, &divisor, column, stride, count)
            }
        }
    }
}
