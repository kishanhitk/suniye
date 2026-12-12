import CoreML
import Foundation

struct Failure: Error, CustomStringConvertible {
    let description: String
}

struct EncoderInput: Decodable {
    let maxSeconds: Int
    let tMel: Int
    let tEnc: Int
}

struct FileEntry: Decodable {
    let sha256: String
}

struct Metadata: Decodable {
    let encoderInputs: [EncoderInput]
    let tEnc: Int
    let maxDecodeTokens: Int
    let decoderLayers: Int
    let crossHeads: Int
    let kvHeads: Int
    let headDim: Int
    let embedDim: Int
    let vocabSize: Int
    let melBins: Int
    let eosTokenId: Int
    let cleanEnglishPrompt: [Int]
    let files: [String: FileEntry]
}

let maxTokensPerEncoderFrame = 2
let samplesPerEncoderFrame = 1_280

/// The process footprint now and its lifetime peak, as Activity Monitor and Jetsam count it.
func footprint() -> (now: UInt64, peak: UInt64) {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let status = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    precondition(status == KERN_SUCCESS, "task_info failed")
    return (info.phys_footprint, UInt64(info.ledger_phys_footprint_peak))
}

func milliseconds(since start: DispatchTime) -> Double {
    Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6
}

func array(_ shape: [Int]) throws -> MLMultiArray {
    try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float16)
}

func pointer(_ array: MLMultiArray) -> UnsafeMutablePointer<Float16> {
    array.dataPointer.bindMemory(to: Float16.self, capacity: array.count)
}

/// The package compiled into `folder`. A compiled copy is reused only when it was made
/// from a package with the same file hashes in metadata.json.
func compiled(_ package: URL, into folder: URL, meta: Metadata) throws -> (url: URL, compileMs: Double?) {
    let prefix = package.lastPathComponent + "/"
    let source = meta.files.filter { $0.key.hasPrefix(prefix) }.sorted { $0.key < $1.key }
        .map { "\($0.key) \($0.value.sha256)" }.joined(separator: "\n")
    guard !source.isEmpty else {
        throw Failure(description: "metadata.json lists no files of \(package.lastPathComponent)")
    }
    let target = folder.appendingPathComponent(package.deletingPathExtension().lastPathComponent + ".mlmodelc")
    let stamp = folder.appendingPathComponent(target.lastPathComponent + ".source")
    if (try? String(contentsOf: stamp, encoding: .utf8)) == source, FileManager.default.fileExists(atPath: target.path) {
        return (target, nil)
    }
    let start = DispatchTime.now()
    let temporary = try MLModel.compileModel(at: package)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    if FileManager.default.fileExists(atPath: stamp.path) {
        try FileManager.default.removeItem(at: stamp)
    }
    if FileManager.default.fileExists(atPath: target.path) {
        try FileManager.default.removeItem(at: target)
    }
    try FileManager.default.moveItem(at: temporary, to: target)
    try source.write(to: stamp, atomically: true, encoding: .utf8)
    return (target, milliseconds(since: start))
}

final class Nano {
    let meta: Metadata
    let encoder: MLModel
    let decoder: MLModel
    let embedRows: Data
    let embedScales: [Float16]
    let ropeCos: [Float16]
    let ropeSin: [Float16]

    let tokenEmbed: MLMultiArray
    let cos: MLMultiArray
    let sin: MLMultiArray
    let selfK: MLMultiArray
    let selfV: MLMultiArray
    let selfBias: MLMultiArray
    let crossK: MLMultiArray
    let crossV: MLMultiArray
    let crossBias: MLMultiArray
    let decoderInputs: MLDictionaryFeatureProvider

    init(folder: URL, meta: Metadata, encoderURL: URL, decoderURL: URL) throws {
        self.meta = meta
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndNeuralEngine
        encoder = try MLModel(contentsOf: encoderURL, configuration: configuration)
        decoder = try MLModel(contentsOf: decoderURL, configuration: configuration)
        embedRows = try Data(contentsOf: folder.appendingPathComponent("embed_tokens_\(meta.vocabSize)x\(meta.embedDim)_i8.bin"), options: .mappedIfSafe)
        func halfs(_ name: String) throws -> [Float16] {
            let data = try Data(contentsOf: folder.appendingPathComponent(name))
            return data.withUnsafeBytes { Array($0.bindMemory(to: Float16.self)) }
        }
        embedScales = try halfs("embed_scales_\(meta.vocabSize)_f16.bin")
        ropeCos = try halfs("dec_rope_cos_\(meta.maxDecodeTokens)x\(meta.headDim)_f16.bin")
        ropeSin = try halfs("dec_rope_sin_\(meta.maxDecodeTokens)x\(meta.headDim)_f16.bin")

        let cache = [meta.decoderLayers, meta.kvHeads, meta.maxDecodeTokens, meta.headDim]
        let cross = [meta.decoderLayers, meta.crossHeads, meta.tEnc, meta.headDim]
        tokenEmbed = try array([1, 1, meta.embedDim])
        cos = try array([1, 1, 1, meta.headDim])
        sin = try array([1, 1, 1, meta.headDim])
        selfK = try array(cache)
        selfV = try array(cache)
        selfBias = try array([1, 1, 1, meta.maxDecodeTokens + 1])
        crossK = try array(cross)
        crossV = try array(cross)
        crossBias = try array([1, 1, 1, meta.tEnc])
        decoderInputs = try MLDictionaryFeatureProvider(dictionary: [
            "token_embed": tokenEmbed, "rope_cos": cos, "rope_sin": sin,
            "self_k_cache": selfK, "self_v_cache": selfV, "self_attn_bias": selfBias,
            "cross_k": crossK, "cross_v": crossV, "cross_attn_bias": crossBias,
        ])
    }

    /// Fills the cross inputs from the mel frames. Returns the encoder milliseconds.
    func encode(mel: [Float16], frames: Int) throws -> Double {
        guard let bucket = meta.encoderInputs.first(where: { $0.tMel >= frames }) else {
            throw Failure(description: "\(frames) mel frames are more than the longest input")
        }
        let melArray = try array([1, bucket.tMel, meta.melBins])
        let melPointer = pointer(melArray)
        melPointer.initialize(repeating: 0, count: melArray.count)
        mel.withUnsafeBufferPointer { melPointer.update(from: $0.baseAddress!, count: mel.count) }
        var lengths = [frames]
        for _ in 0 ..< 3 {
            lengths.append((lengths[lengths.count - 1] - 1) / 2 + 1)
        }
        func mask(_ shape: [Int], valid: Int) throws -> MLMultiArray {
            let result = try array(shape)
            let values = pointer(result)
            for index in 0 ..< result.count {
                values[index] = index < valid ? 1 : 0
            }
            return result
        }
        let inputs = try MLDictionaryFeatureProvider(dictionary: [
            "mel": melArray,
            "sub_mask1": try mask([1, 1, bucket.tMel / 2, 1], valid: lengths[1]),
            "sub_mask2": try mask([1, 1, bucket.tMel / 4, 1], valid: lengths[2]),
            "sub_mask3": try mask([1, 1, bucket.tMel / 8, 1], valid: lengths[3]),
            "enc_mask": try mask([1, bucket.tEnc], valid: lengths[3]),
        ])
        let start = DispatchTime.now()
        try autoreleasepool {
            let output = try encoder.prediction(from: inputs)
            guard let keys = output.featureValue(for: "cross_k")?.multiArrayValue,
                  let values = output.featureValue(for: "cross_v")?.multiArrayValue else {
                throw Failure(description: "the encoder returned no cross_k or cross_v")
            }
            copyCross(keys, into: crossK)
            copyCross(values, into: crossV)
        }
        let elapsed = milliseconds(since: start)
        let bias = pointer(crossBias)
        for index in 0 ..< meta.tEnc {
            bias[index] = index < lengths[3] ? 0 : -10_000
        }
        return elapsed
    }

    private func copyCross(_ source: MLMultiArray, into target: MLMultiArray) {
        let shape = source.shape.map(\.intValue)
        let strides = source.strides.map(\.intValue)
        let from = pointer(source)
        let to = pointer(target)
        to.initialize(repeating: 0, count: target.count)
        for layer in 0 ..< shape[0] {
            for head in 0 ..< shape[1] {
                for frame in 0 ..< shape[2] {
                    let base = layer * strides[0] + head * strides[1] + frame * strides[2]
                    let row = to + ((layer * meta.crossHeads + head) * target.shape[2].intValue + frame) * meta.headDim
                    for dimension in 0 ..< shape[3] {
                        row[dimension] = from[base + dimension * strides[3]]
                    }
                }
            }
        }
    }

    /// Runs `token` at `slot` and returns the most likely next token. The pool frees
    /// Core ML's output buffers after each step; without it they pile up until the
    /// IOSurface allocation fails.
    private func step(token: Int, slot: Int) throws -> Int {
        let embed = pointer(tokenEmbed)
        let scale = Float(embedScales[token])
        embedRows.withUnsafeBytes { raw in
            let row = raw.baseAddress!.advanced(by: token * meta.embedDim).assumingMemoryBound(to: Int8.self)
            for index in 0 ..< meta.embedDim {
                embed[index] = Float16(Float(row[index]) * scale)
            }
        }
        for index in 0 ..< meta.headDim {
            pointer(cos)[index] = ropeCos[slot * meta.headDim + index]
            pointer(sin)[index] = ropeSin[slot * meta.headDim + index]
        }
        let bias = pointer(selfBias)
        for index in 0 ..< meta.maxDecodeTokens {
            bias[index] = index < slot ? 0 : -10_000
        }
        bias[meta.maxDecodeTokens] = 0
        return try autoreleasepool {
            let output = try decoder.prediction(from: decoderInputs)
            guard let newK = output.featureValue(for: "new_self_k")?.multiArrayValue,
                  let newV = output.featureValue(for: "new_self_v")?.multiArrayValue,
                  let logits = output.featureValue(for: "logits")?.multiArrayValue else {
                throw Failure(description: "the decoder returned no new_self_k, new_self_v or logits")
            }
            write(newK, into: selfK, slot: slot)
            write(newV, into: selfV, slot: slot)
            return argmax(logits)
        }
    }

    private func write(_ row: MLMultiArray, into cache: MLMultiArray, slot: Int) {
        let strides = row.strides.map(\.intValue)
        let from = pointer(row)
        let to = pointer(cache)
        for layer in 0 ..< meta.decoderLayers {
            for head in 0 ..< meta.kvHeads {
                let target = to + ((layer * meta.kvHeads + head) * meta.maxDecodeTokens + slot) * meta.headDim
                let base = layer * strides[0] + head * strides[1]
                for dimension in 0 ..< meta.headDim {
                    target[dimension] = from[base + dimension * strides[3]]
                }
            }
        }
    }

    private func argmax(_ logits: MLMultiArray) -> Int {
        let values = pointer(logits)
        let stride = logits.strides.last!.intValue
        var best = 0
        var bestValue = -Float.infinity
        for index in 0 ..< logits.count {
            let value = Float(values[index * stride])
            if value > bestValue {
                bestValue = value
                best = index
            }
        }
        return best
    }

    /// Greedy search as CohereGreedySearch: nil when no end of text within `limit` tokens.
    func greedy(limit: Int) throws -> (tokens: [Int]?, steps: Int) {
        pointer(selfK).initialize(repeating: 0, count: selfK.count)
        pointer(selfV).initialize(repeating: 0, count: selfV.count)
        var next = 0
        var slot = 0
        for token in meta.cleanEnglishPrompt {
            next = try step(token: token, slot: slot)
            slot += 1
        }
        var tokens: [Int] = []
        for length in 1 ... limit {
            let token = next
            if token == meta.eosTokenId {
                return (tokens, slot)
            }
            guard length < limit else {
                break
            }
            tokens.append(token)
            next = try step(token: token, slot: slot)
            slot += 1
        }
        return (nil, slot)
    }
}

struct Clip {
    let name: String
    let mel: [Float16]
    let frames: Int
    let samples: Int
}

/// Decodes every clip in `melFolder` once after one untimed warm-up decode. Each clip is
/// read just before its decode, so the footprint holds one clip at a time. `stage` is
/// called after the compile, after the load and after the warm-up decode. Returns the
/// report (written as JSON by the callers) and a one-line summary.
func runBench(
    folder: URL, compiledFolder: URL, melFolder: URL, sampleFolder: URL, stage: (String) -> Void = { _ in }
) throws -> (report: [String: Any], summary: String) {
    let meta = try JSONDecoder().decode(Metadata.self, from: Data(contentsOf: folder.appendingPathComponent("metadata.json")))

    let encoderModel = try compiled(folder.appendingPathComponent("CohereNanoEncoder.mlpackage"), into: compiledFolder, meta: meta)
    let decoderModel = try compiled(folder.appendingPathComponent("CohereNanoDecoder.mlpackage"), into: compiledFolder, meta: meta)
    stage("compiled")
    let beforeLoad = footprint()
    let loadStart = DispatchTime.now()
    let nano = try Nano(folder: folder, meta: meta, encoderURL: encoderModel.url, decoderURL: decoderModel.url)
    let loadMs = milliseconds(since: loadStart)
    let afterLoad = footprint()
    stage("loaded")

    let names = try FileManager.default.contentsOfDirectory(atPath: melFolder.path).filter { $0.hasSuffix(".mel") }.sorted()
    guard !names.isEmpty else {
        throw Failure(description: "no .mel files in \(melFolder.path)")
    }
    func clip(_ name: String) throws -> Clip {
        let stem = String(name.dropLast(4))
        let data = try Data(contentsOf: melFolder.appendingPathComponent(name))
        let mel = data.withUnsafeBytes { Array($0.bindMemory(to: Float16.self)) }
        guard !mel.isEmpty, mel.count % meta.melBins == 0 else {
            throw Failure(description: "\(name) does not hold one or more whole frames of \(meta.melBins) bins")
        }
        let samples = try FileManager.default.attributesOfItem(atPath: sampleFolder.appendingPathComponent(stem + ".f32").path)[.size] as! Int / 4
        return Clip(name: stem, mel: mel, frames: mel.count / meta.melBins, samples: samples)
    }

    func decode(_ clip: Clip) throws -> [String: Any] {
        let start = DispatchTime.now()
        let encoderMs = try nano.encode(mel: clip.mel, frames: clip.frames)
        let frames = (clip.samples + samplesPerEncoderFrame - 1) / samplesPerEncoderFrame
        let ruleLimit = maxTokensPerEncoderFrame * max(1, frames)
        let limit = min(ruleLimit, meta.maxDecodeTokens - meta.cleanEnglishPrompt.count + 1)
        let (tokens, steps) = try nano.greedy(limit: limit)
        let ms = milliseconds(since: start)
        return [
            "file": clip.name + ".wav", "ms": (ms * 10).rounded() / 10, "encoderMs": (encoderMs * 10).rounded() / 10,
            "decoderSteps": steps, "reachedEnd": tokens != nil, "tokenIds": tokens ?? [],
        ]
    }

    let coldMs = try {
        let first = try clip(names[0])
        let start = DispatchTime.now()
        _ = try decode(first)
        return milliseconds(since: start)
    }()
    let afterFirstDecode = footprint()
    stage("first decode")
    var results: [[String: Any]] = []
    for name in names {
        try autoreleasepool {
            results.append(try decode(clip(name)))
        }
    }
    let end = footprint()
    let report: [String: Any] = [
        "compileMs": [encoderModel.compileMs, decoderModel.compileMs].compactMap { $0 },
        "loadMs": loadMs,
        "coldMs": coldMs,
        "memory": [
            "beforeLoadBytes": beforeLoad.now, "peakBeforeLoadBytes": beforeLoad.peak,
            "afterLoadBytes": afterLoad.now, "peakAfterFirstDecodeBytes": afterFirstDecode.peak,
            "peakBytes": end.peak, "endBytes": end.now,
        ],
        "results": results,
    ]
    let times = results.map { $0["ms"] as! Double }.sorted()
    let steps = results.map { $0["decoderSteps"] as! Int }.reduce(0, +)
    let decodeTotal = times.reduce(0, +)
    let peak = end.peak > beforeLoad.peak
        ? String(format: "+%.0f MiB", (Double(end.peak) - Double(beforeLoad.now)) / 1_048_576) : "not measured"
    return (report, String(
        format: "%d clips: load %.0f ms, cold %.0f ms, median %.1f ms, p95 %.1f ms, %.2f ms decode time per decoder step (encoder included), footprint after load +%.0f MiB, peak %@",
        results.count, loadMs, coldMs, (times[(times.count - 1) / 2] + times[times.count / 2]) / 2, times[Int((Double(times.count) * 0.95).rounded(.up)) - 1],
        decodeTotal / Double(steps), (Double(afterLoad.now) - Double(beforeLoad.now)) / 1_048_576, peak
    ))
}
