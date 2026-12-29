import Foundation

/// The Mac's long-audio chunking and decode pipeline for both Cohere engines.
extension CohereTranscribe {
    /// The encoder takes at most 35 s per call.
    static let chunker = AudioChunker(maxChunkSamples: 35 * sampleRate)

    static let supportedLanguages: Set<String> = [
        "ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh"
    ]

    enum ServiceError: LocalizedError {
        case notLoaded
        case emptyAudio
        case invalidConfiguration
        case missingModelFile(String)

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
            }
        }
    }

    /// Picks the prompt language: an explicit supported hint wins, then the
    /// system language, then English. The model's own language detection is
    /// not used: it is less accurate on clips shorter than 4 s.
    static func resolveLanguage(hint: String) -> String {
        let trimmed = hint.trimmingCharacters(in: .whitespaces)
        if supportedLanguages.contains(trimmed) {
            return trimmed
        }
        if let code = Locale.current.language.languageCode?.identifier, supportedLanguages.contains(code) {
            return code
        }
        return "en"
    }

    /// The decode both Cohere engines run: resamples `samples` to 16 kHz, splits
    /// them with `chunker`, skips the chunks without speech, and joins the texts
    /// that `decodeChunk` gives for the rest, in order. A canceled decode gives no
    /// text, also when its last chunk had already started.
    static func transcribe(
        _ samples: [Float],
        sampleRate: Int,
        purpose: TranscriptionPurpose,
        language: String,
        speechDetector: SpeechDetecting,
        onProgress: (TranscriptionProgress) -> Void,
        isolation: isolated (any Actor)? = #isolation,
        decodeChunk: ([Float]) async throws -> (text: String, tokens: Int)
    ) async throws -> String {
        guard !samples.isEmpty else {
            throw ServiceError.emptyAudio
        }
        // Capture runs at the device's native rate (typically 48 kHz); the encoder's
        // baked-in frontend assumes 16 kHz.
        let audio = try AudioResampler.resample(samples, from: max(8_000, sampleRate), to: Self.sampleRate)
        let allChunks = chunker.split(audio)
        let chunks = allChunks.filter { speechDetector.containsSpeech(Array(audio[$0])) }
        if purpose.writesDecodeLog {
            AppLogger.shared.log(
                .info,
                String(
                    format: "cohere transcribe start duration=%.2fs chunks=%d skipped=%d",
                    Double(audio.count) / Double(Self.sampleRate),
                    chunks.count,
                    allChunks.count - chunks.count
                )
            )
        }

        var texts: [String] = []
        for (index, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            onProgress(TranscriptionProgress(chunk: index + 1, totalChunks: chunks.count))
            let started = DispatchTime.now()
            let decoded = try await decodeChunk(Array(audio[chunk]))
            texts.append(decoded.text)
            if purpose.writesDecodeLog {
                AppLogger.shared.log(
                    .info,
                    String(
                        format: "cohere chunk done seconds=%.2f tokens=%d in %.2fs",
                        Double(chunk.count) / Double(Self.sampleRate),
                        decoded.tokens,
                        Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1e9
                    )
                )
            }
        }
        try Task.checkCancellation()

        let text = joinChunkTexts(texts, language: language)
        if purpose.writesDecodeLog {
            AppLogger.shared.log(.info, "cohere transcribe done chars=\(text.count)")
        }
        return text
    }
}
