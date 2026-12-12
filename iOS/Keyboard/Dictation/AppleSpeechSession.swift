import AVFAudio
import os
import Speech

/// The preview of a dictation: what the model has heard so far.
struct DictationPreview: Equatable {
    /// Words that the model will not change.
    var settled = ""
    /// Words that the model can still change.
    var tentative = ""

    var isEmpty: Bool { settled.isEmpty && tentative.isEmpty }
}

/// One dictation through Apple's on-device speech model: audio goes in while the user speaks,
/// the preview comes as the model hears the words, and the text is final after the last audio.
final class AppleSpeechSession {
    private nonisolated static let log = Logger(subsystem: "dev.suniye.ios.keyboard", category: "speech")

    enum Failure: Error {
        /// The phone has no English model for Apple Speech.
        case modelMissing
    }

    /// One analyzer of the session, and the text of its final results.
    private struct Analysis {
        let analyzer: SpeechAnalyzer
        let input: AsyncStream<AnalyzerInput>.Continuation
        let results: Task<String, any Error>

        static func start(_ module: any SpeechModule, results: Task<String, any Error>) async throws -> Analysis {
            let analyzer = SpeechAnalyzer(modules: [module], options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .whileInUse))
            let (stream, input) = AsyncStream.makeStream(of: AnalyzerInput.self)
            do {
                try await analyzer.start(inputSequence: stream)
            } catch {
                results.cancel()
                throw error
            }
            return Analysis(analyzer: analyzer, input: input, results: results)
        }

        func cancel() async {
            input.finish()
            results.cancel()
            await analyzer.cancelAndFinishNow()
        }
    }

    /// The format that the model takes.
    private let format: AVAudioFormat
    private let text: Analysis
    /// Gives the preview when `text` cannot.
    private let preview: Analysis?
    private var inputFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    /// The model got audio. It does not finish a session that got none.
    private var hasAudio = false

    private init(format: AVAudioFormat, text: Analysis, preview: Analysis?) {
        self.format = format
        self.text = text
        self.preview = preview
    }

    /// Does not check `AssetInventory.status`: it reports the model as not installed in a bundle
    /// that has not reserved the locale, and only the app reserves it.
    /// - Parameter onPreview: gets the preview after each result of the model.
    static func start(onPreview: @escaping (DictationPreview) -> Void) async throws -> AppleSpeechSession {
        guard let model = await SpeechModel.make(),
              let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: model.modules)
        else { throw Failure.modelMissing }
        switch model {
        case .speech(let transcriber, let previewTranscriber):
            let text = try await Analysis.start(transcriber, results: Task {
                try await collect(transcriber.results.map { (text: $0.text, isFinal: $0.isFinal) }, onPreview: nil)
            })
            do {
                let preview = try await Analysis.start(previewTranscriber, results: Task {
                    try await collect(previewTranscriber.results.map { (text: $0.text, isFinal: $0.isFinal) }, onPreview: onPreview)
                })
                return AppleSpeechSession(format: format, text: text, preview: preview)
            } catch {
                // The text needs only its own analyzer. The preview shows no words until the text comes.
                log.error("The preview analyzer did not start: \(error, privacy: .public)")
                return AppleSpeechSession(format: format, text: text, preview: nil)
            }
        case .dictation(let transcriber):
            let text = try await Analysis.start(transcriber, results: Task {
                try await collect(transcriber.results.map { (text: $0.text, isFinal: $0.isFinal) }, onPreview: onPreview)
            })
            return AppleSpeechSession(format: format, text: text, preview: nil)
        }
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

    /// The text of everything appended, after the model has heard the end. With `fast`, the
    /// preview's analyzer gives it when that analyzer runs: sooner, and less exact. A session
    /// without audio ends at once with no text.
    func finish(fast: Bool) async throws -> String {
        if let converter, let tail = convert(nil, with: converter) {
            give(tail)
        }
        let last: Analysis
        let other: Analysis?
        if fast, let preview {
            last = preview
            other = text
        } else {
            last = text
            other = preview
        }
        // The other analyzer ends while the last one finalizes.
        async let otherEnded: Void? = other?.cancel()
        guard hasAudio else {
            _ = await otherEnded
            await last.cancel()
            return ""
        }
        last.input.finish()
        try await last.analyzer.finalizeAndFinishThroughEndOfInput()
        _ = await otherEnded
        return try await last.results.value
    }

    func cancel() async {
        await preview?.cancel()
        await text.cancel()
    }

    private func give(_ buffer: AVAudioPCMBuffer) {
        text.input.yield(AnalyzerInput(buffer: buffer))
        preview?.input.yield(AnalyzerInput(buffer: buffer))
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

    /// The final results make the text. A result that is not final holds the words of the audio
    /// after the last final result, until the next result. The model gives the text in parts,
    /// with or without a space at their edges.
    private static func collect(
        _ results: some AsyncSequence<(text: AttributedString, isFinal: Bool), any Error>,
        onPreview: ((DictationPreview) -> Void)?
    ) async throws -> String {
        var settled: [String] = []
        for try await result in results {
            let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
            if result.isFinal, !text.isEmpty {
                settled.append(text)
            }
            onPreview?(DictationPreview(settled: settled.joined(separator: " "), tentative: result.isFinal ? "" : text))
        }
        return settled.joined(separator: " ")
    }
}
