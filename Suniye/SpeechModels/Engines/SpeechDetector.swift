import Foundation

protocol SpeechDetecting: AnyObject {
    /// Whether 16 kHz mono `samples` hold any speech.
    func containsSpeech(_ samples: [Float]) -> Bool
}

/// Silero VAD v5 (the bundled `silero_vad_v5.onnx`, MIT) run by sherpa-onnx.
///
/// Every engine writes text for some silence and room noise: Cohere answers
/// "Thank you." and Qwen3-ASR a Spanish sentence. A clip or chunk this detector
/// rejects is never decoded.
final class SpeechDetector: SpeechDetecting {
    enum DetectorError: LocalizedError, Equatable {
        case modelMissing(String)
        case creationFailed(String?)

        var errorDescription: String? {
            switch self {
            case let .modelMissing(path):
                return "Speech detector model is missing: \(path)"
            case let .creationFailed(message):
                if let message, !message.isEmpty {
                    return "Failed to create the speech detector: \(message)"
                }
                return "Failed to create the speech detector"
            }
        }
    }

    static let sampleRate = 16_000
    /// Silero v5 reads 512 samples at a time at 16 kHz.
    fileprivate static let windowSamples = 512

    /// Samples handed to sherpa per call; the detector stops reading at the
    /// first speech it finds.
    private static let blockSamples = 4_096

    private let detector: OpaquePointer

    static func bundled() throws -> SpeechDetector {
        try SpeechDetector(modelPath: bundledModelPath())
    }

    /// Seconds of speech in a one-word reply such as "Ok." or "It.".
    static let shortestWord: Float = 0.16

    /// `minimumSpeech` is the shortest sound, in seconds, that counts as speech.
    init(modelPath: String, minimumSpeech: Float = shortestWord) throws {
        detector = try Self.makeVoiceActivityDetector(modelPath: modelPath, minimumSpeech: minimumSpeech, minimumSilence: 0.25)
    }

    static func bundledModelPath() throws -> String {
        guard let path = Bundle.main.path(forResource: "silero_vad_v5", ofType: "onnx") else {
            throw DetectorError.modelMissing("silero_vad_v5.onnx")
        }
        return path
    }

    /// A segment ends after `minimumSilence` seconds without speech, or at the
    /// next short dip in speech once it is longer than 20 s.
    fileprivate static func makeVoiceActivityDetector(
        modelPath: String,
        minimumSpeech: Float,
        minimumSilence: Float
    ) throws -> OpaquePointer {
        guard FileManager.default.fileExists(atPath: modelPath) else {
            throw DetectorError.modelMissing(modelPath)
        }

        var nativeError: UnsafeMutablePointer<CChar>?
        let created = modelPath.withCString { model in
            "cpu".withCString { provider in
                var config = SherpaOnnxVadModelConfig()
                config.silero_vad.model = model
                // Silero's default. Coughs and sneezes often pass; then the engine runs.
                config.silero_vad.threshold = 0.5
                config.silero_vad.min_speech_duration = minimumSpeech
                config.silero_vad.min_silence_duration = minimumSilence
                // sherpa copies the whole open segment on each call, so a
                // segment without a limit costs copies that grow with its square.
                config.silero_vad.max_speech_duration = 20
                config.silero_vad.window_size = Int32(windowSamples)
                config.sample_rate = Int32(sampleRate)
                config.num_threads = 1
                config.provider = provider
                return SuniyeCreateVoiceActivityDetectorSafe(&config, 30, &nativeError)
            }
        }
        guard let created else {
            let message = nativeError.map { pointer in
                let value = String(cString: pointer)
                SuniyeFreeCString(pointer)
                return value
            }
            throw DetectorError.creationFailed(message)
        }
        return created
    }

    deinit {
        SherpaOnnxDestroyVoiceActivityDetector(detector)
    }

    /// Quiet input is raised before the check (`AudioRecognitionPreprocessor`), so a
    /// quiet speaker still counts as speech.
    func containsSpeech(_ samples: [Float]) -> Bool {
        let samples = AudioRecognitionPreprocessor.prepareForRecognition(samples).samples
        SherpaOnnxVoiceActivityDetectorReset(detector)
        var start = 0
        while start < samples.count {
            let end = min(start + Self.blockSamples, samples.count)
            samples[start ..< end].withUnsafeBufferPointer { block in
                SherpaOnnxVoiceActivityDetectorAcceptWaveform(detector, block.baseAddress, Int32(block.count))
            }
            if hasSpeech {
                return true
            }
            start = end
        }
        SherpaOnnxVoiceActivityDetectorFlush(detector)
        return hasSpeech
    }

    /// A segment in progress, or a finished one in the queue.
    private var hasSpeech: Bool {
        SherpaOnnxVoiceActivityDetectorDetected(detector) == 1 || SherpaOnnxVoiceActivityDetectorEmpty(detector) == 0
    }
}

/// Silero VAD over a live 16 kHz stream: reports the end of each speech
/// segment that a pause of `minimumPause` seconds ended. Sample indices count
/// from the first sample the detector accepted. Not thread-safe.
final class PauseDetector {
    private let detector: OpaquePointer
    private let pauseSamples: Int
    private var accepted = 0

    init(modelPath: String, minimumPause: Double) throws {
        detector = try SpeechDetector.makeVoiceActivityDetector(
            modelPath: modelPath,
            minimumSpeech: SpeechDetector.shortestWord,
            minimumSilence: Float(minimumPause)
        )
        pauseSamples = Int((minimumPause * Double(SpeechDetector.sampleRate)).rounded())
    }

    deinit {
        SherpaOnnxDestroyVoiceActivityDetector(detector)
    }

    /// Speech that has started and has no end yet.
    var isInSpeech: Bool {
        SherpaOnnxVoiceActivityDetectorDetected(detector) == 1
    }

    /// The ends of the segments that a pause ended in `samples`, oldest first.
    func accept(_ samples: [Float]) -> [Int] {
        // sherpa counts a whole call as speech when one window in it is speech,
        // and ends a segment only in a call without speech. One window per call
        // puts each end at its window, however the audio arrives.
        var ends: [Int] = []
        samples.withUnsafeBufferPointer { all in
            guard let base = all.baseAddress else {
                return
            }
            let window = SpeechDetector.windowSamples
            for start in stride(from: 0, to: all.count, by: window) {
                let count = min(window, all.count - start)
                SherpaOnnxVoiceActivityDetectorAcceptWaveform(detector, base + start, Int32(count))
                accepted += count
                ends += takeEndsAtPauses()
            }
        }
        return ends
    }

    /// sherpa reports a segment end a whole silence before the newest sample.
    /// A segment longer than 20 s ends at a 0.1 s dip, which is not a pause.
    private func takeEndsAtPauses() -> [Int] {
        var ends: [Int] = []
        while SherpaOnnxVoiceActivityDetectorEmpty(detector) == 0 {
            if let segment = SherpaOnnxVoiceActivityDetectorFront(detector) {
                let end = Int(segment.pointee.start) + Int(segment.pointee.n)
                if accepted - end >= pauseSamples {
                    ends.append(end)
                }
                SherpaOnnxDestroySpeechSegment(segment)
            }
            SherpaOnnxVoiceActivityDetectorPop(detector)
        }
        return ends
    }
}
