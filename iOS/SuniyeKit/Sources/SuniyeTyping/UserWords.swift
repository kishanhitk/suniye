import Foundation

/// The words that the keyboard learns from the user, and the suggestions that the user removed.
/// A word is learned when the user keeps it, or after `usesToLearn` uses. A word that the user
/// does not use for `forgetAfter` is forgotten. Words match without regard to case or to the style
/// of the apostrophe.
struct UserWords: Codable, Sendable {
    struct Entry: Codable, Sendable {
        /// The spelling that the user chose, or nil while no typed case showed it.
        var spelling: String?
        var uses: Int
        var lastUse: Date
        /// The user kept the word, so it is learned before it has enough uses.
        var kept: Bool

        var isLearned: Bool { kept || uses >= UserWords.usesToLearn }
    }

    struct Removal: Codable, Sendable {
        var spelling: String
        var date: Date
    }

    static let usesToLearn = 4
    static let forgetAfter: TimeInterval = 63 * 24 * 60 * 60
    static let entryLimit = 2_000
    static let removedLimit = 1_000

    /// The app's count of resets that these words follow.
    private(set) var resets: Int
    private var entries: [String: Entry] = [:]
    private var removed: [String: Removal] = [:]

    init(resets: Int = 0) {
        self.resets = resets
    }

    func hasLearned(_ word: String) -> Bool {
        entries[Self.key(word)]?.isLearned ?? false
    }

    /// The word has an entry, learned or not.
    func tracks(_ word: String) -> Bool {
        entries[Self.key(word)] != nil
    }

    func isRemoved(_ word: String) -> Bool {
        removed[Self.key(word)] != nil
    }

    /// The user's words stop the correction of `word` to `fix`: the user learned `word`, or removed
    /// `fix`. When `fix` changes only the case, the two are one word here, so only the exact
    /// spellings count: a kept "i" stops "i" to "I", and a kept "I" does not.
    func blocks(_ fix: String, of word: String) -> Bool {
        let key = Self.key(word)
        guard Self.key(fix) == key else { return hasLearned(word) || isRemoved(fix) }
        if let entry = entries[key], entry.isLearned, entry.spelling.map(Self.form) == Self.form(word) {
            return true
        }
        return removed[key].map { Self.form($0.spelling) == Self.form(fix) } ?? false
    }

    /// Learned words that start with `prefix` and are longer, the most used first.
    func completions(for prefix: String) -> [String] {
        let start = Self.key(prefix)
        return entries
            .filter { $0.key.count > start.count && $0.key.hasPrefix(start) && $0.value.isLearned }
            .sorted { ($0.value.uses, $0.value.lastUse) > ($1.value.uses, $1.value.lastUse) }
            .map { $0.value.spelling ?? $0.key }
    }

    /// The user chose this spelling: learn the word now. `caseKnown` is false when automatic
    /// capitals or capitals for emphasis can have set the case.
    mutating func keep(_ word: String, caseKnown: Bool, at date: Date) {
        removed[Self.key(word)] = nil
        record(word, caseKnown: caseKnown, kept: true, at: date)
    }

    /// Counts a use of the word, and starts an entry for a word that has none. A removed word does
    /// not count. True when this use made the word learned.
    mutating func use(_ word: String, caseKnown: Bool, at date: Date) -> Bool {
        guard !isRemoved(word) else { return false }
        let wasLearned = hasLearned(word)
        record(word, caseKnown: caseKnown, kept: false, at: date)
        return !wasLearned && hasLearned(word)
    }

    /// The user removed the word from the suggestions: forget it, and do not suggest it again.
    mutating func remove(_ word: String, at date: Date) {
        let key = Self.key(word)
        entries[key] = nil
        removed[key] = Removal(spelling: word, date: date)
        if removed.count > Self.removedLimit, let oldest = removed.min(by: { $0.value.date < $1.value.date })?.key {
            removed[oldest] = nil
        }
    }

    /// Forgets the words that the user did not use for `forgetAfter`. True when it forgot a word.
    mutating func forgetUnused(at date: Date) -> Bool {
        let count = entries.count
        entries = entries.filter { date.timeIntervalSince($0.value.lastUse) < Self.forgetAfter }
        return entries.count != count
    }

    /// Over the limit, a word that is not learned goes first, then the word unused for the longest time.
    private mutating func record(_ word: String, caseKnown: Bool, kept: Bool, at date: Date) {
        let key = Self.key(word)
        var entry = entries[key] ?? Entry(spelling: nil, uses: 0, lastUse: date, kept: false)
        if caseKnown { entry.spelling = word }
        entry.uses += 1
        entry.lastUse = date
        entry.kept = entry.kept || kept
        entries[key] = entry
        guard entries.count > Self.entryLimit else { return }
        let dropped = entries.min { ($0.value.isLearned ? 1 : 0, $0.value.lastUse) < ($1.value.isLearned ? 1 : 0, $1.value.lastUse) }
        if let dropped { entries[dropped.key] = nil }
    }

    /// The form by which words match.
    static func key(_ word: String) -> String {
        form(word).lowercased()
    }

    private static func form(_ word: String) -> String {
        word.replacingOccurrences(of: "\u{2019}", with: "'")
    }
}
