import AVFAudio
import Speech

/// One dictation through Apple's on-device speech model: audio goes in while the user speaks,
/// and the text comes out after the last audio.
final class AppleSpeechSession {
    enum Failure: Error {
        /// The phone has no English model for Apple Speech.
        case modelMissing
    }

    private let analyzer: SpeechAnalyzer
    /// The format that the model takes.
    private let format: AVAudioFormat
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let results: Task<[String], any Error>
    private var inputFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    /// The model got audio. It does not finish a session that got none.
    private var hasAudio = false

    private init(analyzer: SpeechAnalyzer, format: AVAudioFormat, input: AsyncStream<AnalyzerInput>.Continuation, results: Task<[String], any Error>) {
        self.analyzer = analyzer
        self.format = format
        self.input = input
        self.results = results
    }

    /// Does not check `AssetInventory.status`: it reports the model as not installed in a bundle
    /// that has not reserved the locale, and only the app reserves it.
    static func start() async throws -> AppleSpeechSession {
        guard let model = await SpeechModel.make(),
              let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [model.module])
        else { throw Failure.modelMissing }
        let results: Task<[String], any Error> = switch model {
        case .speech(let transcriber):
            Task {
                var parts: [String] = []
                for try await result in transcriber.results { parts.append(String(result.text.characters)) }
                return parts
            }
        case .dictation(let transcriber):
            Task {
                var parts: [String] = []
                for try await result in transcriber.results { parts.append(String(result.text.characters)) }
                return parts
            }
        }
        let analyzer = SpeechAnalyzer(modules: [model.module], options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .whileInUse))
        let (stream, input) = AsyncStream.makeStream(of: AnalyzerInput.self)
        do {
            try await analyzer.start(inputSequence: stream)
        } catch {
            results.cancel()
            throw error
        }
        return AppleSpeechSession(analyzer: analyzer, format: format, input: input, results: results)
    }

    /// - Parameter samples: mono 16-bit samples.
    func append(_ samples: Data, sampleRate: Double) {
        let frames = AVAudioFrameCount(samples.count / MemoryLayout<Int16>.size)
        guard frames > 0 else { return }
        if inputFormat?.sampleRate != sampleRate {
            inputFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: 1, interleaved: true)
            converter = inputFormat.flatMap { AVAudioConverter(from: $0, to: format) }
        }
        guard let inputFormat,
              let converter,
              let buffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frames),
              let channel = buffer.int16ChannelData?[0]
        else { return }
        buffer.frameLength = frames
        samples.withUnsafeBytes { bytes in
            UnsafeMutableRawBufferPointer(start: channel, count: Int(frames) * MemoryLayout<Int16>.size).copyMemory(from: bytes)
        }
        if let converted = convert(buffer, with: converter) {
            give(converted)
        }
    }

    /// The text of everything appended, after the model has heard the end. A session without
    /// audio ends at once with no text.
    func finish() async throws -> String {
        if let converter, let tail = convert(nil, with: converter) {
            give(tail)
        }
        guard hasAudio else {
            await cancel()
            return ""
        }
        input.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        return Self.join(try await results.value)
    }

    func cancel() async {
        input.finish()
        results.cancel()
        await analyzer.cancelAndFinishNow()
    }

    private func give(_ buffer: AVAudioPCMBuffer) {
        input.yield(AnalyzerInput(buffer: buffer))
        hasAudio = true
    }

    /// Resamples one buffer. A nil buffer ends the stream and returns what the converter still holds.
    private func convert(_ buffer: AVAudioPCMBuffer?, with converter: AVAudioConverter) -> AVAudioPCMBuffer? {
        let frames = Double(buffer?.frameLength ?? 0) * format.sampleRate / converter.inputFormat.sampleRate
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames.rounded(.up)) + 256) else { return nil }
        var given = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            guard let buffer, !given else {
                inputStatus.pointee = buffer == nil ? .endOfStream : .noDataNow
                return nil
            }
            given = true
            inputStatus.pointee = .haveData
            return buffer
        }
        return status == .error || output.frameLength == 0 ? nil : output
    }

    /// The model gives the text in parts, with or without a space at their edges.
    private static func join(_ parts: [String]) -> String {
        parts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
