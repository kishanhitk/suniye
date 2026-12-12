import Accelerate
import CoreML
import Foundation

/// The settings of one Core ML Nano release, from its metadata.json.
nonisolated struct NanoMetadata: Decodable, Sendable {
    struct EncoderInput: Decodable, Sendable {
        /// Mel frames.
        let tMel: Int
        /// Encoder frames.
        let tEnc: Int
    }

    let nFft: Int
    let winLength: Int
    let hopLength: Int
    let preEmphasis: Float
    let melBins: Int
    /// Shortest first.
    let encoderInputs: [EncoderInput]
    /// The encoder frames that the decoder's cross attention holds.
    let tEnc: Int
    let maxDecodeTokens: Int
    let decoderLayers: Int
    let crossHeads: Int
    let kvHeads: Int
    let headDim: Int
    let embedDim: Int
    let vocabSize: Int
    let eosTokenId: Int
    let cleanEnglishPrompt: [Int]
}

/// Cohere Transcribe Nano on Core ML: the encoder and the decoder of one release, loaded for the
/// Neural Engine. Not thread-safe: one caller at a time.
nonisolated final class NanoModel {
    static let language = "en"
    /// The longest clip: the largest encoder input holds 35 s.
    static let maxSamples = 35 * CohereTranscribe.sampleRate
    private static let masked = Float16(-10_000)

    let metadata: NanoMetadata
    private let frontEnd: LogMelFrontEnd
    private let vocabulary: CohereVocabulary
    private let encoder: MLModel
    private let decoder: MLModel
    private let embedRows: Data
    private let embedScales: [Float]
    private let ropeCos: [Float16]
    private let ropeSin: [Float16]

    // The decoder inputs, written in place before each step.
    private let tokenEmbed: MLMultiArray
    private let cos: MLMultiArray
    private let sin: MLMultiArray
    private let selfKeys: MLMultiArray
    private let selfValues: MLMultiArray
    private let selfBias: MLMultiArray
    private let crossKeys: MLMultiArray
    private let crossValues: MLMultiArray
    private let crossBias: MLMultiArray
    private let decoderInputs: MLDictionaryFeatureProvider
    /// The cache whose rows `selfKeys` and `selfValues` hold.
    private var loadedCache: DecoderCache = .empty

    enum Failure: Error {
        case missingOutput(String)
        case tooLong(frames: Int)
    }

    /// Loads the compiled models in `compiled` and the side files in `folder`. The first load
    /// after a new compile builds the Neural Engine program, which takes minutes on some phones.
    init(folder: URL, compiled: URL) throws {
        let metadata = try JSONDecoder().decode(NanoMetadata.self, from: Data(contentsOf: folder.appendingPathComponent("metadata.json")))
        self.metadata = metadata
        let frequencies = metadata.nFft / 2 + 1
        frontEnd = try LogMelFrontEnd(
            filters: try Self.values(Float.self, in: folder.appendingPathComponent("mel_filters_\(metadata.melBins)x\(frequencies)_f32.bin")),
            bins: metadata.melBins, fftSize: metadata.nFft, windowLength: metadata.winLength,
            hop: metadata.hopLength, preemphasis: metadata.preEmphasis
        )
        vocabulary = try CohereVocabulary(contentsOf: folder.appendingPathComponent(NanoStore.tokensFile).path)
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndNeuralEngine
        encoder = try MLModel(contentsOf: NanoStore.compiledModel(NanoStore.encoderName, in: compiled), configuration: configuration)
        decoder = try MLModel(contentsOf: NanoStore.compiledModel(NanoStore.decoderName, in: compiled), configuration: configuration)
        let vocabularySize = metadata.vocabSize
        embedRows = try Data(contentsOf: folder.appendingPathComponent("embed_tokens_\(vocabularySize)x\(metadata.embedDim)_i8.bin"), options: .mappedIfSafe)
        embedScales = try Self.values(Float16.self, in: folder.appendingPathComponent("embed_scales_\(vocabularySize)_f16.bin")).map(Float.init)
        let slots = metadata.maxDecodeTokens
        ropeCos = try Self.values(Float16.self, in: folder.appendingPathComponent("dec_rope_cos_\(slots)x\(metadata.headDim)_f16.bin"))
        ropeSin = try Self.values(Float16.self, in: folder.appendingPathComponent("dec_rope_sin_\(slots)x\(metadata.headDim)_f16.bin"))

        let cache = [metadata.decoderLayers, metadata.kvHeads, slots, metadata.headDim]
        let cross = [metadata.decoderLayers, metadata.crossHeads, metadata.tEnc, metadata.headDim]
        tokenEmbed = try Self.array([1, 1, metadata.embedDim])
        cos = try Self.array([1, 1, 1, metadata.headDim])
        sin = try Self.array([1, 1, 1, metadata.headDim])
        selfKeys = try Self.array(cache)
        selfValues = try Self.array(cache)
        selfBias = try Self.array([1, 1, 1, slots + 1])
        crossKeys = try Self.array(cross)
        crossValues = try Self.array(cross)
        crossBias = try Self.array([1, 1, 1, metadata.tEnc])
        decoderInputs = try MLDictionaryFeatureProvider(dictionary: [
            "token_embed": tokenEmbed, "rope_cos": cos, "rope_sin": sin,
            "self_k_cache": selfKeys, "self_v_cache": selfValues, "self_attn_bias": selfBias,
            "cross_k": crossKeys, "cross_v": crossValues, "cross_attn_bias": crossBias,
        ])
    }

    /// The text of one clip at 16 kHz, no longer than the encoder's window, with loop rule v2.
    /// Throws `CancellationError` at the next decoder step after the current task is cancelled.
    func transcribe(_ samples: [Float]) throws -> CohereLoopRule.Decoded {
        try autoreleasepool {
            try CohereLoopRule.decode(samples, language: Self.language) { samples, width in
                try search(samples, width: width)
            }
        }
    }

    /// One search of loop rule v2: greedy for width 1, beams otherwise.
    private func search(_ samples: [Float], width: Int) throws -> CohereLoopRule.Pass {
        guard let features = frontEnd.features(of: samples) else {
            return CohereLoopRule.Pass(text: "", tokens: 1, reachedEnd: true)
        }
        try encode(features, frames: features.count / metadata.melBins)
        let prompt = metadata.cleanEnglishPrompt
        // The token fed at the last cache slot is the last one a text can hold before its end of text.
        let limit = min(CohereLoopRule.tokenLimit(sampleCount: samples.count), metadata.maxDecodeTokens - prompt.count + 1)
        var state = (logits: [Float](), cache: DecoderCache.empty)
        for token in prompt {
            state = try step(token: token, cache: state.cache)
        }
        let decode = { (token: Int64, cache: DecoderCache) in try self.step(token: Int(token), cache: cache) }
        let endOfText = Int64(metadata.eosTokenId)
        let tokens = width == 1
            ? try CohereGreedySearch(endOfTextID: endOfText, tokenLimit: limit).run(prompt: state, decode: decode)
            : try CohereBeamSearch(width: width, endOfTextID: endOfText, tokenLimit: limit).run(prompt: state, decode: decode)
        guard let tokens else {
            return CohereLoopRule.Pass(text: "", tokens: limit, reachedEnd: false)
        }
        return CohereLoopRule.Pass(text: vocabulary.text(for: tokens), tokens: tokens.count + 1, reachedEnd: true)
    }

    /// Runs the encoder on `frames` rows of features, at the shortest input that holds them, and
    /// fills the decoder's cross inputs with its output.
    private func encode(_ features: [Float], frames: Int) throws {
        guard let input = metadata.encoderInputs.first(where: { $0.tMel >= frames }) else {
            throw Failure.tooLong(frames: frames)
        }
        let mel = try Self.array([1, input.tMel, metadata.melBins])
        let melValues = Self.pointer(mel)
        features.withUnsafeBufferPointer { source in
            var from = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: source.baseAddress!), height: 1,
                                     width: vImagePixelCount(source.count), rowBytes: source.count * MemoryLayout<Float>.size)
            var to = vImage_Buffer(data: melValues, height: 1, width: vImagePixelCount(source.count),
                                   rowBytes: source.count * MemoryLayout<Float16>.size)
            vImageConvert_PlanarFtoPlanar16F(&from, &to, vImage_Flags(kvImageNoFlags))
        }
        // The frames left after each of the three subsampling convolutions.
        var lengths = [frames]
        for _ in 0 ..< 3 {
            lengths.append((lengths[lengths.count - 1] - 1) / 2 + 1)
        }
        let inputs = try MLDictionaryFeatureProvider(dictionary: [
            "mel": mel,
            "sub_mask1": try Self.mask([1, 1, input.tMel / 2, 1], valid: lengths[1]),
            "sub_mask2": try Self.mask([1, 1, input.tMel / 4, 1], valid: lengths[2]),
            "sub_mask3": try Self.mask([1, 1, input.tMel / 8, 1], valid: lengths[3]),
            "enc_mask": try Self.mask([1, input.tEnc], valid: lengths[3]),
        ])
        try autoreleasepool {
            let output = try encoder.prediction(from: inputs)
            guard let keys = output.featureValue(for: "cross_k")?.multiArrayValue,
                  let values = output.featureValue(for: "cross_v")?.multiArrayValue
            else { throw Failure.missingOutput("cross_k or cross_v") }
            copyCross(keys, into: crossKeys)
            copyCross(values, into: crossValues)
        }
        let bias = Self.pointer(crossBias)
        for frame in 0 ..< metadata.tEnc {
            bias[frame] = frame < lengths[3] ? 0 : Self.masked
        }
    }

    /// Copies the encoder's frames into the decoder's fixed-length cross input, zeros after them.
    private func copyCross(_ source: MLMultiArray, into target: MLMultiArray) {
        let shape = source.shape.map(\.intValue)
        let strides = source.strides.map(\.intValue)
        let from = Self.pointer(source)
        let to = Self.pointer(target)
        to.initialize(repeating: 0, count: target.count)
        let dimensions = metadata.headDim
        for layer in 0 ..< shape[0] {
            for head in 0 ..< shape[1] {
                for frame in 0 ..< shape[2] {
                    let row = from + layer * strides[0] + head * strides[1] + frame * strides[2]
                    let destination = to + ((layer * metadata.crossHeads + head) * metadata.tEnc + frame) * dimensions
                    Self.copy(row, stride: strides[3], into: destination, count: dimensions)
                }
            }
        }
    }

    /// Runs `token` through the decoder on top of `cache`. Returns the logits for the next token,
    /// and `cache` with the row of `token`.
    private func step(token: Int, cache: DecoderCache) throws -> (logits: [Float], cache: DecoderCache) {
        try Task.checkCancellation()
        let slot = cache.count
        writeEmbedding(of: token)
        let width = metadata.headDim
        ropeCos.withUnsafeBufferPointer { Self.pointer(cos).update(from: $0.baseAddress! + slot * width, count: width) }
        ropeSin.withUnsafeBufferPointer { Self.pointer(sin).update(from: $0.baseAddress! + slot * width, count: width) }
        load(cache)
        let bias = Self.pointer(selfBias)
        for index in 0 ..< metadata.maxDecodeTokens {
            bias[index] = index < slot ? 0 : Self.masked
        }
        bias[metadata.maxDecodeTokens] = 0
        // Core ML's output buffers pile up until an IOSurface allocation fails without this pool.
        return try autoreleasepool {
            let output = try decoder.prediction(from: decoderInputs)
            guard let keys = output.featureValue(for: "new_self_k")?.multiArrayValue,
                  let values = output.featureValue(for: "new_self_v")?.multiArrayValue,
                  let logits = output.featureValue(for: "logits")?.multiArrayValue
            else { throw Failure.missingOutput("new_self_k, new_self_v or logits") }
            let row = DecoderCache.Row(parent: cache.last, keys: rowValues(keys), values: rowValues(values))
            return (logits: Self.floats(logits), cache: DecoderCache(last: row))
        }
    }

    private func writeEmbedding(of token: Int) {
        let width = metadata.embedDim
        var row = [Float](repeating: 0, count: width)
        embedRows.withUnsafeBytes { raw in
            let start = raw.baseAddress!.advanced(by: token * width).assumingMemoryBound(to: Int8.self)
            vDSP_vflt8(start, 1, &row, 1, vDSP_Length(width))
        }
        var scale = embedScales[token]
        vDSP_vsmul(row, 1, &scale, &row, 1, vDSP_Length(width))
        Self.convert(row, into: Self.pointer(tokenEmbed))
    }

    /// Writes the rows of `cache` that the decoder's cache inputs do not hold yet: the rows after
    /// the last one that `cache` shares with the cache loaded before. Slots after the cache's rows
    /// keep old values; the attention bias masks them.
    private func load(_ cache: DecoderCache) {
        var missing: [DecoderCache.Row] = []
        var wanted = cache.last
        var loaded = loadedCache.last
        while (loaded?.count ?? 0) > (wanted?.count ?? 0) {
            loaded = loaded?.parent
        }
        while let row = wanted, row !== loaded {
            missing.append(row)
            wanted = row.parent
            if (loaded?.count ?? 0) > (wanted?.count ?? 0) {
                loaded = loaded?.parent
            }
        }
        for row in missing {
            write(row.keys, into: selfKeys, slot: row.count - 1)
            write(row.values, into: selfValues, slot: row.count - 1)
        }
        loadedCache = cache
    }

    private func write(_ row: [Float16], into cache: MLMultiArray, slot: Int) {
        let to = Self.pointer(cache)
        let width = metadata.headDim
        row.withUnsafeBufferPointer { values in
            for head in 0 ..< metadata.decoderLayers * metadata.kvHeads {
                (to + (head * metadata.maxDecodeTokens + slot) * width).update(from: values.baseAddress! + head * width, count: width)
            }
        }
    }

    /// The new cache row of one decoder output, [layers, heads, 1, dimensions], packed.
    private func rowValues(_ output: MLMultiArray) -> [Float16] {
        let strides = output.strides.map(\.intValue)
        let from = Self.pointer(output)
        let width = metadata.headDim
        let size = metadata.decoderLayers * metadata.kvHeads * width
        return [Float16](unsafeUninitializedCapacity: size) { buffer, count in
            for layer in 0 ..< metadata.decoderLayers {
                for head in 0 ..< metadata.kvHeads {
                    let destination = buffer.baseAddress! + (layer * metadata.kvHeads + head) * width
                    Self.copy(from + layer * strides[0] + head * strides[1], stride: strides[3], into: destination, count: width)
                }
            }
            count = size
        }
    }

    private static func floats(_ array: MLMultiArray) -> [Float] {
        let stride = array.strides.last!.intValue
        let from = pointer(array)
        if stride == 1 {
            return [Float](unsafeUninitializedCapacity: array.count) { buffer, count in
                var source = vImage_Buffer(data: from, height: 1, width: vImagePixelCount(array.count), rowBytes: array.count * MemoryLayout<Float16>.size)
                var target = vImage_Buffer(data: buffer.baseAddress!, height: 1, width: vImagePixelCount(array.count), rowBytes: array.count * MemoryLayout<Float>.size)
                vImageConvert_Planar16FtoPlanarF(&source, &target, vImage_Flags(kvImageNoFlags))
                count = array.count
            }
        }
        return (0 ..< array.count).map { Float(from[$0 * stride]) }
    }

    private static func convert(_ values: [Float], into target: UnsafeMutablePointer<Float16>) {
        values.withUnsafeBufferPointer { source in
            var from = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: source.baseAddress!), height: 1,
                                     width: vImagePixelCount(source.count), rowBytes: source.count * MemoryLayout<Float>.size)
            var to = vImage_Buffer(data: target, height: 1, width: vImagePixelCount(source.count),
                                   rowBytes: source.count * MemoryLayout<Float16>.size)
            vImageConvert_PlanarFtoPlanar16F(&from, &to, vImage_Flags(kvImageNoFlags))
        }
    }

    private static func copy(_ from: UnsafeMutablePointer<Float16>, stride: Int, into to: UnsafeMutablePointer<Float16>, count: Int) {
        if stride == 1 {
            to.update(from: from, count: count)
        } else {
            for index in 0 ..< count {
                to[index] = from[index * stride]
            }
        }
    }

    private static func values<Value>(_: Value.Type, in file: URL) throws -> [Value] {
        try Data(contentsOf: file).withUnsafeBytes { Array($0.bindMemory(to: Value.self)) }
    }

    /// A float16 array of zeros. MLMultiArray does not clear its memory, and a NaN in a masked
    /// attention slot still reaches the output.
    private static func array(_ shape: [Int]) throws -> MLMultiArray {
        let result = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float16)
        pointer(result).initialize(repeating: 0, count: result.count)
        return result
    }

    private static func mask(_ shape: [Int], valid: Int) throws -> MLMultiArray {
        let result = try array(shape)
        let values = pointer(result)
        for index in 0 ..< result.count {
            values[index] = index < valid ? 1 : 0
        }
        return result
    }

    private static func pointer(_ array: MLMultiArray) -> UnsafeMutablePointer<Float16> {
        array.dataPointer.bindMemory(to: Float16.self, capacity: array.count)
    }
}

/// The decoder's self-attention cache of one text: a row of keys and values for each token. A
/// longer text shares the rows of the shorter text it extends, so beams share their common start.
nonisolated struct DecoderCache: Sendable {
    nonisolated final class Row: Sendable {
        let parent: Row?
        /// The rows up to this one.
        let count: Int
        /// [layers, heads, dimensions].
        let keys: [Float16]
        let values: [Float16]

        init(parent: Row?, keys: [Float16], values: [Float16]) {
            self.parent = parent
            count = (parent?.count ?? 0) + 1
            self.keys = keys
            self.values = values
        }
    }

    static let empty = DecoderCache(last: nil)

    let last: Row?

    var count: Int { last?.count ?? 0 }
}
