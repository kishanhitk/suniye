import Accelerate
import Foundation

/// Model-free parts of the Cohere Transcribe engines on the Mac and on iOS:
/// vocabulary, decoder prompt, token search, loop rule v2, and text assembly.
/// Mirrors the `transformers` `cohere_asr_v2` processor and `generate()`,
/// except where a text is a loop: the token limit, and `CohereLoopRule`.
nonisolated enum CohereTranscribe {
    static let sampleRate = 16_000
    /// A transcript has fewer tokens than this per encoder frame (80 ms).
    static let maxTokensPerEncoderFrame = 2
    static let beamWidth = 4
    private static let noSpaceLanguages: Set<String> = ["ja", "zh"]

    /// Joins per-chunk transcripts the way the reference processor does: drop
    /// empty chunks, single space between chunks, no separator for ja/zh.
    static func joinChunkTexts(_ texts: [String], language: String) -> String {
        let separator = noSpaceLanguages.contains(language) ? "" : " "
        return texts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: separator)
    }
}

/// When a chunk's text is a loop and not a transcript (loop rule v2): its
/// search stopped before the end of text, or it has more than
/// `CohereTranscribe.maxTokensPerEncoderFrame` tokens for each 80 ms of audio,
/// or a phrase of 1 to `longestPhraseWords` words repeats `repeatLimit` or more
/// times in a row. Words are runs of letters, digits and apostrophes; Chinese
/// and Japanese have no spaces, so there a word runs from one punctuation mark
/// to the next.
nonisolated enum CohereLoopRule {
    static let repeatLimit = 8
    static let longestPhraseWords = 4
    private static let samplesPerEncoderFrame = 1_280
    private static let quietWindowSamples = 1_600

    /// The text of one search.
    struct Pass: Sendable {
        let text: String
        /// The tokens decoded for `text`, end of text included when the search reached it.
        let tokens: Int
        /// False when the search stopped before the end of text: at the decoder's
        /// length limit, or with beams, at `tokenLimit`.
        let reachedEnd: Bool
    }

    /// How a chunk got its text. A greedy text that failed the rule is kept for the log.
    enum Search: Sendable {
        case greedy
        case beams(failedGreedy: Pass)
        /// The beam text failed too, so each half of the chunk was decoded alone,
        /// and a half whose text failed was dropped.
        case halves(failedGreedy: Pass, failedBeams: Pass)
    }

    struct Decoded: Sendable {
        let text: String
        /// The tokens of every search whose text is in `text`.
        let tokens: Int
        let search: Search
    }

    /// Decodes one chunk: greedy first, `CohereTranscribe.beamWidth` beams when
    /// the greedy text fails, and each half of the chunk, cut at `quietMiddle`,
    /// when the beam text fails too. `search` runs one search of the given width.
    static func decode(_ samples: [Float], language: String, search: ([Float], Int) throws -> Pass) throws -> Decoded {
        try decode(samples, language: language, greedy: { try search($0, 1) }, search: search)
    }

    /// As `decode(_:language:search:)`, with `greedy` as the first search of
    /// the chunk. The halves get `search` with width 1.
    static func decode(
        _ samples: [Float],
        language: String,
        greedy firstSearch: ([Float]) throws -> Pass,
        search: ([Float], Int) throws -> Pass
    ) throws -> Decoded {
        let greedy = try firstSearch(samples)
        if passes(greedy, sampleCount: samples.count) {
            return Decoded(text: greedy.text, tokens: greedy.tokens, search: .greedy)
        }
        let beams = try search(samples, CohereTranscribe.beamWidth)
        if passes(beams, sampleCount: samples.count) {
            return Decoded(text: beams.text, tokens: beams.tokens, search: .beams(failedGreedy: greedy))
        }
        let cut = quietMiddle(of: samples)
        var texts: [String] = []
        var tokens = 0
        for half in [Array(samples[..<cut]), Array(samples[cut...])] {
            let pass = try search(half, 1)
            if passes(pass, sampleCount: half.count) {
                texts.append(pass.text)
                tokens += pass.tokens
            }
        }
        return Decoded(
            text: CohereTranscribe.joinChunkTexts(texts, language: language),
            tokens: tokens,
            search: .halves(failedGreedy: greedy, failedBeams: beams)
        )
    }

    /// The most tokens, end of text included, that the text of `sampleCount`
    /// samples at 16 kHz can have.
    static func tokenLimit(sampleCount: Int) -> Int {
        let frames = (sampleCount + samplesPerEncoderFrame - 1) / samplesPerEncoderFrame
        return CohereTranscribe.maxTokensPerEncoderFrame * max(1, frames)
    }

    static func passes(_ pass: Pass, sampleCount: Int) -> Bool {
        pass.reachedEnd && pass.tokens <= tokenLimit(sampleCount: sampleCount) && longestRepeat(in: pass.text) < repeatLimit
    }

    /// The most times that one phrase of 1 to `longestPhraseWords` words repeats
    /// in a row. Punctuation between the repeats does not hide them.
    static func longestRepeat(in text: String) -> Int {
        let words = text.lowercased().split { !($0.isLetter || $0.isNumber || $0 == "'") }
        var longest = 1
        for size in 1 ... longestPhraseWords where words.count >= 2 * size {
            for start in 0 ... (words.count - 2 * size) {
                let phrase = words[start ..< start + size]
                var count = 1
                while start + (count + 1) * size <= words.count,
                      words[(start + count * size) ..< (start + (count + 1) * size)].elementsEqual(phrase) {
                    count += 1
                }
                longest = max(longest, count)
            }
        }
        return longest
    }

    /// Where to split a chunk whose text fails even with beams: the middle of
    /// the quietest 100 ms window in the middle half of `samples`.
    static func quietMiddle(of samples: [Float]) -> Int {
        var middle = samples.count / 2
        var lowest = Float.infinity
        var start = samples.count / 4
        while start + quietWindowSamples <= samples.count * 3 / 4 {
            let energy = vDSP.sumOfSquares(samples[start ..< start + quietWindowSamples])
            if energy < lowest {
                lowest = energy
                middle = start + quietWindowSamples / 2
            }
            start += quietWindowSamples
        }
        return middle
    }
}

/// `tokens.txt`: one `piece id` per line, SentencePiece pieces with `▁` word
/// boundaries and `<0xNN>` byte fallbacks.
nonisolated struct CohereVocabulary {
    struct ParseError: LocalizedError {
        let reason: String

        var errorDescription: String? {
            "Invalid Cohere vocabulary: \(reason)"
        }
    }

    let pieces: [String]
    let endOfTextID: Int64
    private let ids: [String: Int64]

    private static let endOfText = "<|endoftext|>"
    static let wordBoundary: Character = "\u{2581}"

    init(contentsOf path: String) throws {
        try self.init(text: String(contentsOfFile: path, encoding: .utf8))
    }

    init(text: String) throws {
        var entries: [(String, Int)] = []
        var maxID = -1
        for line in text.split(whereSeparator: \.isNewline) {
            guard let space = line.lastIndex(of: " "), let id = Int(line[line.index(after: space)...]), id >= 0 else {
                continue
            }
            entries.append((String(line[..<space]), id))
            maxID = max(maxID, id)
        }
        guard maxID >= 0 else {
            throw ParseError(reason: "no `piece id` lines")
        }

        var pieces = [String](repeating: "", count: maxID + 1)
        for (piece, id) in entries {
            pieces[id] = piece
        }
        try self.init(pieces: pieces)
    }

    /// `pieces[id]` is the piece of token `id`.
    init(pieces: [String]) throws {
        var ids: [String: Int64] = [:]
        for (id, piece) in pieces.enumerated() where !piece.isEmpty && ids[piece] == nil {
            ids[piece] = Int64(id)
        }
        guard let endOfTextID = ids[Self.endOfText] else {
            throw ParseError(reason: "missing \(Self.endOfText)")
        }

        self.pieces = pieces
        self.ids = ids
        self.endOfTextID = endOfTextID
    }

    /// Decoder prompt for a punctuated clean transcript, which leaves out
    /// fillers and repeated words. The decoder start token `▁` comes first.
    func promptIDs(language: String) throws -> [Int64] {
        let tokens = [
            String(Self.wordBoundary),
            "<|startofcontext|>",
            "<|startoftranscript|>",
            "<|pnc|>",
            "<|clean|>",
            "<|\(language)|>"
        ]
        return try tokens.map { token in
            guard let id = ids[token] else {
                throw ParseError(reason: "missing prompt token \(token)")
            }
            return id
        }
    }

    /// The token IDs that the model's tokenizer gives `text`: compatibility
    /// normalization, the word-start mark before the text and in place of each
    /// space, then byte-pair merges, the pair that makes the piece with the
    /// lowest ID first. A piece that is not in the vocabulary becomes its UTF-8
    /// bytes as byte-fallback tokens.
    func tokenIDs(for text: String) -> [Int64] {
        let boundary = String(Self.wordBoundary)
        let marked = boundary + text.precomposedStringWithCompatibilityMapping.replacingOccurrences(of: " ", with: boundary)
        var parts = marked.unicodeScalars.map { String($0) }
        while parts.count > 1 {
            var best: (id: Int64, index: Int)?
            for index in 0 ..< parts.count - 1 {
                if let id = ids[parts[index] + parts[index + 1]], id < best?.id ?? .max {
                    best = (id, index)
                }
            }
            guard let best else {
                break
            }
            parts[best.index] += parts.remove(at: best.index + 1)
        }
        return parts.flatMap { part in
            ids[part].map { [$0] } ?? part.utf8.compactMap { ids[String(format: "<0x%02X>", $0)] }
        }
    }

    /// Turns generated token IDs into text: special/control tokens are dropped,
    /// byte-fallback tokens are reassembled into UTF-8, `▁` becomes a space.
    func text(for tokenIDs: [Int64]) -> String {
        var bytes: [UInt8] = []
        for id in tokenIDs {
            guard id >= 0, id < pieces.count else {
                continue
            }
            let piece = pieces[Int(id)]
            if piece.hasPrefix("<|") || piece == "<unk>" || piece == "<pad>" || piece.isEmpty {
                continue
            }
            if let byte = Self.byteFallback(piece) {
                bytes.append(byte)
                continue
            }
            for scalar in piece.unicodeScalars {
                if Character(scalar) == Self.wordBoundary {
                    bytes.append(UInt8(ascii: " "))
                } else {
                    bytes.append(contentsOf: Array(String(scalar).utf8))
                }
            }
        }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func byteFallback(_ piece: String) -> UInt8? {
        guard piece.count == 6, piece.hasPrefix("<0x"), piece.hasSuffix(">") else {
            return nil
        }
        let hex = piece.dropFirst(3).dropLast()
        return UInt8(hex, radix: 16)
    }
}

nonisolated struct CohereGreedySearch {
    let endOfTextID: Int64
    /// The most tokens that a text can have, end of text included.
    let tokenLimit: Int

    init(endOfTextID: Int64, tokenLimit: Int) {
        precondition(tokenLimit > 0, "a search needs a token limit")
        self.endOfTextID = endOfTextID
        self.tokenLimit = tokenLimit
    }

    /// Returns the text without end of text, or nil when the text does not end
    /// within `tokenLimit` tokens. `prompt` and `decode` are as in
    /// `CohereBeamSearch.run`.
    func run<Cache>(
        prompt: (logits: [Float], cache: Cache),
        decode: (_ token: Int64, _ cache: Cache) throws -> (logits: [Float], cache: Cache)
    ) rethrows -> [Int64]? {
        var tokens: [Int64] = []
        var step = prompt
        for length in 1 ... tokenLimit {
            let token = Int64(vDSP.indexOfMaximum(step.logits).0)
            if token == endOfTextID {
                return tokens
            }
            guard length < tokenLimit else {
                break
            }
            tokens.append(token)
            step = try decode(token, step.cache)
        }
        return nil
    }
}

/// Beam search over the decoder's next-token logits, as `generate()` of
/// transformers runs it with `num_beams` = `width` and the default length
/// penalty, except at the token limit: transformers keeps a text that reaches
/// its `max_length` as a result, and this search drops it.
///
/// A beam is a text that has not ended. It scores the sum of its tokens'
/// log-probabilities. A result is a text that has ended. It scores the mean,
/// end of text included, so that a text does not win only because it stops
/// early. Each step:
/// - takes the `2 × width` best continuations of all beams;
/// - keeps a continuation that ends the text as a result only when it is among
///   the `width` best;
/// - makes the `width` best other continuations the beams of the next step,
///   when they are shorter than `tokenLimit`;
/// - stops when there are `width` results and the mean of the best beam is not
///   above the mean of the worst result.
nonisolated struct CohereBeamSearch {
    private struct Beam<Cache> {
        let tokens: [Int64]
        /// The sum of the tokens' log-probabilities.
        let score: Double
        /// The decoder's logits for the next token.
        let logits: [Float]
        /// The decoder's self-attention cache, which holds `tokens`.
        let cache: Cache
    }

    let width: Int
    let endOfTextID: Int64
    /// The most tokens that a text can have, end of text included.
    let tokenLimit: Int

    init(width: Int, endOfTextID: Int64, tokenLimit: Int) {
        precondition(width > 0 && tokenLimit > 0, "a beam search needs a beam and a token limit")
        self.width = width
        self.endOfTextID = endOfTextID
        self.tokenLimit = tokenLimit
    }

    /// Returns the best text without end of text, or nil when no text ends
    /// within `tokenLimit` tokens. `prompt` is the decoder's output after the
    /// prompt. `decode` runs `token` through the decoder on top of `cache`, the
    /// cache of the tokens before it.
    func run<Cache>(
        prompt: (logits: [Float], cache: Cache),
        decode: (_ token: Int64, _ cache: Cache) throws -> (logits: [Float], cache: Cache)
    ) rethrows -> [Int64]? {
        var beams = [Beam(tokens: [], score: 0, logits: prompt.logits, cache: prompt.cache)]
        // The results with the best means, best first; at most `width`.
        var results: [(tokens: [Int64], mean: Double)] = []
        for length in 1 ... tokenLimit {
            let continuations = beams.indices.flatMap { parent in
                candidates(logits: beams[parent].logits).map { candidate in
                    (parent: parent, token: candidate.token, score: beams[parent].score + candidate.logProbability)
                }
            }.sorted { $0.score > $1.score }

            var next: [(parent: Int, token: Int64, score: Double)] = []
            for (rank, continuation) in continuations.prefix(2 * width).enumerated() {
                if continuation.token == endOfTextID {
                    if rank < width {
                        let mean = continuation.score / Double(length)
                        results.insert(
                            (tokens: beams[continuation.parent].tokens, mean: mean),
                            at: results.firstIndex { mean > $0.mean } ?? results.count
                        )
                        if results.count > width {
                            results.removeLast()
                        }
                    }
                } else if next.count < width, length < tokenLimit {
                    next.append(continuation)
                }
            }

            guard let leader = next.first else {
                break
            }
            guard results.count < width || leader.score / Double(length) > results[width - 1].mean else {
                break
            }
            beams = try next.map { continuation in
                let parent = beams[continuation.parent]
                let decoded = try decode(continuation.token, parent.cache)
                return Beam(
                    tokens: parent.tokens + [continuation.token],
                    score: continuation.score,
                    logits: decoded.logits,
                    cache: decoded.cache
                )
            }
        }
        return results.first?.tokens
    }

    /// The `2 × width` most likely next tokens: the most that one beam can add
    /// to the best continuations of a step.
    private func candidates(logits: [Float]) -> [(token: Int64, logProbability: Double)] {
        precondition(!logits.isEmpty, "the decoder returned no logits")
        var remaining = logits
        var top: [(token: Int64, logit: Double)] = []
        for _ in 0 ..< min(2 * width, logits.count) {
            let (index, logit) = vDSP.indexOfMaximum(remaining)
            top.append((token: Int64(index), logit: Double(logit)))
            remaining[Int(index)] = -.infinity
        }
        let maximum = top[0].logit
        let logSum = log(vDSP.sum(vForce.exp(vDSP.add(-maximum, vDSP.floatToDouble(logits)))))
        return top.map { (token: $0.token, logProbability: $0.logit - maximum - logSum) }
    }
}
