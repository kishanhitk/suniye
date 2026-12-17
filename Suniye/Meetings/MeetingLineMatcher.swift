import Foundation
import NaturalLanguage

/// Finds the transcript lines that share the most words with a line of the
/// summary. It is a text match on the Mac, not the lines that the model read.
struct MeetingLineMatcher: Sendable {
    static let limit = 3
    /// The shared words of a match carry at least this share of the line's
    /// weight.
    static let minimumShare = 0.25

    private let segments: [MeetingSegment]
    private let terms: [Set<String>]
    /// The number of segments that hold each term.
    private let counts: [String: Int]

    init(segments: [MeetingSegment]) {
        self.segments = segments
        let tagger = Self.tagger()
        terms = segments.map { Self.terms(in: $0.text, tagger: tagger) }
        var counts: [String: Int] = [:]
        for held in terms {
            for term in held {
                counts[term, default: 0] += 1
            }
        }
        self.counts = counts
    }

    /// The matches of each line that has some.
    func matches(for lines: some Sequence<String>) -> [String: [MeetingSegment]] {
        let tagger = Self.tagger()
        var found: [String: [MeetingSegment]] = [:]
        for line in lines {
            let segments = matches(for: line, tagger: tagger)
            if !segments.isEmpty {
                found[line] = segments
            }
        }
        return found
    }

    /// Up to `limit` segments, in time order. A segment matches when it
    /// shares two terms of the line that are in at most half of the
    /// segments (one, for a line of one term), and when the shared terms
    /// carry `minimumShare` of the line's weight. Rare terms weigh more.
    private func matches(for line: String, tagger: NLTagger) -> [MeetingSegment] {
        let wanted = Self.terms(in: line, tagger: tagger)
        guard !wanted.isEmpty, !segments.isEmpty else { return [] }
        let total = wanted.reduce(0) { $0 + weight($1) }
        let needed = min(2, wanted.count)
        var scored: [(index: Int, score: Double)] = []
        for (index, held) in terms.enumerated() {
            let shared = wanted.intersection(held).filter(isTelling)
            guard shared.count >= needed else { continue }
            let score = shared.reduce(0) { $0 + weight($1) }
            if score >= Self.minimumShare * total {
                scored.append((index, score))
            }
        }
        return scored
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
            .prefix(Self.limit)
            .map(\.index)
            .sorted()
            .map { segments[$0] }
    }

    /// A term that no segment holds weighs the most.
    private func weight(_ term: String) -> Double {
        log(1 + Double(segments.count) / Double(max(1, counts[term] ?? 0)))
    }

    /// A term in more than half of the segments tells one line from another
    /// too little.
    private func isTelling(_ term: String) -> Bool {
        Double(counts[term] ?? 0) <= max(1, Double(segments.count) / 2)
    }

    private static func tagger() -> NLTagger {
        NLTagger(tagSchemes: [.lemma, .lexicalClass])
    }

    /// The lowercased base forms of the words, without pronouns, articles,
    /// prepositions and other function words; a language that the tagger
    /// does not know keeps its words as they are.
    private static func terms(in text: String, tagger: NLTagger) -> Set<String> {
        tagger.string = text
        var terms = Set<String>()
        let range = text.startIndex ..< text.endIndex
        tagger.enumerateTags(in: range, unit: .word, scheme: .lexicalClass, options: [.omitPunctuation, .omitWhitespace]) { tag, wordRange in
            if let tag, functionWords.contains(tag) {
                return true
            }
            let lemma = tagger.tag(at: wordRange.lowerBound, unit: .word, scheme: .lemma).0?.rawValue
            let term = (lemma ?? String(text[wordRange])).lowercased()
            if term.count >= 2 || term.allSatisfy(\.isNumber) {
                terms.insert(term)
            }
            return true
        }
        return terms
    }

    private static let functionWords: Set<NLTag> = [.pronoun, .determiner, .preposition, .conjunction, .particle, .interjection, .classifier]
}
