import AVFoundation
import XCTest
@testable import Suniye

/// Opt-in driver for `evals/asr-compare` and the speech model measurements.
/// Each test skips unless its folder is set:
///
///   TEST_RUNNER_SUNIYE_ASR_COMPARE_DIR=/abs/path/to/clips \
///   xcodebuild test -project Suniye.xcodeproj -scheme Suniye \
///     -destination 'platform=macOS,arch=arm64' -derivedDataPath .derivedData \
///     -only-testing:SuniyeTests/ASRModelComparisonTests ARCHS=arm64 ONLY_ACTIVE_ARCH=YES
///
/// `testCompareInstalledModelsOverClips` runs every installed speech model over
/// every WAV in SUNIYE_ASR_COMPARE_DIR and writes `<dir>/results.json`. With
/// SUNIYE_ASR_COMPARE_MODEL set to a model ID, only that model runs and
/// `<dir>/results-<model>.json` also holds the process memory, so give each
/// model a process of its own. Audio is fed at the file's own sample rate so
/// each engine's resampling is measured exactly as in the app.
///
/// `testMeetingPass` writes `you.wav` and `them.wav` (16 kHz) of
/// SUNIYE_ASR_COMPARE_MEETING_DIR to a meeting in a temporary MeetingStore, as
/// the app records them, and runs MeetingTranscriber over it, as after a
/// meeting. Parakeet TDT 0.6B v3 loads first as the dictation model, and the
/// model of SUNIYE_ASR_COMPARE_MODEL gets an engine of its own. It writes
/// `<dir>/meeting-<model>.json`.
///
/// SUNIYE_ASR_COMPARE_APP_SUPPORT replaces the Application Support folder that
/// holds `Suniye/models`.
final class ASRModelComparisonTests: XCTestCase {
    private struct Clip: Encodable {
        let file: String
        let seconds: Double
    }

    private struct Decode: Encodable {
        let file: String
        let ms: Int
        let text: String
        let error: String?
    }

    /// Process footprints, as Activity Monitor counts memory. `peakBytes` is the
    /// highest footprint since launch, so it measures the load and the pass only
    /// when it is above `peakBeforeLoadBytes`.
    private struct Memory: Encodable {
        let beforeLoadBytes: UInt64
        let peakBeforeLoadBytes: UInt64
        let peakBytes: UInt64
    }

    private struct ModelRun: Encodable {
        let id: String
        let name: String
        let loadMs: Int
        /// The first decode after the load; the pass decodes its clip again.
        let coldMs: Int?
        /// Set when this model is the only one the process loaded.
        let memory: Memory?
        /// Set when the model could not be loaded; `results` is then empty.
        let error: String?
        let results: [Decode]
    }

    private struct Report: Encodable {
        let generatedAt: String
        let machine: String
        let clips: [Clip]
        let models: [ModelRun]
    }

    private struct MeetingLine: Encodable {
        let track: String
        let start: Int
        let end: Int
        let text: String
    }

    private struct MeetingReport: Encodable {
        let generatedAt: String
        let machine: String
        let model: String
        let name: String
        /// Nil when the model is the dictation model, which is already loaded.
        let loadMs: Int?
        let audioSeconds: Double
        let passSeconds: Double
        /// `beforeLoadBytes` is with the dictation model loaded.
        let memory: Memory
        /// Every transcribed track. A track that the model wrote nothing for has no segment.
        let tracks: [String]
        let segments: [MeetingLine]
    }

    private static let environment = ProcessInfo.processInfo.environment

    func testCompareInstalledModelsOverClips() async throws {
        guard let directory = Self.environment["SUNIYE_ASR_COMPARE_DIR"] else {
            throw XCTSkip("Set SUNIYE_ASR_COMPARE_DIR to a directory of WAV clips")
        }
        let directoryURL = URL(fileURLWithPath: directory, isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory)
            .filter { $0.lowercased().hasSuffix(".wav") }
            .sorted()
        try XCTSkipIf(files.isEmpty, "No .wav clips in \(directory)")

        // Keep each clip at its recorded rate: that is what the capture path hands the engines.
        var clips: [(name: String, samples: [Float], sampleRate: Int)] = []
        for file in files {
            let url = directoryURL.appendingPathComponent(file)
            let rate = try Self.sampleRate(of: url)
            clips.append((file, try SpeechTestAudio.loadWAV(path: url.path, sampleRate: Double(rate)), rate))
        }

        let manager = Self.modelManager()
        let selected = try Self.selectedModel()
        var candidates: [ASRModelID]
        if let selected {
            guard manager.isInstalled(selected) else {
                XCTFail("\(selected.rawValue) is not installed")
                return
            }
            candidates = [selected]
        } else {
            candidates = manager.installedModels()
            if manager.isInstalled(.appleSpeech), await manager.isSystemManagedAssetInstalled(.appleSpeech) {
                candidates.append(.appleSpeech)
            }
        }
        try XCTSkipIf(candidates.isEmpty, "No speech models installed")

        let router = RoutingTranscriptionService()
        var models: [ModelRun] = []
        for modelID in candidates {
            let entry = ASRModelCatalog.entry(for: modelID)
            let beforeLoad = Self.footprint()
            let loadStarted = DispatchTime.now()
            do {
                try await router.loadModel(config: try manager.makeRecognizerConfig(for: modelID))
            } catch {
                models.append(ModelRun(id: modelID.rawValue, name: entry.displayName, loadMs: -1, coldMs: nil, memory: nil, error: error.localizedDescription, results: []))
                print("asr-compare: \(entry.displayName) load failed: \(error.localizedDescription)")
                continue
            }
            let loadMs = Self.elapsedMs(since: loadStarted)

            // The cold decode also warms the model, so the pass numbers are steady-state.
            var coldMs: Int?
            if let first = clips.first {
                let started = DispatchTime.now()
                _ = try? await router.transcribe(samples: first.samples, sampleRate: first.sampleRate)
                coldMs = Self.elapsedMs(since: started)
            }

            var results: [Decode] = []
            for clip in clips {
                let started = DispatchTime.now()
                do {
                    let text = try await router.transcribe(samples: clip.samples, sampleRate: clip.sampleRate)
                    results.append(Decode(file: clip.name, ms: Self.elapsedMs(since: started), text: text, error: nil))
                } catch is NoSpeechDetected {
                    results.append(Decode(file: clip.name, ms: Self.elapsedMs(since: started), text: "", error: nil))
                } catch {
                    results.append(Decode(file: clip.name, ms: Self.elapsedMs(since: started), text: "", error: error.localizedDescription))
                }
            }
            let memory = selected == nil ? nil : Memory(beforeLoadBytes: beforeLoad.current, peakBeforeLoadBytes: beforeLoad.peak, peakBytes: Self.footprint().peak)
            models.append(ModelRun(id: modelID.rawValue, name: entry.displayName, loadMs: loadMs, coldMs: coldMs, memory: memory, error: nil, results: results))
            print("asr-compare: \(entry.displayName) load=\(loadMs)ms " + results.map { "\($0.file)=\($0.ms)ms" }.joined(separator: " "))
        }
        await router.unloadModel()

        let report = Report(
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            machine: Self.machineName(),
            clips: clips.map { Clip(file: $0.name, seconds: Double($0.samples.count) / Double($0.sampleRate)) },
            models: models
        )
        let output = directoryURL.appendingPathComponent(selected.map { "results-\($0.rawValue).json" } ?? "results.json")
        try Self.write(report, to: output)
    }

    func testMeetingPass() async throws {
        guard let directory = Self.environment["SUNIYE_ASR_COMPARE_MEETING_DIR"] else {
            throw XCTSkip("Set SUNIYE_ASR_COMPARE_MEETING_DIR to a folder with you.wav and them.wav")
        }
        let model = try XCTUnwrap(try Self.selectedModel(), "Set SUNIYE_ASR_COMPARE_MODEL to the transcript model")
        let directoryURL = URL(fileURLWithPath: directory, isDirectory: true)

        let storeRoot = FileManager.default.temporaryDirectory.appendingPathComponent("asr-compare-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: storeRoot) }
        let store = MeetingStore(rootDirectory: storeRoot)
        let meeting = MeetingRecord(title: "Meeting pass", startedAt: Date(), tracks: MeetingTrack.allCases, status: .finishing, templateID: "general")
        try await store.create(meeting)
        var audioSamples = 0
        for track in meeting.tracks {
            let path = directoryURL.appendingPathComponent("\(track.rawValue).wav").path
            let samples = try SpeechTestAudio.loadWAV(path: path, sampleRate: Double(MeetingAudioFormat.sampleRate))
            let writer = try MeetingAudioFileWriter(url: store.audioURL(track, for: meeting.id))
            try writer.append(samples)
            try writer.close()
            audioSamples = max(audioSamples, samples.count)
        }

        let manager = Self.modelManager()
        let dictation = RoutingTranscriptionService()
        try await dictation.loadModel(config: try manager.makeRecognizerConfig(for: .parakeetV3))
        let beforeLoad = Self.footprint()
        let engine: RoutingTranscriptionService
        var loadMs: Int?
        if model == .parakeetV3 {
            engine = dictation
        } else {
            engine = RoutingTranscriptionService()
            let loadStarted = DispatchTime.now()
            try await engine.loadModel(config: try manager.makeRecognizerConfig(for: model))
            loadMs = Self.elapsedMs(since: loadStarted)
        }

        let transcriber = MeetingTranscriber(
            meetingID: meeting.id,
            tracks: meeting.tracks,
            store: store,
            makeDetector: { try SpeechDetector.bundled() },
            onProgress: { _ in }
        )
        await transcriber.use(engine) { true }
        // A helper process, such as Qwen3-ASR's, keeps running after a failed pass unless it is unloaded.
        func unloadEngines() async {
            if engine !== dictation {
                await engine.unloadModel()
            }
            await dictation.unloadModel()
        }
        let passStarted = DispatchTime.now()
        let segments: [MeetingSegment]
        do {
            segments = try await transcriber.transcribe()
        } catch {
            await unloadEngines()
            throw error
        }
        let passMs = Self.elapsedMs(since: passStarted)
        let memory = Memory(beforeLoadBytes: beforeLoad.current, peakBeforeLoadBytes: beforeLoad.peak, peakBytes: Self.footprint().peak)
        await unloadEngines()

        let report = MeetingReport(
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            machine: Self.machineName(),
            model: model.rawValue,
            name: ASRModelCatalog.entry(for: model).displayName,
            loadMs: loadMs,
            audioSeconds: Double(audioSamples) / Double(MeetingAudioFormat.sampleRate),
            passSeconds: Double(passMs) / 1000,
            memory: memory,
            tracks: meeting.tracks.map(\.rawValue),
            segments: segments.map { MeetingLine(track: $0.track.rawValue, start: $0.audioStart, end: $0.audioEnd, text: $0.text) }
        )
        try Self.write(report, to: directoryURL.appendingPathComponent("meeting-\(model.rawValue).json"))
    }

    /// The model of SUNIYE_ASR_COMPARE_MODEL, or nil when it is not set.
    private static func selectedModel() throws -> ASRModelID? {
        try environment["SUNIYE_ASR_COMPARE_MODEL"].map { raw in
            try XCTUnwrap(ASRModelID(rawValue: raw), "Unknown model ID \(raw)")
        }
    }

    private static func modelManager() -> ModelManager {
        guard let root = environment["SUNIYE_ASR_COMPARE_APP_SUPPORT"] else {
            return ModelManager()
        }
        return ModelManager(applicationSupportDirectory: URL(fileURLWithPath: root, isDirectory: true))
    }

    private static func write(_ report: some Encodable, to output: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: output)
        print("asr-compare: wrote \(output.path)")
    }

    /// The process footprint now and its highest value since launch.
    private static func footprint() -> (current: UInt64, peak: UInt64) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        precondition(status == KERN_SUCCESS, "task_info failed: \(status)")
        return (info.phys_footprint, UInt64(info.ledger_phys_footprint_peak))
    }

    private static func elapsedMs(since start: DispatchTime) -> Int {
        Int((DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000)
    }

    private static func sampleRate(of url: URL) throws -> Int {
        Int(try AVAudioFile(forReading: url).processingFormat.sampleRate.rounded())
    }

    private static func machineName() -> String {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else {
            return "unknown"
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0) == 0 else {
            return "unknown"
        }
        return String(cString: buffer)
    }
}
