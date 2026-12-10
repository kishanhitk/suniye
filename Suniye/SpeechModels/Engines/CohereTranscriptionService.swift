import Foundation

/// Cohere Transcribe (Fast-Conformer encoder + autoregressive decoder) run
/// directly on ONNX Runtime. sherpa-onnx has no support for this architecture,
/// so this engine owns its sessions and decode loop.
///
/// Batch only: the encoder takes up to 35 s of raw 16 kHz audio per call, so
/// longer dictations are chunked (`CohereTranscribe.chunker`) and decoded in order.
/// Chunks without speech are skipped: Cohere writes long, repeated text for one.
actor CohereTranscriptionService: TranscriptionServiceProtocol {
    enum ServiceError: LocalizedError {
        case notLoaded
        case emptyAudio
        case invalidConfiguration
        case missingModelFile(String)
        case unsupportedCacheShape([Int64])
        case unexpectedTensorShape(String)

        var errorDescription: String? {
            switch self {
            case .notLoaded:
                return "Cohere Transcribe is not loaded"
            case .emptyAudio:
                return "No audio captured"
            case .invalidConfiguration:
                return "The selected model files are incomplete"
            case let .missingModelFile(path):
                return "Required model file is missing: \(path)"
            case let .unsupportedCacheShape(shape):
                return "The Cohere Transcribe decoder declares an unsupported cache shape \(shape)"
            case let .unexpectedTensorShape(detail):
                return "Cohere Transcribe returned an unexpected tensor: \(detail)"
            }
        }
    }

    private var model: LoadedModel?
    /// When a decode last touched the model's memory.
    private var lastDecodeEnd: ContinuousClock.Instant?

    func loadModel(config: RecognizerConfig) async throws {
        guard let encoderPath = config.encoderPath, let decoderPath = config.decoderPath else {
            throw ServiceError.invalidConfiguration
        }
        for path in [config.tokensPath, encoderPath, decoderPath] where !FileManager.default.fileExists(atPath: path) {
            throw ServiceError.missingModelFile(path)
        }

        let vocabulary = try CohereVocabulary(contentsOf: config.tokensPath)
        let language = CohereTranscribe.resolveLanguage(hint: config.language)
        let promptIDs = try vocabulary.promptIDs(language: language)

        let speechDetector = try SpeechDetector.bundled()

        let started = DispatchTime.now()
        let decoder = try OrtSession(modelPath: decoderPath, intraOpThreads: config.numThreads)
        // [layers, 1, heads, slots, head size]. The export sizes the slots to the
        // reference's max_length, which counts the prompt and the output.
        let selfCacheShape = try decoder.inputShape(named: "in_n_layer_self_k_cache")
        guard selfCacheShape.count == 5, selfCacheShape.allSatisfy({ $0 > 0 }), selfCacheShape[3] > Int64(promptIDs.count) else {
            throw ServiceError.unsupportedCacheShape(selfCacheShape)
        }
        let model = LoadedModel(
            encoder: try OrtSession(modelPath: encoderPath, intraOpThreads: config.numThreads),
            decoder: decoder,
            selfCacheShape: selfCacheShape,
            tokenBudget: Int(selfCacheShape[3]) - promptIDs.count,
            vocabulary: vocabulary,
            promptIDs: promptIDs,
            language: language,
            speechDetector: speechDetector
        )
        let sessionsReady = DispatchTime.now()

        // ONNX Runtime defers ~1 s of one-time work (arena growth, first touch of the
        // memory-mapped encoder weights) to the first Run; pay it here, behind the
        // load spinner, instead of on the user's first sentence.
        _ = try await Self.decode(Self.warmupAudio, model: model)

        self.model = model
        lastDecodeEnd = .now
        AppLogger.shared.log(
            .info,
            String(
                format: "cohere loaded language=%@ threads=%d in %.2fs (warmup %.2fs)",
                language,
                config.numThreads,
                Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1e9,
                Double(DispatchTime.now().uptimeNanoseconds - sessionsReady.uptimeNanoseconds) / 1e9
            )
        )
    }

    // `purpose` is `.final`, `.meeting` or `.pause`: this family opts out of the live preview.
    func transcribe(
        samples: [Float],
        sampleRate: Int,
        purpose: TranscriptionPurpose,
        onProgress: @escaping @Sendable (TranscriptionProgress) -> Void
    ) async throws -> String {
        guard let model else {
            throw ServiceError.notLoaded
        }
        guard !samples.isEmpty else {
            throw ServiceError.emptyAudio
        }

        // Capture runs at the device's native rate (typically 48 kHz); the encoder's
        // baked-in frontend assumes 16 kHz.
        let audio = try AudioResampler.resample(samples, from: max(8_000, sampleRate), to: CohereTranscribe.sampleRate)
        let allChunks = CohereTranscribe.chunker.split(audio)
        let chunks = allChunks.filter { model.speechDetector.containsSpeech(Array(audio[$0])) }
        if purpose.writesDecodeLog {
            AppLogger.shared.log(
                .info,
                String(
                    format: "cohere transcribe start duration=%.2fs chunks=%d skipped=%d",
                    Double(audio.count) / Double(CohereTranscribe.sampleRate),
                    chunks.count,
                    allChunks.count - chunks.count
                )
            )
        }

        // A chunk can block for seconds on slower Macs; a dedicated queue keeps
        // that off the cooperative pool. `model` is captured strongly, so an
        // unload racing a decode only drops the actor's reference.
        var texts: [String] = []
        for (index, chunk) in chunks.enumerated() {
            onProgress(TranscriptionProgress(chunk: index + 1, totalChunks: chunks.count))
            let started = DispatchTime.now()
            let seconds = Double(chunk.count) / Double(CohereTranscribe.sampleRate)
            let decoded = try await Self.decode(Array(audio[chunk]), model: model)
            if decoded.search != .greedy {
                AppLogger.shared.log(
                    .warning,
                    String(
                        format: "cohere chunk seconds=%.2f search=%@ tokens=%d: greedy text reached the token limit",
                        seconds,
                        decoded.search.rawValue,
                        decoded.tokens.count
                    )
                )
            }
            texts.append(model.vocabulary.text(for: decoded.tokens))
            if purpose.writesDecodeLog {
                AppLogger.shared.log(
                    .info,
                    String(
                        format: "cohere chunk done seconds=%.2f tokens=%d in %.2fs",
                        seconds,
                        decoded.tokens.count,
                        Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1e9
                    )
                )
            }
        }

        if !chunks.isEmpty {
            lastDecodeEnd = .now
        }
        let text = CohereTranscribe.joinChunkTexts(texts, language: model.language)
        if purpose.writesDecodeLog {
            AppLogger.shared.log(.info, "cohere transcribe done chars=\(text.count)")
        }
        return text
    }

    func unloadModel() async {
        model = nil
        lastDecodeEnd = nil
    }

    /// macOS compresses or swaps out the weights that no decode has read for a
    /// while, and the next decode waits until they are back. After 30 s without
    /// a decode, the first call decodes a second of silence, so that the weights
    /// come back while the user speaks; the calls after it do nothing.
    func keepWarm() async {
        guard let model, lastDecodeEnd.map({ $0.duration(to: .now) >= Self.warmUpAfterIdle }) ?? true else {
            return
        }
        let started = ContinuousClock.now
        lastDecodeEnd = started
        do {
            _ = try await Self.decode(Self.warmupAudio, model: model)
            lastDecodeEnd = .now
            AppLogger.shared.log(.info, "cohere warm up in \(started.duration(to: .now))")
        } catch is CancellationError {
            // The recording ended before the warm-up decode finished.
        } catch {
            AppLogger.shared.log(.warning, "cohere warm up failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Inference

    /// Everything a decode needs, built in full before it is published as loaded.
    private struct LoadedModel {
        let encoder: OrtSession
        let decoder: OrtSession
        let selfCacheShape: [Int64]
        /// The cache slots the prompt leaves: the most tokens one chunk can generate.
        let tokenBudget: Int
        let vocabulary: CohereVocabulary
        let promptIDs: [Int64]
        let language: String
        let speechDetector: SpeechDetecting
    }

    private static let inferenceQueue = DispatchQueue(label: "dev.suniye.cohere-inference", qos: .userInitiated)
    private static let warmupAudio = [Float](repeating: 0, count: CohereTranscribe.sampleRate)
    private static let warmUpAfterIdle: Duration = .seconds(30)

    private struct DecodedChunk {
        /// Greedy decoding, or a beam search after the greedy text reached the
        /// token limit. When no beam text ends within the limit either, the
        /// chunk's text is dropped.
        enum Search: String {
            case greedy
            case beams
            case dropped
        }

        let tokens: [Int64]
        let search: Search
    }

    /// The decoder's self-attention keys and values. `filled` is the number of
    /// slots that hold tokens, which is also the slot of the next token.
    private struct SelfAttentionCache {
        let keys: OrtTensor
        let values: OrtTensor
        let filled: Int
    }

    /// Runs one chunk on the inference queue. A cancel of the calling task ends
    /// the chunk and throws `CancellationError`.
    private static func decode(_ audio: [Float], model: LoadedModel) async throws -> DecodedChunk {
        let cancellation = try OrtRunCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                inferenceQueue.async {
                    continuation.resume(with: Result {
                        do {
                            return try decodeChunk(audio, model: model, cancellation: cancellation)
                        } catch _ where cancellation.isCancelled {
                            throw CancellationError()
                        }
                    })
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    private static func decodeChunk(_ audio: [Float], model: LoadedModel, cancellation: OrtRunCancellation) throws -> DecodedChunk {
        guard !cancellation.isCancelled else {
            throw CancellationError()
        }
        let encoded = try model.encoder.run(
            inputs: [("audio", try OrtTensor.float(shape: [1, Int64(audio.count)], values: audio))],
            outputNames: ["n_layer_cross_k", "n_layer_cross_v"],
            cancellation: cancellation
        )
        let cross = (keys: encoded[0], values: encoded[1])
        let crossShape = try cross.keys.shape
        guard crossShape.count == 5, crossShape[3] > 0 else {
            throw ServiceError.unexpectedTensorShape("n_layer_cross_k \(crossShape)")
        }
        let tokenLimit = min(model.tokenBudget, CohereTranscribe.maxTokensPerEncoderFrame * Int(crossShape[3]))
        let emptyCache = SelfAttentionCache(
            keys: try OrtTensor.zeros(shape: model.selfCacheShape),
            values: try OrtTensor.zeros(shape: model.selfCacheShape),
            filled: 0
        )
        // ORT never writes an input and gives each run new output tensors, so
        // both searches start from the prompt's cache, and beams with the same
        // parent share its cache.
        let prompt = try runDecoder(model.promptIDs, cache: emptyCache, cross: cross, model: model, cancellation: cancellation)
        let decode = { (token: Int64, cache: SelfAttentionCache) in
            try runDecoder([token], cache: cache, cross: cross, model: model, cancellation: cancellation)
        }
        let endOfTextID = model.vocabulary.endOfTextID
        // Where two next tokens are almost equally likely, as in overlapping
        // speech, greedy decoding can repeat a phrase and not end. A text that
        // reaches the limit is not a transcript, so the chunk is decoded again.
        if let tokens = try CohereGreedySearch(endOfTextID: endOfTextID, tokenLimit: tokenLimit).run(prompt: prompt, decode: decode) {
            return DecodedChunk(tokens: tokens, search: .greedy)
        }
        if let tokens = try CohereBeamSearch(width: CohereTranscribe.beamWidth, endOfTextID: endOfTextID, tokenLimit: tokenLimit)
            .run(prompt: prompt, decode: decode) {
            return DecodedChunk(tokens: tokens, search: .beams)
        }
        return DecodedChunk(tokens: [], search: .dropped)
    }

    /// Runs `tokens` through the decoder on top of `cache`. Returns the logits
    /// after the last one, and the new cache.
    private static func runDecoder(
        _ tokens: [Int64],
        cache: SelfAttentionCache,
        cross: (keys: OrtTensor, values: OrtTensor),
        model: LoadedModel,
        cancellation: OrtRunCancellation
    ) throws -> (logits: [Float], cache: SelfAttentionCache) {
        let outputs = try model.decoder.run(
            inputs: [
                ("tokens", try OrtTensor.int64(shape: [1, Int64(tokens.count)], values: tokens)),
                ("in_n_layer_self_k_cache", cache.keys),
                ("in_n_layer_self_v_cache", cache.values),
                ("n_layer_cross_k", cross.keys),
                ("n_layer_cross_v", cross.values),
                ("offset", try OrtTensor.int64(shape: [], values: [Int64(cache.filled)]))
            ],
            outputNames: ["logits", "out_n_layer_self_k_cache", "out_n_layer_self_v_cache"],
            cancellation: cancellation
        )
        let logits = outputs[0]
        let shape = try logits.shape
        guard shape.count == 3, shape[0] == 1, shape[1] == Int64(tokens.count), shape[2] > 0 else {
            throw ServiceError.unexpectedTensorShape("logits \(shape)")
        }
        let vocabularySize = Int(shape[2])
        let lastPosition = (tokens.count - 1) * vocabularySize ..< tokens.count * vocabularySize
        return (
            logits: try logits.withData(as: Float.self) { Array($0[lastPosition]) },
            cache: SelfAttentionCache(keys: outputs[1], values: outputs[2], filled: cache.filled + tokens.count)
        )
    }
}
