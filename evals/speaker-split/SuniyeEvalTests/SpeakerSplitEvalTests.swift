import AVFoundation
import FluidAudio
import XCTest
@testable import Suniye

/// Opt-in driver for `evals/speaker-split`. It skips unless its variables
/// are set; evals/speaker-split/README.md has the full run.
///
/// `testSplitMeeting` splits one meeting's audio into speakers with one
/// method and cuts it into lines as a transcript would show them.
/// `testFixtures` runs the worked examples of `fixtures/` through the same
/// line rules. All times are 16 kHz sample positions.
final class SpeakerSplitEvalTests: XCTestCase {
    struct Turn: Encodable {
        let start: Int
        let end: Int
        let speaker: String
    }

    struct Span: Codable {
        let start: Int
        let end: Int
    }

    private struct MeetingResult: Encodable {
        let meeting: String
        let method: String
        let threshold: Double?
        let audioSamples: Int
        let loadSeconds: Double
        let splitSeconds: Double
        let memoryBytes: Int64
        let turns: [Turn]
        let lines: [Turn]
        let error: String?
    }

    private struct Fixture: Decodable {
        struct Time: Decodable {
            let start: Double
            let end: Double
            let speaker: String?
        }

        let name: String
        let chunks: [Time]
        let turns: [Time]
    }

    private enum EvalError: Error, CustomStringConvertible {
        case badAudio(String)
        case noTurns
        case badInput(String)

        var description: String {
            switch self {
            case let .badAudio(reason): "audio: \(reason)"
            case .noTurns: "the method returned no speaker turns"
            case let .badInput(reason): reason
            }
        }
    }

    static let sampleRate = MeetingAudioFormat.sampleRate
    static let shortestLine = sampleRate

    static func samples(_ seconds: Double) -> Int {
        Int((seconds * Double(sampleRate)).rounded())
    }

    private let environment = ProcessInfo.processInfo.environment

    func testSplitMeeting() async throws {
        guard let audioFolder = environment["SUNIYE_SPEAKER_EVAL_AUDIO"],
              let outFolder = environment["SUNIYE_SPEAKER_EVAL_OUT"],
              let resultFolder = environment["SUNIYE_SPEAKER_EVAL_RESULT"],
              let method = environment["SUNIYE_SPEAKER_EVAL_METHOD"],
              let meeting = environment["SUNIYE_SPEAKER_EVAL_MEETING"],
              let modelFolder = environment["SUNIYE_SPEAKER_EVAL_MODELS"]
        else {
            throw XCTSkip("Set SUNIYE_SPEAKER_EVAL_AUDIO, _OUT, _RESULT, _METHOD, _MEETING and _MODELS to run the speaker split eval.")
        }
        let baseline = Self.footprint().now
        let threshold = environment["SUNIYE_SPEAKER_EVAL_THRESHOLD"].flatMap(Double.init)
        XCTAssertEqual(threshold == nil, method == "O", "every method but O needs one SUNIYE_SPEAKER_EVAL_THRESHOLD")
        let out = URL(fileURLWithPath: outFolder)
        let folder = out.appendingPathComponent(resultFolder)
        let audio = URL(fileURLWithPath: audioFolder).appendingPathComponent("\(meeting).wav")
        let started = folder.appendingPathComponent("\(meeting).started")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: started.path, contents: nil)

        let chunks = try loadOrCutChunks(of: audio, meeting: meeting, out: out)
        var load = 0.0
        var split = 0.0
        var turns: [Turn] = []
        var failure: String?
        do {
            (turns, load, split) = try await run(method, threshold: threshold, audio: audio, meeting: meeting, models: URL(fileURLWithPath: modelFolder))
            if turns.isEmpty {
                throw EvalError.noTurns
            }
        } catch {
            failure = String(describing: error)
        }
        let result = MeetingResult(
            meeting: meeting, method: method, threshold: threshold, audioSamples: chunks.last?.end ?? 0,
            loadSeconds: load, splitSeconds: split, memoryBytes: Self.footprint().peak - baseline,
            turns: turns, lines: failure == nil ? Self.lines(chunks: chunks, turns: turns) : [], error: failure)
        try Self.write(result, to: folder.appendingPathComponent("\(meeting).json"))
        try FileManager.default.removeItem(at: started)
    }

    func testFixtures() throws {
        guard let fixtureFolder = environment["SUNIYE_SPEAKER_EVAL_FIXTURES"],
              let outFolder = environment["SUNIYE_SPEAKER_EVAL_OUT"]
        else {
            throw XCTSkip("Set SUNIYE_SPEAKER_EVAL_FIXTURES and _OUT to run the line rules on the fixtures.")
        }
        let out = URL(fileURLWithPath: outFolder)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let files = try FileManager.default.contentsOfDirectory(atPath: fixtureFolder).filter { $0.hasSuffix(".json") }.sorted()
        XCTAssertFalse(files.isEmpty, "no fixtures in \(fixtureFolder)")
        for file in files {
            let data = try Data(contentsOf: URL(fileURLWithPath: fixtureFolder).appendingPathComponent(file))
            let fixture = try JSONDecoder().decode(Fixture.self, from: data)
            let chunks = fixture.chunks.map { Span(start: Self.samples($0.start), end: Self.samples($0.end)) }
            let turns = fixture.turns.map { Turn(start: Self.samples($0.start), end: Self.samples($0.end), speaker: $0.speaker ?? "") }
            try Self.write(Self.lines(chunks: chunks, turns: turns), to: out.appendingPathComponent("\(fixture.name).lines.json"))
        }
    }

    // MARK: - Line rules

    /// The lines of a track: `chunks` (as `MeetingSegmenter` cut them, with no
    /// gap) cut again where a speaker starts a turn after a time of not
    /// talking; a piece under 1 s joins the piece before it (the first piece
    /// joins the next one) until none is left; each line shows the speaker
    /// with the most time in it.
    static func lines(chunks: [Span], turns: [Turn]) -> [Turn] {
        guard let first = chunks.first, let last = chunks.last else { return [] }
        let talk = talkBySpeaker(turns)
        var cuts = Set(chunks.map(\.start))
        for intervals in talk.values {
            for interval in intervals where interval.start > first.start && interval.start < last.end {
                cuts.insert(interval.start)
            }
        }
        let starts = cuts.sorted()
        var pieces = zip(starts, starts.dropFirst() + [last.end]).map { Span(start: $0, end: $1) }
        while pieces.count > 1, let short = pieces.firstIndex(where: { $0.end - $0.start < shortestLine }) {
            let keep = short == 0 ? 0 : short - 1
            pieces[keep] = Span(start: pieces[keep].start, end: pieces[keep + 1].end)
            pieces.remove(at: keep + 1)
        }
        return pieces.map { Turn(start: $0.start, end: $0.end, speaker: speaker(of: $0, talk: talk, turns: turns)) }
    }

    /// Each speaker's turns, joined where they overlap or touch.
    static func talkBySpeaker(_ turns: [Turn]) -> [String: [Span]] {
        var talk: [String: [Span]] = [:]
        for turn in turns.sorted(by: { ($0.start, $0.end) < ($1.start, $1.end) }) where turn.end > turn.start {
            if let previous = talk[turn.speaker]?.last, turn.start <= previous.end {
                talk[turn.speaker]![talk[turn.speaker]!.count - 1] = Span(start: previous.start, end: max(previous.end, turn.end))
            } else {
                talk[turn.speaker, default: []].append(Span(start: turn.start, end: turn.end))
            }
        }
        return talk
    }

    /// The speaker with the most time in `line`; on a tie, the one whose time
    /// in the line starts first, then the lower name. A line with no speech
    /// shows the speaker of the last turn before it, or of the first turn
    /// after it.
    private static func speaker(of line: Span, talk: [String: [Span]], turns: [Turn]) -> String {
        var best: (time: Int, firstStart: Int, speaker: String)?
        for (speaker, intervals) in talk {
            var time = 0
            var firstStart = Int.max
            for interval in intervals {
                let overlap = min(interval.end, line.end) - max(interval.start, line.start)
                if overlap > 0 {
                    time += overlap
                    firstStart = min(firstStart, max(interval.start, line.start))
                }
            }
            guard time > 0 else { continue }
            if let current = best, (-current.time, current.firstStart, current.speaker) < (-time, firstStart, speaker) {
                continue
            }
            best = (time, firstStart, speaker)
        }
        if let best {
            return best.speaker
        }
        let before = turns.filter { $0.end <= line.start }.max { ($0.end, $1.speaker) < ($1.end, $0.speaker) }
        let after = turns.filter { $0.start >= line.end }.min { ($0.start, $0.speaker) < ($1.start, $1.speaker) }
        return (before ?? after)?.speaker ?? ""
    }

    // MARK: - Chunks

    /// The chunks of the meeting, cut once by the app's `MeetingSegmenter`
    /// for the call track and kept for every method.
    private func loadOrCutChunks(of audio: URL, meeting: String, out: URL) throws -> [Span] {
        let folder = out.appendingPathComponent("chunks")
        let file = folder.appendingPathComponent("\(meeting).json")
        if let data = try? Data(contentsOf: file) {
            return try JSONDecoder().decode([Span].self, from: data)
        }
        let reader = try Self.openAudio(audio)
        var segmenter = MeetingSegmenter(track: .them)
        var chunks: [MeetingAudioChunk] = []
        var position = 0
        let block = AVAudioPCMBuffer(pcmFormat: reader.processingFormat, frameCapacity: AVAudioFrameCount(Self.sampleRate))!
        while reader.framePosition < reader.length {
            try reader.read(into: block)
            let samples = Array(UnsafeBufferPointer(start: block.floatChannelData![0], count: Int(block.frameLength)))
            chunks += segmenter.append(samples, at: position, minimum: MeetingSegmenter.minimumSamples) { _ in false }
            position += samples.count
        }
        if let chunk = segmenter.flush() {
            chunks.append(chunk)
        }
        let spans = chunks.map { Span(start: $0.start, end: $0.end) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.write(spans, to: file)
        return spans
    }

    // MARK: - Methods

    /// Turns of one method, with the seconds to load its models and to split.
    private func run(_ method: String, threshold: Double?, audio: URL, meeting: String, models: URL) async throws -> ([Turn], Double, Double) {
        switch method {
        case "O":
            let start = Date()
            let turns = try referenceTurns(meeting: meeting)
            return (turns, 0, Date().timeIntervalSince(start))
        case "S1", "S2":
            guard let threshold else { throw EvalError.badInput("\(method) needs a threshold") }
            let embedding = method == "S1" ? "nemo_en_titanet_small.onnx" : "wespeaker_en_voxceleb_resnet34.onnx"
            return try splitWithSherpa(
                audio: audio,
                segmentation: models.appendingPathComponent("sherpa/sherpa-onnx-pyannote-segmentation-3-0/model.onnx"),
                embedding: models.appendingPathComponent("sherpa/\(embedding)"),
                threshold: Float(threshold))
        case "F":
            guard let threshold else { throw EvalError.badInput("F needs a threshold") }
            return try await splitWithFluidAudio(audio: audio, models: models.appendingPathComponent("fluidaudio"), threshold: threshold)
        default:
            throw EvalError.badInput("unknown method \(method)")
        }
    }

    private func referenceTurns(meeting: String) throws -> [Turn] {
        guard let folder = environment["SUNIYE_SPEAKER_EVAL_REFS"] else {
            throw EvalError.badInput("method O needs SUNIYE_SPEAKER_EVAL_REFS")
        }
        let text = try String(contentsOf: URL(fileURLWithPath: folder).appendingPathComponent("\(meeting).rttm"), encoding: .utf8)
        return try text.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }.map { line in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 10, let start = Double(fields[3]), let duration = Double(fields[4]) else {
                throw EvalError.badInput("bad line \(line)")
            }
            return Turn(start: Self.samples(start), end: Self.samples(start + duration), speaker: String(fields[7]))
        }
    }

    private func splitWithSherpa(audio: URL, segmentation: URL, embedding: URL, threshold: Float) throws -> ([Turn], Double, Double) {
        let loadStart = Date()
        var config = sherpaOnnxOfflineSpeakerDiarizationConfig(
            segmentation: sherpaOnnxOfflineSpeakerSegmentationModelConfig(
                pyannote: sherpaOnnxOfflineSpeakerSegmentationPyannoteModelConfig(model: segmentation.path),
                numThreads: 4),
            embedding: sherpaOnnxSpeakerEmbeddingExtractorConfig(model: embedding.path, numThreads: 4),
            clustering: sherpaOnnxFastClusteringConfig(threshold: threshold))
        let splitter = SherpaOnnxOfflineSpeakerDiarizationWrapper(config: &config)
        guard splitter.impl != nil else {
            throw EvalError.badInput("sherpa-onnx could not load \(segmentation.lastPathComponent) and \(embedding.lastPathComponent); the host needs the build_sherpa.sh library first on DYLD_LIBRARY_PATH")
        }
        guard splitter.sampleRate == Self.sampleRate else {
            throw EvalError.badAudio("sherpa-onnx wants \(splitter.sampleRate) Hz")
        }
        let samples = try Self.readAll(audio)
        let load = Date().timeIntervalSince(loadStart)
        let splitStart = Date()
        let segments = splitter.process(samples: samples)
        let split = Date().timeIntervalSince(splitStart)
        let turns = segments.map {
            Turn(start: Self.samples(Double($0.start)), end: Self.samples(Double($0.end)), speaker: "S\($0.speaker)")
        }
        return (turns, load, split)
    }

    private func splitWithFluidAudio(audio: URL, models: URL, threshold: Double) async throws -> ([Turn], Double, Double) {
        ModelHub.offlineMode = true
        // prepareModels deletes its folder when a load fails, so it gets a clone
        // of the checked models, never the folder itself.
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.copyItem(at: models, to: cache)
        defer { try? FileManager.default.removeItem(at: cache) }
        let loadStart = Date()
        var config = OfflineDiarizerConfig.default
        config.clustering.threshold = threshold
        let splitter = OfflineDiarizerManager(config: config)
        try await splitter.prepareModels(directory: cache)
        let load = Date().timeIntervalSince(loadStart)
        let splitStart = Date()
        let result = try await splitter.process(audio)
        let split = Date().timeIntervalSince(splitStart)
        let turns = result.segments.map {
            Turn(start: Self.samples(Double($0.startTimeSeconds)), end: Self.samples(Double($0.endTimeSeconds)), speaker: $0.speakerId)
        }
        return (turns, load, split)
    }

    // MARK: - Files and memory

    private static func openAudio(_ url: URL) throws -> AVAudioFile {
        let file = try AVAudioFile(forReading: url)
        let format = file.fileFormat
        guard format.sampleRate == Double(sampleRate), format.channelCount == 1 else {
            throw EvalError.badAudio("\(url.lastPathComponent) is \(format.sampleRate) Hz with \(format.channelCount) channels")
        }
        return file
    }

    private static func readAll(_ url: URL) throws -> [Float] {
        let file = try openAudio(url)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }

    private static func write(_ value: some Encodable, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    /// The process's physical footprint now, and its highest value so far.
    private static func footprint() -> (now: Int64, peak: Int64) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        precondition(status == KERN_SUCCESS, "task_info failed: \(status)")
        return (Int64(info.phys_footprint), info.ledger_phys_footprint_peak)
    }
}
