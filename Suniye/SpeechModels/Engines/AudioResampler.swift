import AVFoundation

/// Audio buffer helpers (build, convert, split) for engines whose model wants a
/// fixed input format while capture runs at the device's native rate.
nonisolated enum AudioResampler {
    struct ResampleError: LocalizedError {
        var errorDescription: String? {
            "Failed to resample audio"
        }
    }

    /// Mono float32 PCM buffer holding `samples`; `nil` only if AVFoundation rejects the format.
    static func monoBuffer(_ samples: [Float], sampleRate: Int) -> AVAudioPCMBuffer? {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate), channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else {
            return nil
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress {
                buffer.floatChannelData?[0].update(from: base, count: samples.count)
            }
        }
        return buffer
    }

    /// `buffer` copied into consecutive buffers of at most `maxFrames` frames each;
    /// `nil` only if AVFoundation rejects the format.
    static func split(_ buffer: AVAudioPCMBuffer, maxFrames: AVAudioFrameCount) -> [AVAudioPCMBuffer]? {
        let bytesPerFrame = Int(buffer.format.streamDescription.pointee.mBytesPerFrame)
        let source = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        var chunks: [AVAudioPCMBuffer] = []
        for start in stride(from: 0, to: buffer.frameLength, by: Int(maxFrames)) {
            let count = min(maxFrames, buffer.frameLength - start)
            guard let chunk = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: count) else {
                return nil
            }
            chunk.frameLength = count
            for (sourceData, chunkData) in zip(source, UnsafeMutableAudioBufferListPointer(chunk.mutableAudioBufferList)) {
                guard let from = sourceData.mData, let to = chunkData.mData else {
                    return nil
                }
                to.copyMemory(from: from.advanced(by: Int(start) * bytesPerFrame), byteCount: Int(count) * bytesPerFrame)
            }
            chunks.append(chunk)
        }
        return chunks
    }

    /// Converts a whole buffer (rate and/or layout) in a single pass.
    static func convert(_ source: AVAudioPCMBuffer, to targetFormat: AVAudioFormat) throws -> AVAudioPCMBuffer {
        guard let converter = AVAudioConverter(from: source.format, to: targetFormat) else {
            throw ResampleError()
        }
        return try convert(source, with: converter, then: .endOfStream)
    }

    /// Gives `converter` the whole `source`, then `then`: `.endOfStream`
    /// flushes the converter, and `.noDataNow` keeps its state for the next
    /// piece of a stream.
    static func convert(
        _ source: AVAudioPCMBuffer,
        with converter: AVAudioConverter,
        then: AVAudioConverterInputStatus
    ) throws -> AVAudioPCMBuffer {
        // A ~100 ms margin covers the resampler's filter delay, so one pass
        // gives all the output without dropping tail frames.
        let ratio = converter.outputFormat.sampleRate / source.format.sampleRate
        let capacity = AVAudioFrameCount((Double(source.frameLength) * ratio).rounded(.up))
            + AVAudioFrameCount(converter.outputFormat.sampleRate / 10) + 1
        guard let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else {
            throw ResampleError()
        }
        var providedInput = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
            if providedInput {
                inputStatus.pointee = then
                return nil
            }
            providedInput = true
            inputStatus.pointee = .haveData
            return source
        }
        guard status != .error, conversionError == nil else {
            throw ResampleError()
        }
        return output
    }

    static func monoSamples(of buffer: AVAudioPCMBuffer) throws -> [Float] {
        guard let channel = buffer.floatChannelData?[0] else {
            throw ResampleError()
        }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }

    static func resample(_ samples: [Float], from sourceRate: Int, to targetRate: Int) throws -> [Float] {
        guard sourceRate != targetRate, !samples.isEmpty else {
            return samples
        }
        guard let source = monoBuffer(samples, sampleRate: sourceRate),
              let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(targetRate), channels: 1, interleaved: false) else {
            throw ResampleError()
        }
        return try monoSamples(of: convert(source, to: targetFormat))
    }
}

/// Converts a live mono stream to another rate piece by piece. The converter
/// keeps its filter state from one piece to the next, so the pieces join
/// without a seam. Not thread-safe.
nonisolated final class StreamingResampler {
    private let converter: AVAudioConverter?
    private let sourceRate: Int

    init(from sourceRate: Int, to targetRate: Int) throws {
        self.sourceRate = sourceRate
        guard sourceRate != targetRate else {
            converter = nil
            return
        }
        guard let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sourceRate), channels: 1, interleaved: false),
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(targetRate), channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: source, to: target) else {
            throw AudioResampler.ResampleError()
        }
        self.converter = converter
    }

    func convert(_ samples: [Float]) throws -> [Float] {
        guard let converter, !samples.isEmpty else {
            return samples
        }
        guard let input = AudioResampler.monoBuffer(samples, sampleRate: sourceRate) else {
            throw AudioResampler.ResampleError()
        }
        return try AudioResampler.monoSamples(of: AudioResampler.convert(input, with: converter, then: .noDataNow))
    }
}
