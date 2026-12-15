import UIKit

/// The iOS spell checker, the user's text replacements and contacts, and the words that the
/// keyboard learns from the user.
@MainActor
public final class SystemLexicon: Lexicon {
    private static let wordsKey = "typing.userWords"

    /// What the spell checker, the text replacements, the contacts and the user's words make of a
    /// word.
    private enum Spelling: Equatable {
        case correct
        /// Misspelled, with no correction that applies.
        case unknown
        case fix(String)
    }

    private let checker = UITextChecker()
    private let language: String
    private let store: UserDefaults
    private var words = UserWords()
    /// The stored data that `words` was read from or saved as.
    private var storedData: Data?
    private var hasUnsavedUses = false
    /// The user's own names and words from the system lexicon, lowercased to their spelling.
    private var userWords: [String: String] = [:]
    /// Text replacement shortcuts, lowercased, to the phrase they stand for.
    private var replacements: [String: String] = [:]

    public init(language: String = "en_US", store: UserDefaults = .standard) {
        self.language = language
        self.store = store
        readStore()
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

    /// Reads the stored words again, because another keyboard process can have saved them, and
    /// forgets the words that the user did not use for a long time. When the app counted a reset
    /// that these words do not follow yet, forgets all learned and removed words. Uses that
    /// `saveUses()` did not save can be lost.
    public func reload(resets: Int) {
        readStore()
        var changed = false
        if resets != words.resets {
            words = UserWords(resets: resets)
            changed = true
        }
        if words.forgetUnused(at: .now) { changed = true }
        if changed { save() }
    }

    public func saveUses() {
        guard hasUnsavedUses else { return }
        save()
    }

    public func autocorrection(for word: String) -> String? {
        guard case .fix(let fix) = spelling(of: word) else { return nil }
        return fix
    }

    public func completions(for prefix: String, limit: Int) -> [String] {
        let lower = prefix.lowercased()
        var result: [String] = []
        var seen: Set<String> = [UserWords.key(prefix)]
        func add(_ word: String) {
            let key = UserWords.key(word)
            guard result.count < limit, !seen.contains(key), !words.isRemoved(word) else { return }
            seen.insert(key)
            result.append(word)
        }
        for word in words.completions(for: prefix) {
            add(word)
        }
        let range = NSRange(location: 0, length: (prefix as NSString).length)
        for word in checker.completions(forPartialWordRange: range, in: prefix, language: language) ?? [] {
            add(word)
        }
        for (_, spelling) in userWords.filter({ $0.key.hasPrefix(lower) }).sorted(by: { $0.key < $1.key }) {
            add(spelling)
        }
        return result
    }

    public func hasLearned(_ word: String) -> Bool {
        words.hasLearned(word)
    }

    public func keep(_ word: String, caseKnown: Bool) {
        words.keep(word, caseKnown: caseKnown, at: .now)
        save()
    }

    /// Saves at once when the use made the word learned, because iOS can stop the keyboard
    /// process before it hides.
    public func use(_ word: String, caseKnown: Bool) {
        guard words.tracks(word) || isNew(word) else { return }
        if words.use(word, caseKnown: caseKnown, at: .now) {
            save()
        } else {
            hasUnsavedUses = true
        }
    }

    public func remove(_ word: String) {
        words.remove(word, at: .now)
        save()
    }

    /// Stored words that do not decode start over.
    private func readStore() {
        let data = store.data(forKey: Self.wordsKey)
        guard data != storedData else { return }
        storedData = data
        words = data.flatMap { try? JSONDecoder().decode(UserWords.self, from: $0) } ?? UserWords()
        hasUnsavedUses = false
    }

    private func save() {
        hasUnsavedUses = false
        guard let data = try? JSONEncoder().encode(words) else { return }
        store.set(data, forKey: Self.wordsKey)
        storedData = data
    }

    /// A word that the user did not remove, that the spell checker does not know, and that no
    /// correction applies to.
    private func isNew(_ word: String) -> Bool {
        !words.isRemoved(word) && spelling(of: word) == .unknown
    }

    private func spelling(of word: String) -> Spelling {
        func fix(_ text: String) -> Spelling { words.blocks(text, of: word) ? .unknown : .fix(text) }
        let lower = word.lowercased()
        if let phrase = replacements[lower] { return fix(phrase) }
        if lower == "i" { return fix("I") }
        if lower.count <= 4, lower.hasPrefix("i'") || lower.hasPrefix("i\u{2019}") {
            return fix("I\u{2019}" + lower.dropFirst(2))
        }
        if let contraction = Contractions.expansions[lower] {
            return fix(contraction.hasPrefix("I\u{2019}") ? contraction : TypingEngine.matchCase(contraction, to: word))
        }
        guard word.count >= 2, word.allSatisfy(\.isLetter), userWords[lower] == nil, isMisspelled(word) else {
            return .correct
        }
        // Mixed capitals ("iPhone", "McKay") and capitals ("NASA") are names: keep them.
        guard word.dropFirst().allSatisfy(\.isLowercase),
              let guess = guesses(for: word).first(where: { Self.isClose($0, to: word) })
        else { return .unknown }
        return fix(TypingEngine.matchCase(guess, to: word))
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
