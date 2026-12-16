import Foundation
import SuniyeTyping

/// Finds emoji by English words: Unicode's CLDR names and keywords, from emoji-search.txt.
struct EmojiSearch {
    private struct Entry {
        let emoji: String
        /// The Unicode emoji version that added it.
        let version: Double
        let nameWords: [Substring]
        let keywords: [Substring]

        /// How the emoji's words hold the query's words, or nil when a query word starts none of them.
        func match(_ words: [String]) -> Match? {
            var match = Match()
            for word in words {
                let nameWhole = nameWords.contains { $0 == word }
                let nameStart = nameWhole || nameWords.contains { $0.hasPrefix(word) }
                let keywordWhole = keywords.contains { $0 == word }
                guard nameStart || keywordWhole || keywords.contains(where: { $0.hasPrefix(word) }) else { return nil }
                match.whole = match.whole && (nameWhole || keywordWhole)
                match.inName = match.inName && nameWhole
                match.startsName = match.startsName && nameStart
            }
            match.named = nameWords.elementsEqual(words) { $0 == $1 }
            return match
        }
    }

    private struct Match {
        /// Each query word is one of the emoji's words.
        var whole = true
        /// Each query word is a word of the name.
        var inName = true
        /// Each query word starts a word of the name.
        var startsName = true
        /// The query is the name.
        var named = false
    }

    private let entries: [Entry]

    /// - Parameter text: one line per emoji, in the panel's order: the emoji, its Unicode emoji
    ///   version, its name and its other keywords, separated by tabs, the words in the form that
    ///   `words(_:)` gives.
    init(text: String) {
        entries = text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count == 4, let version = Double(parts[1]) else { return nil }
            return Entry(emoji: String(parts[0]), version: version, nameWords: parts[2].split(separator: " "), keywords: parts[3].split(separator: " "))
        }
    }

    static func load(from bundle: Bundle = .main) -> EmojiSearch? {
        guard let url = bundle.url(forResource: "emoji-search", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return EmojiSearch(text: text)
    }

    /// The emoji that have a word starting with each word of the query. First come those that
    /// hold each query word whole, and among them the one that the query names. Then the order
    /// is: the frequently used emoji in their order, names that hold the query words, older
    /// emoji, and the panel's order.
    /// - Parameter frequent: the emoji of the panel's frequently used section, in its order.
    func results(for query: String, frequent: [String]) -> [String] {
        let words = Self.words(query)
        guard !words.isEmpty else { return [] }
        let frequentRank = Dictionary(frequent.enumerated().map { ($1, $0) }) { first, _ in first }
        var ranked: [(key: (Int, Int, Int, Int, Double, Int), emoji: String)] = []
        for (index, entry) in entries.enumerated() {
            guard let match = entry.match(words) else { continue }
            let nameTier = match.inName ? 0 : match.startsName ? 1 : 2
            let key = (match.whole ? 0 : 1, match.named ? 0 : 1, frequentRank[entry.emoji] ?? frequent.count, nameTier, entry.version, index)
            ranked.append((key, entry.emoji))
        }
        return ranked.sorted { $0.key < $1.key }.map(\.emoji)
    }

    /// The query's words as the data writes them: lowercase, without accents or apostrophes,
    /// split at spaces and at punctuation other than the "+" and "-" of "+1" and "check-in".
    static func words(_ query: String) -> [String] {
        query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .filter { $0 != "'" && $0 != "\u{2019}" }
            .split { !($0.isLetter || $0.isNumber || $0 == "+" || $0 == "-") }
            .map(String.init)
            .filter { $0.contains { $0.isLetter || $0.isNumber } }
    }
}

/// The emoji search field's text, which the search keys type into. The cursor stays at the end.
final class EmojiQuery: TextTarget {
    private(set) var text = ""
    var onChange: (() -> Void)?

    var textBeforeCursor: String { text }
    var textAfterCursor: String { "" }
    var hasSelection: Bool { false }

    func insert(_ text: String) {
        guard !text.isEmpty else { return }
        self.text += text
        onChange?()
    }

    func deleteBackward() {
        guard !text.isEmpty else { return }
        text.removeLast()
        onChange?()
    }

    func moveCursor(by characters: Int) {}

    func clear() {
        guard !text.isEmpty else { return }
        text = ""
        onChange?()
    }
}

/// The emoji search's words: it suggests and corrects none.
final class NoWords: Lexicon {
    var personalizes = false
    func autocorrection(for word: String) -> String? { nil }
    func completions(for prefix: String, after previous: String?, limit: Int) -> [String] { [] }
    func nextWords(after previous: String, limit: Int) -> [String] { [] }
    func hasLearned(_ word: String) -> Bool { false }
    func keep(_ word: String, after previous: String?, caseKnown: Bool) {}
    func use(_ word: String, after previous: String?, caseKnown: Bool) {}
    func remove(_ word: String) {}
    func removeNextWord(_ word: String, after previous: String) {}
}
