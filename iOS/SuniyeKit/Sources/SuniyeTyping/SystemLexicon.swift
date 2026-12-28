import UIKit

/// The iOS spell checker, the user's text replacements and the words the user kept.
@MainActor
public final class SystemLexicon: Lexicon {
    private static let learnedKey = "typing.learnedWords"
    private static let learnedLimit = 2_000

    private let checker = UITextChecker()
    private let language: String
    private let store: UserDefaults
    private var learned: [String]
    private var learnedSet: Set<String>
    /// The user's own names and words from the system lexicon, lowercased to their spelling.
    private var userWords: [String: String] = [:]
    /// Text replacement shortcuts, lowercased, to the phrase they stand for.
    private var replacements: [String: String] = [:]

    public init(language: String = "en_US", store: UserDefaults = .standard) {
        self.language = language
        self.store = store
        learned = store.stringArray(forKey: Self.learnedKey) ?? []
        learnedSet = Set(learned.map { $0.lowercased() })
    }

    /// Text replacements and contact names, from `requestSupplementaryLexicon`.
    public func load(_ lexicon: UILexicon) {
        for entry in lexicon.entries {
            let key = entry.userInput.lowercased()
            if entry.userInput == entry.documentText {
                userWords[key] = entry.documentText
            } else {
                replacements[key] = entry.documentText
            }
        }
    }

    public func autocorrection(for word: String) -> String? {
        let lower = word.lowercased()
        guard !learnedSet.contains(lower) else { return nil }
        if let phrase = replacements[lower] { return phrase }
        if lower == "i" { return "I" }
        if lower.count <= 4, lower.hasPrefix("i'") || lower.hasPrefix("i\u{2019}") {
            return "I\u{2019}" + lower.dropFirst(2)
        }
        if let contraction = Contractions.expansions[lower] {
            return contraction.hasPrefix("I\u{2019}") ? contraction : TypingEngine.matchCase(contraction, to: word)
        }
        guard word.count >= 2, word.allSatisfy(\.isLetter), userWords[lower] == nil else {
            return nil
        }
        // Mixed capitals ("iPhone", "McKay") and capitals ("NASA") are names: keep them.
        let tail = word.dropFirst()
        guard tail.allSatisfy(\.isLowercase) else { return nil }
        guard isMisspelled(word), let guess = guesses(for: word).first(where: { Self.isClose($0, to: word) }) else {
            return nil
        }
        return TypingEngine.matchCase(guess, to: word)
    }

    public func completions(for prefix: String, limit: Int) -> [String] {
        let lower = prefix.lowercased()
        var result: [String] = []
        var seen: Set<String> = [lower]
        func add(_ word: String) {
            let key = word.lowercased()
            guard result.count < limit, !seen.contains(key) else { return }
            seen.insert(key)
            result.append(word)
        }
        let range = NSRange(location: 0, length: (prefix as NSString).length)
        for word in checker.completions(forPartialWordRange: range, in: prefix, language: language) ?? [] {
            add(word)
        }
        for word in learned where word.lowercased().hasPrefix(lower) {
            add(word)
        }
        for (_, spelling) in userWords.filter({ $0.key.hasPrefix(lower) }).sorted(by: { $0.key < $1.key }) {
            add(spelling)
        }
        return result
    }

    public func learn(_ word: String) {
        let lower = word.lowercased()
        guard !lower.isEmpty, !learnedSet.contains(lower) else { return }
        learned.append(word)
        learnedSet.insert(lower)
        if learned.count > Self.learnedLimit {
            let dropped = learned.removeFirst()
            learnedSet.remove(dropped.lowercased())
        }
        store.set(learned, forKey: Self.learnedKey)
    }

    private func isMisspelled(_ word: String) -> Bool {
        let range = NSRange(location: 0, length: (word as NSString).length)
        let found = checker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0, wrap: false, language: language)
        return found.location != NSNotFound
    }

    private func guesses(for word: String) -> [String] {
        let range = NSRange(location: 0, length: (word as NSString).length)
        return checker.guesses(forWordRange: range, in: word, language: language) ?? []
    }

    /// One edit for short words, two for longer ones. A swap of two
    /// neighboring letters counts as one edit.
    static func isClose(_ guess: String, to word: String) -> Bool {
        let limit = word.count <= 4 ? 1 : 2
        return EditDistance.between(guess.lowercased(), word.lowercased(), limit: limit) <= limit
    }
}
