import Foundation
import NaturalLanguage

/// How many lines a text has, and how many of them hold a term. Rare terms
/// weigh more.
protocol MeetingTermCounts {
    var lineCount: Int { get }
    func count(of term: String) -> Int
}

extension MeetingTermCounts {
    /// A term that no line holds weighs the most.
    func weight(_ term: String) -> Double {
        log(1 + Double(lineCount) / Double(max(1, count(of: term))))
    }

    /// A term in more than half of the lines tells one line from another too
    /// little.
    func isTelling(_ term: String) -> Bool {
        Double(count(of: term)) <= max(1, Double(lineCount) / 2)
    }
}

/// The terms of each line of a text, and how many lines hold each term.
struct MeetingTerms: MeetingTermCounts, Sendable {
    /// A match carries at least this share of the weight of the wanted
    /// terms.
    static let minimumShare = 0.25

    let lines: [Set<String>]
    /// The number of lines that hold each term.
    private let counts: [String: Int]

    init(lines texts: [String]) {
        let tagger = Self.tagger()
        lines = texts.map { Self.terms(in: $0, tagger: tagger) }
        var counts: [String: Int] = [:]
        for held in lines {
            for term in held {
                counts[term, default: 0] += 1
            }
        }
        self.counts = counts
    }

    var lineCount: Int {
        lines.count
    }

    func count(of term: String) -> Int {
        counts[term] ?? 0
    }

    /// The share of the weight of `wanted` that each matching line among
    /// `candidates` holds. A match shares two telling terms of `wanted` (one,
    /// when `wanted` has one term), and carries `minimumShare` of its weight.
    func shares(of wanted: Set<String>, in candidates: some Sequence<Int>) -> [(index: Int, share: Double)] {
        guard !wanted.isEmpty else { return [] }
        let total = wanted.reduce(0) { $0 + weight($1) }
        let needed = min(2, wanted.count)
        var found: [(index: Int, share: Double)] = []
        for index in candidates {
            let shared = wanted.intersection(lines[index]).filter(isTelling)
            guard shared.count >= needed else { continue }
            let share = shared.reduce(0) { $0 + weight($1) } / total
            if share >= Self.minimumShare {
                found.append((index, share))
            }
        }
        return found
    }

    /// The line among `candidates` with the largest share of `wanted`; the
    /// earlier line on a tie.
    func best(for wanted: Set<String>, in candidates: some Sequence<Int>) -> (index: Int, share: Double)? {
        shares(of: wanted, in: candidates).min { $0.share != $1.share ? $0.share > $1.share : $0.index < $1.index }
    }

    static func tagger() -> NLTagger {
        NLTagger(tagSchemes: [.lemma, .lexicalClass])
    }

    /// The lowercased base forms of the words, without pronouns, articles,
    /// prepositions and other function words; a language that the tagger
    /// does not know keeps its words as they are.
    static func terms(in text: String, tagger: NLTagger) -> Set<String> {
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
