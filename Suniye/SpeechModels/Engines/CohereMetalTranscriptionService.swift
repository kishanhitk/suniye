import CohereMetal
import Foundation
import Metal
import os

/// Whether this Mac runs Cohere Transcribe on its GPU with cohere-metal. The
/// package's kernels need Metal 4 (macOS 26), and its tuning covers Apple9 GPUs
/// (M3, M4) and later. Other Macs keep the ONNX engine.
enum CohereMetalSupport {
    static let isAvailable: Bool = {
        #if arch(arm64)
        guard #available(macOS 26, *), let device = MTLCreateSystemDefaultDevice() else {
            return false
        }
        return device.supportsFamily(.apple9)
        #else
        return false
        #endif
    }()
}

/// Cohere Transcribe on the Mac's GPU, with cohere-metal and Suniye's 8-bit
/// export. Each chunk is decoded with loop rule v2 (`CohereLoopRule`).
actor CohereMetalTranscriptionService: TranscriptionServiceProtocol {
    private struct LoadedModel {
        let gpu: GPUModel
        let speechDetector: SpeechDetecting
    }

    private var model: LoadedModel?
    private var terms: [String] = []
    /// The graph of `terms` for the loaded model; nil when either is missing.
    private var termGraph: CohereTermGraph?
    /// GPU jobs queued or running: decodes and keep-warm passes.
    private var gpuJobs = 0
    /// When the last GPU job ended.
    private var lastGPUJobEnd: ContinuousClock.Instant?

    /// Serializes every call into the engine, and keeps its GPU waits off the
    /// cooperative pool.
    private static let gpuQueue = DispatchQueue(label: "dev.suniye.cohere-metal", qos: .userInitiated)
    /// A keep-warm call does nothing when the GPU worked this recently.
    private static let keepWarmAfterIdle: Duration = .milliseconds(100)

    func loadModel(config: RecognizerConfig) async throws {
        guard let weightsPath = config.modelPath else {
            throw CohereTranscribe.ServiceError.invalidConfiguration
        }
        for path in [config.tokensPath, weightsPath] where !FileManager.default.fileExists(atPath: path) {
            throw CohereTranscribe.ServiceError.missingModelFile(path)
        }
        let folder = URL(fileURLWithPath: weightsPath).deletingLastPathComponent()
        let language = CohereTranscribe.resolveLanguage(hint: config.language)
        let speechDetector = try SpeechDetector.bundled()

        let started = DispatchTime.now()
        let gpu = try await runOnGPU { _ in try GPUModel(folder: folder, language: language) }
        let engineReady = DispatchTime.now()
        // The first passes wire the weights and build the beam state; pay that
        // here, behind the load spinner, instead of on the user's first sentence.
        try await runOnGPU { _ in try gpu.warmUp() }

        model = LoadedModel(gpu: gpu, speechDetector: speechDetector)
        termGraph = CohereTranscribe.termGraph(terms, vocabulary: gpu.vocabulary)
        AppLogger.shared.log(
            .info,
            String(
                format: "cohere loaded engine=metal language=%@ in %.2fs (warmup %.2fs)",
                language,
                Self.seconds(since: started),
                Self.seconds(since: engineReady)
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
            throw CohereTranscribe.ServiceError.notLoaded
        }
        let gpu = model.gpu
        let termGraph = termGraph
        return try await CohereTranscribe.transcribe(
            samples,
            sampleRate: sampleRate,
            purpose: purpose,
            language: model.gpu.language,
            speechDetector: model.speechDetector,
            onProgress: onProgress
        ) { chunk in
            let decoded = try await runOnGPU { isCancelled in try gpu.decode(chunk, termGraph: termGraph, isCancelled: isCancelled) }
            Self.logFailedSearches(decoded, sampleCount: chunk.count)
            return (decoded.text, decoded.tokens)
        }
    }

    func unloadModel() async {
        model = nil
        termGraph = nil
        lastGPUJobEnd = nil
    }

    func setVocabulary(_ terms: [String]) async {
        self.terms = terms
        termGraph = model.flatMap { CohereTranscribe.termGraph(terms, vocabulary: $0.gpu.vocabulary) }
    }

    /// The GPU lowers its clocks within about 2 s of idle, and a decode after
    /// that runs several times slower. While a dictation records, a short pass
    /// on silence keeps the clocks up, unless a decode just used the GPU.
    func keepWarm() async {
        guard let gpu = model?.gpu, gpuJobs == 0, lastGPUJobEnd.map({ $0.duration(to: .now) >= Self.keepWarmAfterIdle }) ?? true else {
            return
        }
        do {
            try await runOnGPU { _ in try gpu.keepWarm() }
        } catch is CancellationError {
            // The recording ended before the pass started.
        } catch {
            AppLogger.shared.log(.warning, "cohere keep warm failed: \(error.localizedDescription)")
        }
    }

    /// Runs `work` on `gpuQueue`. When the calling task is canceled, a job that
    /// has not started is skipped, and a running one stops at its next check of
    /// the `isCancelled` closure it gets; both throw `CancellationError`.
    private func runOnGPU<T: Sendable>(_ work: @escaping @Sendable (_ isCancelled: @escaping @Sendable () -> Bool) throws -> T) async throws -> T {
        gpuJobs += 1
        defer {
            gpuJobs -= 1
            lastGPUJobEnd = .now
        }
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let isCancelled: @Sendable () -> Bool = { cancelled.withLock { $0 } }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Self.gpuQueue.async {
                    continuation.resume(with: Result {
                        guard !isCancelled() else {
                            throw CancellationError()
                        }
                        return try work(isCancelled)
                    })
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    /// Logs why a chunk needed more than the greedy search.
    private static func logFailedSearches(_ decoded: CohereLoopRule.Decoded, sampleCount: Int) {
        let search: String
        let failed: [(search: String, pass: CohereLoopRule.Pass)]
        switch decoded.search {
        case .greedy:
            return
        case let .beams(failedGreedy):
            search = "beams"
            failed = [("greedy", failedGreedy)]
        case let .halves(failedGreedy, failedBeams):
            search = "halves"
            failed = [("greedy", failedGreedy), ("beams", failedBeams)]
        }
        let facts = failed.map { search, pass in
            "\(search) tokens=\(pass.tokens) ended=\(pass.reachedEnd ? "yes" : "no") repeats=\(CohereLoopRule.longestRepeat(in: pass.text))"
        }
        AppLogger.shared.log(
            .warning,
            String(
                format: "cohere chunk seconds=%.2f search=%@ tokens=%d limit=%d after failed searches: %@",
                Double(sampleCount) / Double(CohereTranscribe.sampleRate),
                search,
                decoded.tokens,
                CohereLoopRule.tokenLimit(sampleCount: sampleCount),
                facts.joined(separator: "; ")
            )
        )
    }

    private static func seconds(since start: DispatchTime) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9
    }
}

/// A loaded cohere-metal engine. `Engine` is not thread-safe, so only
/// `CohereMetalTranscriptionService.gpuQueue` calls into this class.
private final class GPUModel: @unchecked Sendable {
    let language: String
    let vocabulary: CohereVocabulary
    private let engine: CohereMetal.Engine

    /// `vocab.json` of the export: `pieces[id]` is the piece of token `id`.
    private struct VocabularyFile: Decodable {
        let pieces: [String]
    }

    init(folder: URL, language: String) throws {
        // `int4: []`: the export stores 8-bit weights, and no tensor is cut to 4 bits.
        engine = try CohereMetal.Engine(folder: folder, int4: [])
        let file = try JSONDecoder().decode(VocabularyFile.self, from: Data(contentsOf: folder.appendingPathComponent("vocab.json")))
        vocabulary = try CohereVocabulary(pieces: file.pieces)
        self.language = language
    }

    func warmUp() throws {
        try engine.keepWarm()
        try engine.prepareBeamSearch()
    }

    func keepWarm() throws {
        try engine.keepWarm()
    }

    /// With a term graph, the first greedy search has the vocabulary bias, and
    /// the searches after a failed one run without it.
    func decode(_ samples: [Float], termGraph: CohereTermGraph?, isCancelled: @escaping () -> Bool) throws -> CohereLoopRule.Decoded {
        let search = { (samples: [Float], width: Int) in
            try self.search(samples, width: width, isCancelled: isCancelled)
        }
        let greedy = termGraph.map { graph in
            { (samples: [Float]) in try self.biasedGreedySearch(samples, graph: graph, isCancelled: isCancelled) }
        } ?? { try search($0, 1) }
        return try CohereLoopRule.decode(samples, language: language, greedy: greedy, search: search)
    }

    /// Greedy decoding with `CohereBiasedGreedySearch`: the search chooses
    /// each token on the CPU, and the GPU runs one decoder step for it.
    private func biasedGreedySearch(_ samples: [Float], graph: CohereTermGraph, isCancelled: @escaping () -> Bool) throws -> CohereLoopRule.Pass {
        let endOfTextID = vocabulary.endOfTextID
        let result = try engine.transcribeStepped(samples, mode: .clean, language: language, isCancelled: isCancelled) { stepper in
            let tokenLimit = min(stepper.tokenLimit, CohereLoopRule.tokenLimit(sampleCount: stepper.sampleCount))
            let found = try CohereBiasedGreedySearch(graph: graph, endOfTextID: endOfTextID, tokenLimit: tokenLimit)
                .run(prompt: (logits: stepper.promptLogits, cache: 0)) { token, position in
                    (logits: try stepper.logits(after: Int(token), at: position), cache: position + 1)
                }
            return (tokens: found.tokens.map(Int.init), reachedEnd: found.reachedEnd)
        }
        return CohereLoopRule.Pass(text: result.text, tokens: result.tokens, reachedEnd: result.reachedEnd)
    }

    /// Width 1 is greedy decoding. Wider searches always run their beams, score
    /// a text by the mean log-probability of its tokens, and give a beam text no
    /// more tokens than the loop rule allows.
    private func search(_ samples: [Float], width: Int, isCancelled: () -> Bool) throws -> CohereLoopRule.Pass {
        let result = try engine.transcribeBeam(
            samples,
            mode: .clean,
            language: language,
            beamWidth: width,
            marginTau: .infinity,
            lengthAlpha: 1,
            maxBeamTokens: CohereLoopRule.tokenLimit(sampleCount: samples.count),
            isCancelled: isCancelled
        )
        return CohereLoopRule.Pass(text: result.text, tokens: result.tokens, reachedEnd: result.reachedEnd)
    }
}
