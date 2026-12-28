import XCTest
@testable import Suniye

/// Opt-in driver for the vocabulary bias of the Cohere engines. It skips unless
/// its files are set; evals/README.md has the full run.
///
/// Both tests load the model in SUNIYE_VOCABULARY_EVAL_MODEL_DIR on the engine
/// of SUNIYE_VOCABULARY_EVAL_ENGINE (`cpu` or `gpu`) through the app's routing
/// service, read the 16 kHz clips of SUNIYE_VOCABULARY_EVAL_CLIPS, give the
/// engine the terms of SUNIYE_VOCABULARY_EVAL_TERMS when it is set, and write
/// SUNIYE_VOCABULARY_EVAL_OUT.
final class CohereVocabularyEvalTests: XCTestCase {
    private struct Clip: Decodable {
        let id: String
        let path: String
    }

    /// One list for every clip, or a list for each clip.
    private struct Terms: Decodable {
        let global: [String]?
        let perClip: [String: [String]]?

        enum CodingKeys: String, CodingKey {
            case global
            case perClip = "per_clip"
        }

        func terms(for clip: String) -> [String] {
            perClip?[clip] ?? global ?? []
        }
    }

    private struct Decode: Encodable {
        let text: String
        let ms: Int
    }

    /// One clip decoded with no terms and, when the run has terms, with them.
    private struct Decodes: Encodable {
        let none: Decode
        let list: Decode?
    }

    private struct KeyUp: Encodable {
        let text: String
        /// Key up to text: the release tail when the decoder asks for it, then `finish`.
        let ms: Int
        let keyUp: String
        /// Nil for a clip without speech.
        let pauseDecodes: Int?
    }

    private struct Report<Result: Encodable>: Encodable {
        let engine: String
        let terms: String?
        let clips: [String: Result]
    }

    private struct EvalError: Error, CustomStringConvertible {
        let description: String
    }

    /// The audio after the speech while the shortcut is still held.
    private static let heldSilence = 0.4
    /// The capture's release tail at key up.
    private static let releaseTailMilliseconds = 200
    /// How often the app calls `keepWarm` while a dictation records.
    private static let keepWarmInterval: Duration = .milliseconds(200)
    private static let environment = ProcessInfo.processInfo.environment

    /// Decodes each clip as a final dictation with no terms and, when the clip
    /// has terms, with them. The order of the two decodes alternates from clip
    /// to clip, so that a slow part of the run affects both decodes equally.
    func testDecodeClips() async throws {
        let setup = try await Self.setUp()
        var results: [String: Decodes] = [:]
        for (index, clip) in setup.clips.enumerated() {
            let decode = { (terms: [String]) in try await Self.decode(clip.samples, terms: terms, service: setup.service) }
            let terms = setup.terms?.terms(for: clip.id) ?? []
            guard !terms.isEmpty else {
                results[clip.id] = Decodes(none: try await decode([]), list: nil)
                continue
            }
            let listFirst = !index.isMultiple(of: 2)
            let first = try await decode(listFirst ? terms : [])
            let second = try await decode(listFirst ? [] : terms)
            results[clip.id] = listFirst ? Decodes(none: second, list: first) : Decodes(none: first, list: second)
        }
        await setup.service.unloadModel()
        try Self.write(Report(engine: setup.engine, terms: setup.termsPath, clips: results), to: setup.output)
    }

    /// Plays each clip in real time to the pause decoder of a dictation that
    /// keeps sentences, with the app's keep-warm calls while it records, then
    /// times key up as the app runs it.
    func testKeyUpTime() async throws {
        let setup = try await Self.setUp()
        var results: [String: KeyUp] = [:]
        for clip in setup.clips {
            await setup.service.setVocabulary(setup.terms?.terms(for: clip.id) ?? [])
            let samples = clip.samples + [Float](repeating: 0, count: Int(Self.heldSilence * Double(CohereTranscribe.sampleRate)))
            let recording = Recording(samples: samples)
            let decoder = DictationPauseDecoder(transcriber: setup.service, sampleRate: CohereTranscribe.sampleRate, decoding: .keepingSentences)
            let service = setup.service
            let keepWarm = Task {
                while !Task.isCancelled {
                    await service.keepWarm()
                    try? await Task.sleep(for: Self.keepWarmInterval)
                }
            }
            await decoder.start { offset in recording.snapshot(from: offset) }
            try await Task.sleep(for: recording.duration)

            let keyUp = ContinuousClock.now
            keepWarm.cancel()
            var captured = samples
            if await decoder.needsReleaseTail() {
                try await Task.sleep(for: .milliseconds(Self.releaseTailMilliseconds))
                captured += [Float](repeating: 0, count: CohereTranscribe.sampleRate * Self.releaseTailMilliseconds / 1_000)
            }
            do {
                let outcome = try await decoder.finish(samples: captured, sampleRate: CohereTranscribe.sampleRate) { _ in }
                results[clip.id] = KeyUp(
                    text: outcome.text,
                    ms: Self.milliseconds(since: keyUp),
                    keyUp: "\(outcome.keyUp)",
                    pauseDecodes: outcome.pauseDecodes
                )
            } catch is NoSpeechDetected {
                results[clip.id] = KeyUp(text: "", ms: Self.milliseconds(since: keyUp), keyUp: "noSpeech", pauseDecodes: nil)
            }
        }
        await setup.service.unloadModel()
        try Self.write(Report(engine: setup.engine, terms: setup.termsPath, clips: results), to: setup.output)
    }

    /// The clip's samples as the capture has recorded them, `duration` after the start.
    private final class Recording: Sendable {
        let samples: [Float]
        let duration: Duration
        private let started = ContinuousClock.now

        init(samples: [Float]) {
            self.samples = samples
            duration = .milliseconds(samples.count * 1_000 / CohereTranscribe.sampleRate)
        }

        func snapshot(from offset: Int) -> AudioSampleSnapshot {
            let elapsed = started.duration(to: .now)
            let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            let recorded = min(samples.count, Int(seconds * Double(CohereTranscribe.sampleRate)))
            return AudioSampleSnapshot(samples: Array(samples[min(offset, recorded) ..< recorded]), sampleRate: CohereTranscribe.sampleRate)
        }
    }

    private struct Setup {
        let engine: String
        let service: RoutingTranscriptionService
        let clips: [(id: String, samples: [Float])]
        let terms: Terms?
        let termsPath: String?
        let output: URL
    }

    private static func setUp() async throws -> Setup {
        guard let engine = environment["SUNIYE_VOCABULARY_EVAL_ENGINE"], ["cpu", "gpu"].contains(engine),
              let modelDirectory = environment["SUNIYE_VOCABULARY_EVAL_MODEL_DIR"], !modelDirectory.isEmpty,
              let clipsPath = environment["SUNIYE_VOCABULARY_EVAL_CLIPS"], !clipsPath.isEmpty,
              let output = environment["SUNIYE_VOCABULARY_EVAL_OUT"], !output.isEmpty else {
            throw XCTSkip("Set SUNIYE_VOCABULARY_EVAL_ENGINE, _MODEL_DIR, _CLIPS and _OUT")
        }
        let termsPath = environment["SUNIYE_VOCABULARY_EVAL_TERMS"].flatMap { $0.isEmpty ? nil : $0 }
        let terms = try termsPath.map { try JSONDecoder().decode(Terms.self, from: Data(contentsOf: URL(fileURLWithPath: $0))) }
        let clips = try JSONDecoder().decode([Clip].self, from: Data(contentsOf: URL(fileURLWithPath: clipsPath))).map { clip in
            (id: clip.id, samples: try SpeechTestAudio.loadWAV(path: clip.path, sampleRate: Double(CohereTranscribe.sampleRate)))
        }
        guard let first = clips.first else {
            throw EvalError(description: "No clips in \(clipsPath)")
        }

        let folder = URL(fileURLWithPath: modelDirectory, isDirectory: true)
        let config = engine == "gpu"
            ? RecognizerConfig(
                modelID: .cohereTranscribe2,
                family: .cohereTranscribeMetal,
                tokensPath: folder.appendingPathComponent("vocab.json").path,
                numThreads: 4,
                modelPath: folder.appendingPathComponent("weights.bin").path,
                language: "en"
            )
            : RecognizerConfig(
                modelID: .cohereTranscribe2,
                family: .cohereTranscribe,
                tokensPath: folder.appendingPathComponent("tokens.txt").path,
                numThreads: 4,
                encoderPath: folder.appendingPathComponent("encoder.int8.onnx").path,
                decoderPath: folder.appendingPathComponent("decoder.int8.onnx").path,
                language: "en"
            )
        let service = RoutingTranscriptionService()
        try await service.loadModel(config: config)
        // The first decode after a load runs slower; keep it out of the timings.
        _ = try await transcribe(first.samples, service: service)
        return Setup(
            engine: engine,
            service: service,
            clips: clips,
            terms: terms,
            termsPath: termsPath,
            output: URL(fileURLWithPath: output)
        )
    }

    private static func decode(_ samples: [Float], terms: [String], service: RoutingTranscriptionService) async throws -> Decode {
        await service.setVocabulary(terms)
        let started = ContinuousClock.now
        let text = try await transcribe(samples, service: service)
        return Decode(text: text, ms: milliseconds(since: started))
    }

    private static func transcribe(_ samples: [Float], service: RoutingTranscriptionService) async throws -> String {
        do {
            return try await service.transcribe(samples: samples, sampleRate: CohereTranscribe.sampleRate)
        } catch is NoSpeechDetected {
            return ""
        }
    }

    private static func write(_ report: some Encodable, to output: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(report).write(to: output)
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let elapsed = start.duration(to: .now)
        return Int(elapsed.components.seconds * 1_000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
    }
}
