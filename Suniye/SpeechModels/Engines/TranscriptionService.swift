import Foundation

struct RecognizerConfig {
    let modelID: ASRModelID
    let family: ASRModelFamily
    let tokensPath: String
    let numThreads: Int
    let encoderPath: String?
    let decoderPath: String?
    let joinerPath: String?
    let preprocessorPath: String?
    let uncachedDecoderPath: String?
    let cachedDecoderPath: String?
    let modelPath: String?
    let language: String
    let task: String
    let modelType: String
    let useInverseTextNormalization: Bool

    init(
        modelID: ASRModelID = .parakeetV3,
        family: ASRModelFamily = .nemoTransducer,
        tokensPath: String,
        numThreads: Int,
        encoderPath: String? = nil,
        decoderPath: String? = nil,
        joinerPath: String? = nil,
        preprocessorPath: String? = nil,
        uncachedDecoderPath: String? = nil,
        cachedDecoderPath: String? = nil,
        modelPath: String? = nil,
        language: String = "",
        task: String = "transcribe",
        modelType: String = "",
        useInverseTextNormalization: Bool = false
    ) {
        self.modelID = modelID
        self.family = family
        self.tokensPath = tokensPath
        self.numThreads = numThreads
        self.encoderPath = encoderPath
        self.decoderPath = decoderPath
        self.joinerPath = joinerPath
        self.preprocessorPath = preprocessorPath
        self.uncachedDecoderPath = uncachedDecoderPath
        self.cachedDecoderPath = cachedDecoderPath
        self.modelPath = modelPath
        self.language = language
        self.task = task
        self.modelType = modelType
        self.useInverseTextNormalization = useInverseTextNormalization
    }
}

/// Why a decode runs. The router and the engines treat each purpose in its
/// own way.
enum TranscriptionPurpose: String {
    case final
    case partial
    /// Proves that a newly loaded engine decodes: the router sends it to the
    /// engine without the speech check, even when it holds only silence. Only
    /// Apple Speech gets a probe; Cohere and Qwen3 still check their chunks.
    case probe
    /// One chunk of a meeting transcript: decoded like `.final`, but a chunk
    /// with no speech gives empty text.
    case meeting
    /// The audio of a dictation up to a pause, while the shortcut is still
    /// held. The dictation can use it as its final text, so it is decoded like
    /// `.final`, but it writes no log line and a clip with no speech gives empty text.
    case pause

    /// Partial, meeting and pause decodes run many times in one session, and
    /// AppLogger keeps every level, so they write no per-decode log line.
    /// Their callers log the failures.
    var writesDecodeLog: Bool {
        self == .final || self == .probe
    }

    /// A probe must decode even silence, to prove the engine runs.
    var checksSpeech: Bool {
        self != .probe
    }

    /// A dictation with no speech is an empty dictation, not an empty decode.
    var throwsWhenNoSpeech: Bool {
        self == .final
    }

    /// A partial has more audio coming, so it gets no trailing silence.
    var padsTrailingSilence: Bool {
        self == .final || self == .meeting || self == .pause
    }
}

/// A final clip held no speech, so no engine ran. Not a failure: the caller
/// treats it as an empty dictation.
struct NoSpeechDetected: Error {}

/// Where a multi-chunk batch decode is: `chunk` is 1-based and is reported as
/// each chunk starts, so the UI can say "2 of 3" while chunk 2 runs.
struct TranscriptionProgress: Equatable, Sendable {
    let chunk: Int
    let totalChunks: Int
}

protocol TranscriptionServiceProtocol {
    func loadModel(config: RecognizerConfig) async throws
    /// `onProgress` is only ever driven by engines that split long audio into
    /// chunks (Cohere); single-pass engines ignore it.
    ///
    /// When the calling task is cancelled, the decode either finishes or
    /// throws: it never returns part of the text. Cohere, Qwen3-ASR and Apple
    /// Speech stop early; sherpa-onnx finishes.
    func transcribe(
        samples: [Float],
        sampleRate: Int,
        purpose: TranscriptionPurpose,
        onProgress: @escaping @Sendable (TranscriptionProgress) -> Void
    ) async throws -> String
    func unloadModel() async
    /// Called again and again while a dictation records, so that the decodes
    /// during and after it do not wait for a model that went cold while the app
    /// was idle. Each engine decides what a call does; most do nothing.
    func keepWarm() async
    /// Touches the loaded model's memory, so that the next decode does not
    /// wait for the pages that macOS took back while another model ran.
    func warmUp() async
    /// The terms that the decodes prefer where the audio allows them. The list
    /// stays when a model loads or unloads.
    func setVocabulary(_ terms: [String]) async
}

extension TranscriptionServiceProtocol {
    func keepWarm() async {}

    /// Only the Cohere engines use a vocabulary.
    func setVocabulary(_ terms: [String]) async {}

    /// Engines whose model is not in the app's memory have nothing to warm.
    func warmUp() async {}

    func transcribe(samples: [Float], sampleRate: Int, purpose: TranscriptionPurpose = .final) async throws -> String {
        try await transcribe(samples: samples, sampleRate: sampleRate, purpose: purpose) { _ in }
    }

    func transcribe(
        samples: [Float],
        sampleRate: Int,
        onProgress: @escaping @Sendable (TranscriptionProgress) -> Void
    ) async throws -> String {
        try await transcribe(samples: samples, sampleRate: sampleRate, purpose: .final, onProgress: onProgress)
    }
}

struct AudioRecognitionPreprocessor {
    struct Stats {
        let rms: Float
        let peak: Float
    }

    struct PreparedAudio {
        let samples: [Float]
        let gain: Float
        let inputStats: Stats
        let outputStats: Stats

        var didNormalize: Bool {
            gain >= AudioRecognitionPreprocessor.minimumGainToApply
        }
    }

    private static let targetRMS: Float = 0.035
    private static let targetPeak: Float = 0.85
    private static let maxGain: Float = 32
    private static let minimumPeakForGain: Float = 0.003
    private static let minimumGainToApply: Float = 1.2

    static func prepareForRecognition(_ input: [Float]) -> PreparedAudio {
        let inputStats = stats(of: input)
        guard !input.isEmpty,
              inputStats.peak >= minimumPeakForGain,
              inputStats.rms < targetRMS else {
            return PreparedAudio(samples: input, gain: 1, inputStats: inputStats, outputStats: inputStats)
        }

        let rmsGain = targetRMS / max(inputStats.rms, Float.leastNonzeroMagnitude)
        let peakGain = targetPeak / max(inputStats.peak, Float.leastNonzeroMagnitude)
        let gain = min(maxGain, rmsGain, peakGain)

        guard gain >= minimumGainToApply else {
            return PreparedAudio(samples: input, gain: 1, inputStats: inputStats, outputStats: inputStats)
        }

        let output = input.map { sample in
            min(1, max(-1, sample * gain))
        }
        return PreparedAudio(
            samples: output,
            gain: gain,
            inputStats: inputStats,
            outputStats: stats(of: output)
        )
    }

    static func stats(of values: [Float]) -> Stats {
        guard !values.isEmpty else {
            return Stats(rms: 0, peak: 0)
        }

        var sum: Double = 0
        var peak: Float = 0
        for sample in values {
            let value = Double(sample)
            sum += value * value
            peak = max(peak, abs(sample))
        }
        return Stats(rms: Float((sum / Double(values.count)).squareRoot()), peak: peak)
    }
}

actor TranscriptionService: TranscriptionServiceProtocol {
    enum ServiceError: LocalizedError {
        case recognizerNotLoaded
        case emptyAudio
        case missingModelFile(String)
        case invalidRecognizerConfiguration
        case recognizerCreationFailed(String?)
        case streamCreationFailed
        case decodeResultUnavailable

        var errorDescription: String? {
            switch self {
            case .recognizerNotLoaded:
                return "Recognizer is not loaded"
            case .emptyAudio:
                return "No audio captured"
            case let .missingModelFile(path):
                return "Required model file is missing: \(path)"
            case .invalidRecognizerConfiguration:
                return "The selected model files are incomplete"
            case let .recognizerCreationFailed(message):
                if let message, !message.isEmpty {
                    return "Failed to create sherpa-onnx offline recognizer: \(message)"
                }
                return "Failed to create sherpa-onnx offline recognizer"
            case .streamCreationFailed:
                return "Failed to create sherpa-onnx offline stream"
            case .decodeResultUnavailable:
                return "Failed to read recognition result from sherpa-onnx"
            }
        }
    }

    /// Parakeet drops the last word or the closing punctuation of a clip that
    /// ends at speech; silence after the clip lets it emit them.
    private static let parakeetTrailingSilenceSeconds = 0.4
    /// Parakeet has "$", "€" and "£" only as tokens inside a word, so a price
    /// joins the word before it: "is$15". A sign after a word of one to three
    /// capitals stays joined: "US$15", "A$15".
    private static let joinedCurrencySign = try! NSRegularExpression(pattern: #"(?<=[\p{L}.,;:!?])(?<!(?:^|[^\p{L}])\p{Lu}{1,3})(?=[$€£]\d)"#)

    /// A decode of half a second runs every layer of the model once.
    private static let warmUpSamples = [Float](repeating: 0, count: 8_000)

    private var recognizer: OpaquePointer?
    private var loadedConfig: RecognizerConfig?

    deinit {
        if let recognizer {
            SherpaOnnxDestroyOfflineRecognizer(recognizer)
        }
    }

    func loadModel(config: RecognizerConfig) async throws {
        try validateModelPaths(config)

        let recognizerConfig = try makeRecognizerConfig(for: config)
        var configCopy = recognizerConfig
        var nativeError: UnsafeMutablePointer<CChar>?

        guard let created = SuniyeCreateOfflineRecognizerSafe(&configCopy, &nativeError) else {
            let message = nativeError.map { pointer in
                let value = String(cString: pointer)
                SuniyeFreeCString(pointer)
                return value
            }
            throw ServiceError.recognizerCreationFailed(message)
        }

        if let recognizer {
            SherpaOnnxDestroyOfflineRecognizer(recognizer)
        }
        recognizer = created
        loadedConfig = config
    }

    func transcribe(
        samples: [Float],
        sampleRate: Int,
        purpose: TranscriptionPurpose,
        onProgress: @escaping @Sendable (TranscriptionProgress) -> Void
    ) async throws -> String {
        guard let recognizer else {
            throw ServiceError.recognizerNotLoaded
        }

        guard !samples.isEmpty else {
            throw ServiceError.emptyAudio
        }

        let effectiveSampleRate = max(8_000, sampleRate)
        let inputDuration = Double(samples.count) / Double(effectiveSampleRate)
        let preparedAudio = AudioRecognitionPreprocessor.prepareForRecognition(samples)
        if purpose.writesDecodeLog {
            AppLogger.shared.log(
                .info,
                String(
                    format: "transcribe start samples=%d sr=%d duration=%.2fs",
                    samples.count,
                    effectiveSampleRate,
                    inputDuration
                )
            )
            if preparedAudio.didNormalize {
                AppLogger.shared.log(
                    .info,
                    String(
                        format: "transcribe audio normalized gain=%.2f inputRMS=%.5f inputPeak=%.5f outputRMS=%.5f outputPeak=%.5f",
                        preparedAudio.gain,
                        preparedAudio.inputStats.rms,
                        preparedAudio.inputStats.peak,
                        preparedAudio.outputStats.rms,
                        preparedAudio.outputStats.peak
                    )
                )
            }
        }

        guard let stream = SherpaOnnxCreateOfflineStream(recognizer) else {
            throw ServiceError.streamCreationFailed
        }
        defer {
            SherpaOnnxDestroyOfflineStream(stream)
        }

        var decoderInput = preparedAudio.samples
        if purpose.padsTrailingSilence, loadedConfig?.family == .nemoTransducer {
            decoderInput += repeatElement(0, count: Int(Self.parakeetTrailingSilenceSeconds * Double(effectiveSampleRate)))
        }
        decoderInput.withUnsafeBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress, !buffer.isEmpty else {
                return
            }
            SherpaOnnxAcceptWaveformOffline(stream, Int32(effectiveSampleRate), baseAddress, Int32(buffer.count))
        }

        SherpaOnnxDecodeOfflineStream(recognizer, stream)

        guard let result = SherpaOnnxGetOfflineStreamResult(stream) else {
            throw ServiceError.decodeResultUnavailable
        }
        defer {
            SherpaOnnxDestroyOfflineRecognizerResult(result)
        }

        guard let cText = result.pointee.text else {
            AppLogger.shared.log(.warning, "transcribe result text pointer was nil")
            return ""
        }
        let decoded = String(cString: cText).trimmingCharacters(in: .whitespacesAndNewlines)
        let text = loadedConfig?.family == .nemoTransducer ? Self.spacingCurrencySigns(decoded) : decoded
        if purpose.writesDecodeLog {
            AppLogger.shared.log(.info, "transcribe done chars=\(text.count)")
        }
        return text
    }

    private static func spacingCurrencySigns(_ text: String) -> String {
        joinedCurrencySign.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
    }

    func unloadModel() async {
        if let recognizer {
            SherpaOnnxDestroyOfflineRecognizer(recognizer)
        }
        recognizer = nil
        loadedConfig = nil
    }

    func warmUp() async {
        // A partial decode writes no log line and gets no trailing silence.
        _ = try? await transcribe(samples: Self.warmUpSamples, sampleRate: 16_000, purpose: .partial) { _ in }
    }

    private func makeRecognizerConfig(for config: RecognizerConfig) throws -> SherpaOnnxOfflineRecognizerConfig {
        let modelConfig: SherpaOnnxOfflineModelConfig

        switch config.family {
        case .nemoTransducer:
            guard let encoderPath = config.encoderPath,
                  let decoderPath = config.decoderPath,
                  let joinerPath = config.joinerPath else {
                throw ServiceError.invalidRecognizerConfiguration
            }

            let transducer = sherpaOnnxOfflineTransducerModelConfig(
                encoder: encoderPath,
                decoder: decoderPath,
                joiner: joinerPath
            )

            modelConfig = sherpaOnnxOfflineModelConfig(
                tokens: config.tokensPath,
                transducer: transducer,
                numThreads: max(1, config.numThreads),
                provider: "cpu",
                debug: 0,
                modelType: config.modelType
            )
        case .moonshine:
            guard let preprocessorPath = config.preprocessorPath,
                  let encoderPath = config.encoderPath,
                  let uncachedDecoderPath = config.uncachedDecoderPath,
                  let cachedDecoderPath = config.cachedDecoderPath else {
                throw ServiceError.invalidRecognizerConfiguration
            }

            let moonshine = sherpaOnnxOfflineMoonshineModelConfig(
                preprocessor: preprocessorPath,
                encoder: encoderPath,
                uncachedDecoder: uncachedDecoderPath,
                cachedDecoder: cachedDecoderPath
            )

            modelConfig = sherpaOnnxOfflineModelConfig(
                tokens: config.tokensPath,
                numThreads: max(1, config.numThreads),
                provider: "cpu",
                debug: 0,
                moonshine: moonshine
            )
        case .senseVoice:
            guard let modelPath = config.modelPath else {
                throw ServiceError.invalidRecognizerConfiguration
            }

            let senseVoice = sherpaOnnxOfflineSenseVoiceModelConfig(
                model: modelPath,
                language: config.language,
                useInverseTextNormalization: config.useInverseTextNormalization
            )

            modelConfig = sherpaOnnxOfflineModelConfig(
                tokens: config.tokensPath,
                numThreads: max(1, config.numThreads),
                provider: "cpu",
                debug: 0,
                senseVoice: senseVoice
            )
        case .whisper:
            guard let encoderPath = config.encoderPath,
                  let decoderPath = config.decoderPath else {
                throw ServiceError.invalidRecognizerConfiguration
            }

            let whisper = sherpaOnnxOfflineWhisperModelConfig(
                encoder: encoderPath,
                decoder: decoderPath,
                language: config.language,
                task: config.task
            )

            modelConfig = sherpaOnnxOfflineModelConfig(
                tokens: config.tokensPath,
                whisper: whisper,
                numThreads: max(1, config.numThreads),
                provider: "cpu",
                debug: 0
            )
        case .appleSpeech, .cohereTranscribe, .cohereTranscribeMetal, .qwen3ASR:
            // Not sherpa-onnx models; each is handled by its own engine and must never
            // reach this recognizer.
            throw ServiceError.invalidRecognizerConfiguration
        }

        return sherpaOnnxOfflineRecognizerConfig(
            featConfig: sherpaOnnxFeatureConfig(sampleRate: 16_000, featureDim: 80),
            modelConfig: modelConfig,
            decodingMethod: "greedy_search",
            maxActivePaths: 4
        )
    }

    private func validateModelPaths(_ config: RecognizerConfig) throws {
        var paths = [config.tokensPath]

        switch config.family {
        case .nemoTransducer:
            paths.append(contentsOf: [config.encoderPath, config.decoderPath, config.joinerPath].compactMap { $0 })
        case .moonshine:
            paths.append(contentsOf: [
                config.preprocessorPath,
                config.encoderPath,
                config.uncachedDecoderPath,
                config.cachedDecoderPath
            ].compactMap { $0 })
        case .senseVoice:
            paths.append(contentsOf: [config.modelPath].compactMap { $0 })
        case .whisper:
            paths.append(contentsOf: [config.encoderPath, config.decoderPath].compactMap { $0 })
        case .appleSpeech, .cohereTranscribe, .cohereTranscribeMetal, .qwen3ASR:
            // Other engines' families must never reach this sherpa-only path; reject
            // them the same way makeRecognizerConfig does rather than validating paths
            // for a recognizer that cannot be built.
            throw ServiceError.invalidRecognizerConfiguration
        }

        for path in paths where !FileManager.default.fileExists(atPath: path) {
            throw ServiceError.missingModelFile(path)
        }
    }
}
