import Foundation

enum ASRModelFamily: String, Codable {
    case nemoTransducer
    case moonshine
    case senseVoice
    case whisper
    // Apple's on-device SpeechAnalyzer/SpeechTranscriber stack (macOS 26+). Not a
    // sherpa-onnx model family — it is routed to a separate engine and its model
    // asset is managed by the OS rather than downloaded/extracted by us.
    case appleSpeech
    // Cohere Transcribe (Fast-Conformer encoder + autoregressive decoder). sherpa-onnx
    // cannot run this architecture, so it is routed to our own ONNX Runtime engine.
    case cohereTranscribe
    // The same Cohere Transcribe models, exported for cohere-metal, which runs them on
    // the Mac's GPU. Replaces `cohereTranscribe` where `CohereMetalSupport.isAvailable`.
    case cohereTranscribeMetal
    // Qwen3-ASR (audio encoder + Qwen3 LLM) as GGUF, served by the bundled llama.cpp
    // helper; routed to its own engine.
    case qwen3ASR

    /// Whether repeated partial decodes for the live transcription preview are
    /// affordable. Whisper decodes a fixed 30s mel window regardless of input
    /// length, so every ~700ms partial tick would cost a full-window decode and
    /// delay the final decode behind an in-flight partial; the other families
    /// decode roughly proportional to the snapshot length. Apple's stack routes
    /// to a separate engine our partial scheduler doesn't drive, so it opts out.
    /// Cohere decodes at roughly real time, so a partial would never finish
    /// before the next tick. Qwen3-ASR's helper serves one request at a time, so
    /// an in-flight partial would delay the final decode.
    var supportsLivePreview: Bool {
        switch self {
        case .nemoTransducer, .moonshine, .senseVoice:
            return true
        case .whisper, .appleSpeech, .cohereTranscribe, .cohereTranscribeMetal, .qwen3ASR:
            return false
        }
    }
}

/// How a dictation decodes at its pauses while the shortcut is held (`DictationPauseDecoder`).
enum PauseDecoding {
    /// Keeps each finished sentence, so that a decode covers only the sentence in progress.
    case keepingSentences
    /// Decodes the whole dictation at each pause.
    case wholeDictation
}

enum ASRModelID: String, Codable, CaseIterable, Identifiable {
    case parakeetV3
    case parakeetV2English
    case moonshineBase
    case senseVoice
    case whisperTinyEnglish
    case whisperBaseEnglish
    case whisperSmallEnglish
    case whisperLargeV3Turbo
    case whisperDistilLargeV3
    case whisperLargeV3
    case appleSpeech
    case cohereTranscribe2
    case cohereTranscribe2Nano
    case qwen3ASR17B

    /// Nil when a dictation decodes only at key up. Nano writes other words
    /// when a window starts without the audio before it, so it keeps no sentences.
    var pauseDecoding: PauseDecoding? {
        switch self {
        case .cohereTranscribe2:
            return .keepingSentences
        case .cohereTranscribe2Nano:
            return .wholeDictation
        case .parakeetV3, .parakeetV2English, .moonshineBase, .senseVoice, .whisperTinyEnglish, .whisperBaseEnglish,
             .whisperSmallEnglish, .whisperLargeV3Turbo, .whisperDistilLargeV3, .whisperLargeV3, .appleSpeech, .qwen3ASR17B:
            return nil
        }
    }

    var id: String {
        rawValue
    }
}

enum ASRModelBadge: String, Codable, Hashable {
    case recommended = "Recommended"
    case fast = "Fast"
    case balanced = "Balanced"
    case bestQuality = "Best quality"
    case multilingual = "Multilingual"
}

/// One piece of a model file on the fallback host. A GitHub release file can be at
/// most 2 GiB, so a larger file is split into parts that join in order.
struct ASRModelFilePart: Equatable {
    let url: URL
    let sizeBytes: Int64
    let sha256: String
}

struct ASRModelRemoteFile: Equatable {
    let remoteURL: URL
    let destinationRelativePath: String
    let expectedSizeBytes: Int64
    /// Lowercase hex SHA-256 the downloaded file must match.
    let sha256: String
    /// The same file on a second host, for networks that block the host of `remoteURL`.
    /// Empty when the file has no second host.
    let fallbackParts: [ASRModelFilePart]

    init(
        remoteURL: URL,
        destinationRelativePath: String,
        expectedSizeBytes: Int64,
        sha256: String,
        fallbackParts: [ASRModelFilePart] = []
    ) {
        self.remoteURL = remoteURL
        self.destinationRelativePath = destinationRelativePath
        self.expectedSizeBytes = expectedSizeBytes
        self.sha256 = sha256
        self.fallbackParts = fallbackParts
    }
}

enum ASRModelDownloadSource: Equatable {
    case archive(URL)
    case remoteFiles([ASRModelRemoteFile])
    // The model asset is provided and managed by the operating system (e.g. Apple
    // SpeechTranscriber). There is nothing for us to download or extract.
    case systemManaged
}

struct ASRModelFileManifest: Equatable {
    let tokens: String
    let encoder: String?
    let decoder: String?
    let joiner: String?
    let preprocessor: String?
    let uncachedDecoder: String?
    let cachedDecoder: String?
    let model: String?
    /// Files the graphs load themselves (ONNX external-data sidecars); never
    /// passed to a recognizer, but an install without them is broken.
    let sidecars: [String]

    init(
        tokens: String,
        encoder: String? = nil,
        decoder: String? = nil,
        joiner: String? = nil,
        preprocessor: String? = nil,
        uncachedDecoder: String? = nil,
        cachedDecoder: String? = nil,
        model: String? = nil,
        sidecars: [String] = []
    ) {
        self.tokens = tokens
        self.encoder = encoder
        self.decoder = decoder
        self.joiner = joiner
        self.preprocessor = preprocessor
        self.uncachedDecoder = uncachedDecoder
        self.cachedDecoder = cachedDecoder
        self.model = model
        self.sidecars = sidecars
    }

    var requiredRelativePaths: [String] {
        [tokens, encoder, decoder, joiner, preprocessor, uncachedDecoder, cachedDecoder, model]
            .compactMap { $0 } + sidecars
    }
}

struct ASRModelCatalogEntry: Identifiable, Equatable {
    let id: ASRModelID
    let displayName: String
    let description: String
    let family: ASRModelFamily
    let badges: [ASRModelBadge]
    let languageSummary: String
    let speedLabel: String
    let qualityLabel: String
    let estimatedSizeBytes: Int64
    let downloadSource: ASRModelDownloadSource
    let directoryName: String
    let recognizerModelType: String
    let languageHint: String
    let taskHint: String
    let useInverseTextNormalization: Bool
    let manifest: ASRModelFileManifest

    var estimatedSizeText: String {
        "~" + ByteCountFormatter.string(fromByteCount: estimatedSizeBytes, countStyle: .file)
    }

    /// Human-facing size label for the model library. System-managed models have no
    /// download footprint, so they show that they ship with the OS instead of a size.
    var sizeDisplayText: String {
        isSystemManaged ? "Built into macOS" : estimatedSizeText
    }

    /// System-managed entries (Apple SpeechTranscriber) are not downloaded, extracted,
    /// stored on disk, or deletable by us — the OS owns the model asset.
    var isSystemManaged: Bool {
        family == .appleSpeech
    }

    /// Whether this entry can be used on the current device: system-managed entries
    /// need the OS to support them, and Qwen3-ASR needs the bundled llama-server.
    var isAvailableOnThisDevice: Bool {
        switch family {
        case .appleSpeech:
            return AppleSpeechSupport.isAvailable
        case .qwen3ASR:
            return LlamaServer.isSupportedHardware
        case .nemoTransducer, .moonshine, .senseVoice, .whisper, .cohereTranscribe, .cohereTranscribeMetal:
            return true
        }
    }
}

enum ASRModelCatalog {
    static let fallbackOrder: [ASRModelID] = [
        .parakeetV3,
        .parakeetV2English,
        .senseVoice,
        .moonshineBase,
        .whisperLargeV3Turbo,
        .whisperDistilLargeV3,
        .whisperLargeV3,
        .whisperSmallEnglish,
        .whisperBaseEnglish,
        .whisperTinyEnglish,
        .qwen3ASR17B,
        .cohereTranscribe2Nano,
        .cohereTranscribe2
    ]

    /// Catalog entries usable on the current device. Entries the device can't run
    /// (Apple SpeechTranscriber before macOS 26, Qwen3-ASR on Intel) are filtered
    /// out, which cascades through installed-model discovery, fallback, and the UI.
    static var availableEntries: [ASRModelCatalogEntry] {
        entries.filter(\.isAvailableOnThisDevice)
    }

    static let entries: [ASRModelCatalogEntry] = [
        ASRModelCatalogEntry(
            id: .parakeetV3,
            displayName: "Parakeet TDT 0.6B v3",
            description: "Balanced local dictation for everyday multilingual use.",
            family: .nemoTransducer,
            badges: [.recommended, .balanced],
            languageSummary: "25 European languages",
            speedLabel: "Balanced",
            qualityLabel: "Best",
            estimatedSizeBytes: 680_000_000,
            downloadSource: .archive(archiveURL("sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8.tar.bz2")),
            directoryName: "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8",
            recognizerModelType: "nemo_transducer",
            languageHint: "",
            taskHint: "transcribe",
            useInverseTextNormalization: false,
            manifest: ASRModelFileManifest(
                tokens: "tokens.txt",
                encoder: "encoder.int8.onnx",
                decoder: "decoder.int8.onnx",
                joiner: "joiner.int8.onnx"
            )
        ),
        ASRModelCatalogEntry(
            id: .parakeetV2English,
            displayName: "Parakeet TDT 0.6B v2",
            description: "Strong English-focused dictation with a smaller footprint than v3.",
            family: .nemoTransducer,
            badges: [.balanced],
            languageSummary: "English",
            speedLabel: "Balanced",
            qualityLabel: "Better",
            estimatedSizeBytes: 482_468_385,
            downloadSource: .archive(archiveURL("sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8.tar.bz2")),
            directoryName: "sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8",
            recognizerModelType: "nemo_transducer",
            languageHint: "",
            taskHint: "transcribe",
            useInverseTextNormalization: false,
            manifest: ASRModelFileManifest(
                tokens: "tokens.txt",
                encoder: "encoder.int8.onnx",
                decoder: "decoder.int8.onnx",
                joiner: "joiner.int8.onnx"
            )
        ),
        ASRModelCatalogEntry(
            id: .moonshineBase,
            displayName: "Moonshine Base",
            description: "Fast English dictation with a smaller local footprint.",
            family: .moonshine,
            badges: [.fast],
            languageSummary: "English",
            speedLabel: "Fast",
            qualityLabel: "Good",
            estimatedSizeBytes: 285_000_000,
            downloadSource: .archive(archiveURL("sherpa-onnx-moonshine-base-en-int8.tar.bz2")),
            directoryName: "sherpa-onnx-moonshine-base-en-int8",
            recognizerModelType: "",
            languageHint: "",
            taskHint: "transcribe",
            useInverseTextNormalization: false,
            manifest: ASRModelFileManifest(
                tokens: "tokens.txt",
                encoder: "encode.int8.onnx",
                preprocessor: "preprocess.onnx",
                uncachedDecoder: "uncached_decode.int8.onnx",
                cachedDecoder: "cached_decode.int8.onnx"
            )
        ),
        ASRModelCatalogEntry(
            id: .senseVoice,
            displayName: "SenseVoice",
            description: "Multilingual dictation tuned for Chinese, Japanese, Korean, English, and Cantonese.",
            family: .senseVoice,
            badges: [.multilingual],
            languageSummary: "Chinese, English, Japanese, Korean, Cantonese",
            speedLabel: "Balanced",
            qualityLabel: "Better",
            estimatedSizeBytes: 240_000_000,
            downloadSource: .archive(archiveURL("sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17.tar.bz2")),
            directoryName: "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17",
            recognizerModelType: "",
            languageHint: "auto",
            taskHint: "transcribe",
            useInverseTextNormalization: true,
            manifest: ASRModelFileManifest(
                tokens: "tokens.txt",
                model: "model.int8.onnx"
            )
        ),
        ASRModelCatalogEntry(
            id: .appleSpeech,
            displayName: "Apple Speech",
            description: "Apple's built-in on-device transcription. Fast, private, and needs no download — the model ships with macOS 26.",
            family: .appleSpeech,
            badges: [.fast, .multilingual],
            languageSummary: "Follows your system language",
            speedLabel: "Fast",
            qualityLabel: "Better",
            estimatedSizeBytes: 0,
            downloadSource: .systemManaged,
            directoryName: "apple-speech",
            recognizerModelType: "",
            languageHint: "",
            taskHint: "transcribe",
            useInverseTextNormalization: false,
            // Never read: system-managed entries bypass the manifest-based install/config path.
            manifest: ASRModelFileManifest(tokens: "system-managed")
        ),
        whisperEntry(
            id: .whisperTinyEnglish,
            displayName: "Whisper Tiny (English)",
            description: "The smallest Whisper option for quick local English dictation.",
            badges: [.fast],
            languageSummary: "English",
            speedLabel: "Fast",
            qualityLabel: "Basic",
            estimatedSizeBytes: 118_071_777,
            archiveAssetName: "sherpa-onnx-whisper-tiny.en.tar.bz2",
            directoryName: "sherpa-onnx-whisper-tiny.en",
            filePrefix: "tiny.en"
        ),
        whisperEntry(
            id: .whisperBaseEnglish,
            displayName: "Whisper Base (English)",
            description: "A lightweight English Whisper model with a little more headroom than Tiny.",
            badges: [.fast],
            languageSummary: "English",
            speedLabel: "Fast",
            qualityLabel: "Good",
            estimatedSizeBytes: 208_576_005,
            archiveAssetName: "sherpa-onnx-whisper-base.en.tar.bz2",
            directoryName: "sherpa-onnx-whisper-base.en",
            filePrefix: "base.en"
        ),
        whisperEntry(
            id: .whisperSmallEnglish,
            displayName: "Whisper Small (English)",
            description: "A more accurate English Whisper model for longer-form local dictation.",
            badges: [.balanced],
            languageSummary: "English",
            speedLabel: "Balanced",
            qualityLabel: "Better",
            estimatedSizeBytes: 635_693_775,
            archiveAssetName: "sherpa-onnx-whisper-small.en.tar.bz2",
            directoryName: "sherpa-onnx-whisper-small.en",
            filePrefix: "small.en"
        ),
        whisperEntry(
            id: .whisperLargeV3Turbo,
            displayName: "Whisper Large v3 Turbo",
            description: "A faster large Whisper model when you want strong multilingual quality with less wait.",
            badges: [.fast, .bestQuality],
            languageSummary: "Multilingual",
            speedLabel: "Fast",
            qualityLabel: "Best",
            estimatedSizeBytes: 563_790_207,
            archiveAssetName: "sherpa-onnx-whisper-turbo.tar.bz2",
            directoryName: "sherpa-onnx-whisper-turbo",
            filePrefix: "turbo"
        ),
        whisperEntry(
            id: .whisperDistilLargeV3,
            displayName: "Whisper Distil Large v3",
            description: "A distilled large Whisper model that stays accurate while reducing local load time.",
            badges: [.balanced],
            languageSummary: "Multilingual",
            speedLabel: "Balanced",
            qualityLabel: "Best",
            estimatedSizeBytes: 529_350_808,
            archiveAssetName: "sherpa-onnx-whisper-distil-large-v3.tar.bz2",
            directoryName: "sherpa-onnx-whisper-distil-large-v3",
            filePrefix: "distil-large-v3"
        ),
        whisperEntry(
            id: .whisperLargeV3,
            displayName: "Whisper Large v3",
            description: "Broad multilingual coverage when you want the highest-quality fallback.",
            badges: [.bestQuality],
            languageSummary: "Multilingual",
            speedLabel: "Slower",
            qualityLabel: "Best",
            estimatedSizeBytes: 1_700_000_000,
            archiveAssetName: "sherpa-onnx-whisper-large-v3.tar.bz2",
            directoryName: "sherpa-onnx-whisper-large-v3",
            filePrefix: "large-v3"
        ),
        CohereMetalSupport.isAvailable ? cohereTranscribe2OnGPU : cohereTranscribe2,
        CohereMetalSupport.isAvailable ? cohereTranscribe2NanoOnGPU : cohereTranscribe2Nano,
        ASRModelCatalogEntry(
            id: .qwen3ASR17B,
            displayName: "Qwen3-ASR 1.7B",
            description: "Qwen's 1.7-billion-parameter model, among the most accurate here and the strongest for Hindi. It detects the language on its own, writes numbers as words, and uses about 3 GB of memory while loaded.",
            family: .qwen3ASR,
            badges: [.bestQuality, .multilingual],
            languageSummary: "30 languages and 22 Chinese dialects, detected automatically",
            speedLabel: "Slower",
            qualityLabel: "Highest",
            estimatedSizeBytes: 2_520_744_288,
            downloadSource: .remoteFiles([
                qwen3ASRFile("Qwen3-ASR-1.7B-Q8_0.gguf", bytes: 2_165_034_944, sha256: "58e22d0532d4eacaf034cfac17a6fed159f37c41390c710186783be439d1fc57"),
                qwen3ASRFile("mmproj-Qwen3-ASR-1.7B-Q8_0.gguf", bytes: 355_709_344, sha256: "46c1d533af3f354ceb37ce855dbceff7da7fa7cf1e6a523df3b13440bd164c0d")
            ]),
            directoryName: "qwen3-asr-1.7b-q8_0-gguf",
            recognizerModelType: "",
            languageHint: "",
            taskHint: "transcribe",
            useInverseTextNormalization: false,
            // The vocabulary lives inside the GGUF; the audio encoder and its projector
            // are the mmproj file.
            manifest: ASRModelFileManifest(
                tokens: "Qwen3-ASR-1.7B-Q8_0.gguf",
                encoder: "mmproj-Qwen3-ASR-1.7B-Q8_0.gguf",
                model: "Qwen3-ASR-1.7B-Q8_0.gguf"
            )
        )
    ]

    static func entry(for id: ASRModelID) -> ASRModelCatalogEntry {
        guard let entry = entries.first(where: { $0.id == id }) else {
            preconditionFailure("Missing ASR model catalog entry for \(id.rawValue)")
        }
        return entry
    }

    private static func archiveURL(_ assetName: String) -> URL {
        URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/\(assetName)")!
    }

    private static let cohereTranscribe2 = cohereEntry(
        id: .cohereTranscribe2,
        displayName: "Cohere Transcribe 2",
        description: "Cohere's 2-billion-parameter model, among the most accurate here. It is about 2× slower than Parakeet and uses about 4 GB of memory while loaded. Choose it when accuracy matters more than speed.",
        family: .cohereTranscribe,
        badges: [.bestQuality, .multilingual],
        speedLabel: "Slower",
        qualityLabel: "Highest",
        estimatedSizeBytes: 2_193_927_491,
        files: [
            suniyeModelsFile(cohereTranscribe2Files, "tokens.txt", bytes: 207_432, sha256: "21ab6cd6f8e45f78021764f2e904e66434ff3a82508463a7f0a218eada320899"),
            suniyeModelsFile(cohereTranscribe2Files, "encoder.int8.onnx", bytes: 3_408_746, sha256: "81acf11e91f105c95d3eacc9aa7bb2e0f1215a8df17aa56471729569ca0d6a53"),
            suniyeModelsFile(cohereTranscribe2Files, "decoder.int8.onnx", bytes: 151_551_889, sha256: "8aea04cb7e87428af1f072ae7dc3d1b6e6186988af27e2c6479e0af1bcd1ad97"),
            suniyeModelsFile(cohereTranscribe2Files, "encoder.int8.onnx.data0", bytes: 1_897_791_488, sha256: "f2fdd0818871ab1c87d6f91ed45964b77cc50daecab434fc512dcecd402c7049"),
            suniyeModelsFile(cohereTranscribe2Files, "encoder.int8.onnx.data1", bytes: 140_967_936, sha256: "ee9d4bbc2f65c694541f84e1a5ab315c08173b2f74bc2d5b1743cec9051b22a4")
        ],
        directoryName: "cohere-transcribe-2.0-onnx-int8",
        manifest: ASRModelFileManifest(
            tokens: "tokens.txt",
            encoder: "encoder.int8.onnx",
            decoder: "decoder.int8.onnx",
            sidecars: ["encoder.int8.onnx.data0", "encoder.int8.onnx.data1"]
        )
    )

    private static let cohereTranscribe2Nano = cohereEntry(
        id: .cohereTranscribe2Nano,
        displayName: "Cohere Transcribe 2 Nano",
        description: "The small version of Cohere Transcribe 2. It is as fast as Parakeet, more accurate in English, and uses about 1.2 GB of memory while loaded.",
        family: .cohereTranscribe,
        badges: [.balanced, .multilingual],
        speedLabel: "Balanced",
        qualityLabel: "Best",
        estimatedSizeBytes: 486_372_806,
        files: [
            suniyeModelsFile(cohereTranscribe2NanoFiles, "tokens.txt", bytes: 207_432, sha256: "21ab6cd6f8e45f78021764f2e904e66434ff3a82508463a7f0a218eada320899"),
            suniyeModelsFile(cohereTranscribe2NanoFiles, "encoder.int8.onnx", bytes: 1_634_191, sha256: "3f4d235336bee01cbbf83ed4980ed3ab2e2e629fd2353066a5b77c7fd2cb5180"),
            suniyeModelsFile(cohereTranscribe2NanoFiles, "decoder.int8.onnx", bytes: 92_560_367, sha256: "77eb0fdd3817ea24a2cd43f272f495651cccc2fd2d7949575001227ce11ab4ee"),
            suniyeModelsFile(cohereTranscribe2NanoFiles, "encoder.int8.onnx.data0", bytes: 391_970_816, sha256: "e6f2701d1beab1784e13a0bae0aa17a00c93130fa4ad30e6b2d675985ec7fed9")
        ],
        directoryName: "cohere-transcribe-2.0-nano-onnx-int8",
        manifest: ASRModelFileManifest(
            tokens: "tokens.txt",
            encoder: "encoder.int8.onnx",
            decoder: "decoder.int8.onnx",
            sidecars: ["encoder.int8.onnx.data0"]
        )
    )

    private static let cohereTranscribe2OnGPU = cohereEntry(
        id: .cohereTranscribe2,
        displayName: "Cohere Transcribe 2",
        description: "Cohere's 2-billion-parameter model, among the most accurate here. It runs on your Mac's GPU.",
        family: .cohereTranscribeMetal,
        badges: [.bestQuality, .multilingual],
        speedLabel: "Balanced",
        qualityLabel: "Highest",
        estimatedSizeBytes: 2_200_751_272,
        files: [
            gpuFile(cohereTranscribe2GPURelease, "index.json", bytes: 176_715, sha256: "b22d92c6a1ead450c4023e902a03ebbe71a86d80ff8f600fdd2bacc9ebe0f8db"),
            gpuFile(cohereTranscribe2GPURelease, "vocab.json", bytes: 170_589, sha256: "71fdbd5e26b07d5310d59ab46e3dda6e2bc9f143e9ed21a4c47b14ab1604517e"),
            gpuFile(
                cohereTranscribe2GPURelease,
                "weights.bin",
                bytes: 2_200_403_968,
                sha256: "d41b964af96ea417d3314201cd0508470ccbb2113db6c526f87b5526dabb8ea8",
                githubParts: [
                    githubPart(cohereTranscribe2GPURelease, "weights.bin.part0", bytes: 1_100_201_984, sha256: "92d0943e8f1e16cf383b891636c0364878cd1a4daf5ce8e0db8bd852ce617501"),
                    githubPart(cohereTranscribe2GPURelease, "weights.bin.part1", bytes: 1_100_201_984, sha256: "667a913ce18865357d7d5d08ecfba2ec3a3e6457edd1d08d77cb2d34fd4292cd")
                ]
            )
        ],
        directoryName: "cohere-transcribe-2.0-metal-q8",
        manifest: cohereMetalManifest
    )

    private static let cohereTranscribe2NanoOnGPU = cohereEntry(
        id: .cohereTranscribe2Nano,
        displayName: "Cohere Transcribe 2 Nano",
        description: "The small version of Cohere Transcribe 2. It runs on your Mac's GPU and is more accurate than Parakeet in English.",
        family: .cohereTranscribeMetal,
        badges: [.fast, .multilingual],
        speedLabel: "Fast",
        qualityLabel: "Best",
        estimatedSizeBytes: 513_722_007,
        files: [
            gpuFile(cohereTranscribe2NanoGPURelease, "index.json", bytes: 93_242, sha256: "4c2ceed56c5cab0450c5d59cef5cd7e1a35548027b1ea4a29993f41ffb3fca70"),
            gpuFile(cohereTranscribe2NanoGPURelease, "vocab.json", bytes: 170_589, sha256: "71fdbd5e26b07d5310d59ab46e3dda6e2bc9f143e9ed21a4c47b14ab1604517e"),
            gpuFile(cohereTranscribe2NanoGPURelease, "weights.bin", bytes: 513_458_176, sha256: "0d252be1eeaaeaea032457023511e88ed053184cd8dd44a7c508f72a9303a018")
        ],
        directoryName: "cohere-transcribe-2.0-nano-metal-q8",
        manifest: cohereMetalManifest
    )

    /// cohere-metal loads a folder: `index.json` lists the tensors in `weights.bin`,
    /// and `vocab.json` holds the vocabulary.
    private static let cohereMetalManifest = ASRModelFileManifest(
        tokens: "vocab.json",
        model: "weights.bin",
        sidecars: ["index.json"]
    )

    private static let suniyeModelsReleases = URL(string: "https://github.com/kishanhitk/suniye-models/releases/download")!
    private static let suniyeModelsBucket = URL(string: "https://models.suniye.app")!

    /// Suniye's int8 ONNX conversions of the Cohere Transcribe 2 checkpoints
    /// (scripts/cohere_transcribe_export). A GitHub release never changes, so the
    /// files behind the hashes cannot move under us.
    private static let cohereTranscribe2Files = suniyeModelsReleases.appendingPathComponent("cohere-transcribe-2.0-int8-48365bd7-r1")
    private static let cohereTranscribe2NanoFiles = suniyeModelsReleases.appendingPathComponent("cohere-transcribe-2.0-nano-int8-5c711e69-r1")
    /// Suniye's cohere-metal exports (8-bit encoder and decoder) of the same
    /// checkpoints. The bucket locks every object and a GitHub release never changes,
    /// so the files behind the hashes cannot move under us. Each release name is the
    /// same on both hosts.
    private static let cohereTranscribe2GPURelease = "cohere-transcribe-2.0-metal-q8-48365bd7-r1"
    private static let cohereTranscribe2NanoGPURelease = "cohere-transcribe-2.0-nano-metal-q8-5c711e69-r1"

    private static func suniyeModelsFile(_ release: URL, _ name: String, bytes: Int64, sha256: String) -> ASRModelRemoteFile {
        ASRModelRemoteFile(
            remoteURL: release.appendingPathComponent(name),
            destinationRelativePath: name,
            expectedSizeBytes: bytes,
            sha256: sha256
        )
    }

    /// A GPU model file from the bucket, with GitHub as the fallback host. `githubParts`
    /// is needed only when GitHub holds the file as more than one part.
    private static func gpuFile(
        _ release: String,
        _ name: String,
        bytes: Int64,
        sha256: String,
        githubParts: [ASRModelFilePart]? = nil
    ) -> ASRModelRemoteFile {
        ASRModelRemoteFile(
            remoteURL: suniyeModelsBucket.appendingPathComponent(release).appendingPathComponent(name),
            destinationRelativePath: name,
            expectedSizeBytes: bytes,
            sha256: sha256,
            fallbackParts: githubParts ?? [githubPart(release, name, bytes: bytes, sha256: sha256)]
        )
    }

    private static func githubPart(_ release: String, _ name: String, bytes: Int64, sha256: String) -> ASRModelFilePart {
        ASRModelFilePart(
            url: suniyeModelsReleases.appendingPathComponent(release).appendingPathComponent(name),
            sizeBytes: bytes,
            sha256: sha256
        )
    }

    private static func cohereEntry(
        id: ASRModelID,
        displayName: String,
        description: String,
        family: ASRModelFamily,
        badges: [ASRModelBadge],
        speedLabel: String,
        qualityLabel: String,
        estimatedSizeBytes: Int64,
        files: [ASRModelRemoteFile],
        directoryName: String,
        manifest: ASRModelFileManifest
    ) -> ASRModelCatalogEntry {
        ASRModelCatalogEntry(
            id: id,
            displayName: displayName,
            description: description,
            family: family,
            badges: badges,
            languageSummary: "14 languages, follows your system language",
            speedLabel: speedLabel,
            qualityLabel: qualityLabel,
            estimatedSizeBytes: estimatedSizeBytes,
            downloadSource: .remoteFiles(files),
            directoryName: directoryName,
            recognizerModelType: "",
            languageHint: "",
            taskHint: "transcribe",
            useInverseTextNormalization: false,
            manifest: manifest
        )
    }

    /// ggml-org's Q8_0 GGUF conversion of Qwen/Qwen3-ASR-1.7B, pinned to a commit so
    /// the files behind the hashes cannot move under us.
    private static func qwen3ASRFile(_ name: String, bytes: Int64, sha256: String) -> ASRModelRemoteFile {
        ASRModelRemoteFile(
            remoteURL: URL(string: "https://huggingface.co/ggml-org/Qwen3-ASR-1.7B-GGUF/resolve/36a678687ba7d07a74ca70ccb0e36902e005fb80/\(name)")!,
            destinationRelativePath: name,
            expectedSizeBytes: bytes,
            sha256: sha256
        )
    }

    private static func whisperEntry(
        id: ASRModelID,
        displayName: String,
        description: String,
        badges: [ASRModelBadge],
        languageSummary: String,
        speedLabel: String,
        qualityLabel: String,
        estimatedSizeBytes: Int64,
        archiveAssetName: String,
        directoryName: String,
        filePrefix: String
    ) -> ASRModelCatalogEntry {
        ASRModelCatalogEntry(
            id: id,
            displayName: displayName,
            description: description,
            family: .whisper,
            badges: badges,
            languageSummary: languageSummary,
            speedLabel: speedLabel,
            qualityLabel: qualityLabel,
            estimatedSizeBytes: estimatedSizeBytes,
            downloadSource: .archive(archiveURL(archiveAssetName)),
            directoryName: directoryName,
            recognizerModelType: "",
            languageHint: "",
            taskHint: "transcribe",
            useInverseTextNormalization: false,
            manifest: ASRModelFileManifest(
                tokens: "\(filePrefix)-tokens.txt",
                encoder: "\(filePrefix)-encoder.int8.onnx",
                decoder: "\(filePrefix)-decoder.int8.onnx"
            )
        )
    }
}
