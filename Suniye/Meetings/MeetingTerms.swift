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

    /// A term in more than two lines, and in more than half of them, tells
    /// one line from another too little.
    func isTelling(_ term: String) -> Bool {
        Double(count(of: term)) <= max(2, Double(lineCount) / 2)
    }
}

extension Sequence<Double> {
    /// The sum, the smallest weight first. A `Set` has a new order at each
    /// launch, and a sum in that order has a new last digit: lines of equal
    /// weight would not tie.
    var weightSum: Double {
        sorted().reduce(0, +)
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
        let total = wanted.map(weight).weightSum
        let needed = min(2, wanted.count)
        var found: [(index: Int, share: Double)] = []
        for index in candidates {
            let shared = wanted.intersection(lines[index]).filter(isTelling)
            guard shared.count >= needed else { continue }
            let share = shared.map(weight).weightSum / total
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
    /// does not know keeps its words as they are. `keepsAuxiliaries` false
    /// is for a search: two texts are not about the same thing because both
    /// hold "is". In a claim an auxiliary verb carries meaning ("can" against
    /// "cannot"). Of the words, as `words(in:)` gives them, those in `except`
    /// give no term, and with `only`, no other word gives one.
    static func terms(in text: String, tagger: NLTagger, keepsAuxiliaries: Bool = true, only: Set<String>? = nil, except: Set<String> = []) -> Set<String> {
        tagger.string = text
        var terms = Set<String>()
        let range = text.startIndex ..< text.endIndex
        tagger.enumerateTags(in: range, unit: .word, scheme: .lexicalClass, options: [.omitPunctuation, .omitWhitespace]) { tag, wordRange in
            if let tag, functionWords.contains(tag) {
                return true
            }
            if !except.isEmpty, except.isSuperset(of: words(in: text[wordRange])) {
                return true
            }
            if let only, !only.isSuperset(of: words(in: text[wordRange])) {
                return true
            }
            let lemma = tagger.tag(at: wordRange.lowerBound, unit: .word, scheme: .lemma).0?.rawValue
            let term = (lemma ?? String(text[wordRange])).lowercased()
            if !keepsAuxiliaries, tag == .verb, auxiliaryVerbs.contains(term) {
                return true
            }
            if term.count >= 2 || term.allSatisfy(\.isNumber) {
                terms.insert(term)
            }
            return true
        }
        return terms
    }

    /// The lowercased words of `text` as they are: "check-in" gives two.
    static func words(in text: some StringProtocol) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// The lowercased words of `text` that are no name: the function words
    /// and auxiliary verbs with no capital letter or at the start of the
    /// text, the words with no capital letter that the tagger takes for a
    /// verb, an adjective or an adverb, and the `phraseWords`. "Will" in
    /// "What did Will say?" can be a name; "will" in "Who will send it?" and
    /// "mark" in "Which bugs did we mark?" are not.
    static func nonNameWords(in text: String, tagger: NLTagger) -> Set<String> {
        var plain = phraseWords(in: text, tagger: tagger)
        var named = Set<String>()
        var starts = true
        tagger.string = text
        tagger.enumerateTags(in: text.startIndex ..< text.endIndex, unit: .word, scheme: .lexicalClass, options: [.omitPunctuation, .omitWhitespace]) { tag, wordRange in
            let word = text[wordRange]
            let lemma = tagger.tag(at: wordRange.lowerBound, unit: .word, scheme: .lemma).0?.rawValue
            let isLowercase = word.first?.isUppercase != true
            if tag.map(functionWords.contains) == true || (tag == .verb && auxiliaryVerbs.contains((lemma ?? String(word)).lowercased())) {
                if !starts, !isLowercase {
                    named.insert(word.lowercased())
                } else if isCommon(lemma) {
                    plain.insert(word.lowercased())
                }
            } else if isLowercase, isCommon(lemma), tag.map(plainClasses.contains) == true {
                plain.insert(word.lowercased())
            }
            starts = false
            return true
        }
        return plain.subtracting(named)
    }

    /// The words of `text` with no capital letter that are part of a phrase,
    /// after a determiner, an adjective, a noun or "which": "bill" in "Did we
    /// pay the bill?" and "page" in "the landing page" are no names.
    static func phraseWords(in text: String, tagger: NLTagger) -> Set<String> {
        tagger.string = text
        var words = Set<String>()
        var previous: (tag: NLTag?, word: String)?
        tagger.enumerateTags(in: text.startIndex ..< text.endIndex, unit: .word, scheme: .lexicalClass, options: [.omitPunctuation, .omitWhitespace]) { tag, wordRange in
            let word = text[wordRange]
            if word.first?.isUppercase != true, let previous, previous.tag.map(phraseClasses.contains) == true || previous.word == "which",
               isCommon(tagger.tag(at: wordRange.lowerBound, unit: .word, scheme: .lemma).0?.rawValue) {
                words.insert(word.lowercased())
            }
            previous = (tag, word.lowercased())
            return true
        }
        return words
    }

    /// If a word with the base form `lemma` can be more than a name. "Lena"
    /// is the base form of "lena", and "priya" has none.
    private static func isCommon(_ lemma: String?) -> Bool {
        lemma?.first?.isLowercase == true
    }

    private static let plainClasses: Set<NLTag> = [.verb, .adjective, .adverb]
    private static let phraseClasses: Set<NLTag> = [.determiner, .adjective, .noun]

    private static let functionWords: Set<NLTag> = [.pronoun, .determiner, .preposition, .conjunction, .particle, .interjection, .classifier]
    /// The tagger has no word class for them: "will" in "Marta will send" is
    /// a verb, and "can't" gives the verb "ca". "May" the month is a noun.
    private static let auxiliaryVerbs: Set<String> = [
        "be", "have", "do", "will", "would", "shall", "should", "can", "could", "may", "might", "must", "cannot", "ought",
        "ca", "wo", "'s", "'re", "'m", "'ve", "\u{2019}s", "\u{2019}re", "\u{2019}m", "\u{2019}ve",
    ]
}
