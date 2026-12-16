import Foundation

/// The words and the word pairs that the keyboard learns from the user, and the suggestions that
/// the user removed. A word is learned when the user keeps it, or after `usesToLearn` uses. A word
/// or a pair that the user does not use for `forgetAfter` is forgotten. Words match without regard
/// to case or to the style of the apostrophe.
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

    /// A word that the user typed after another word.
    struct Follower: Codable, Sendable {
        var spelling: String
        var uses: Int
        var lastUse: Date
    }

    static let usesToLearn = 4
    static let usesToSuggestNext = 2
    static let forgetAfter: TimeInterval = 63 * 24 * 60 * 60
    static let entryLimit = 2_000
    static let removedLimit = 1_000
    static let followerLimit = 3_000

    /// The app's count of resets that these words follow.
    private(set) var resets: Int
    private var entries: [String: Entry] = [:]
    private var removed: [String: Removal] = [:]
    /// The followers of each word, by the keys of the two words.
    private var followers: [String: [String: Follower]] = [:]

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

    /// These words without what the keyboard learned: only the removed suggestions stay.
    var removalsOnly: UserWords {
        var words = UserWords(resets: resets)
        words.removed = removed
        return words
    }

    /// The words that the user typed after `previous` at least `usesToSuggestNext` times, that
    /// start with `prefix` and are longer, the most used first. A new word that is not learned
    /// yet does not show.
    func followers(of previous: String, startingWith prefix: String = "") -> [String] {
        let start = Self.key(prefix)
        return (followers[Self.key(previous)] ?? [:])
            .filter { $0.value.uses >= Self.usesToSuggestNext && $0.key.count > start.count && $0.key.hasPrefix(start) }
            .filter { removed[$0.key] == nil && entries[$0.key]?.isLearned != false }
            .sorted { ($0.value.uses, $0.value.lastUse) > ($1.value.uses, $1.value.lastUse) }
            .map(\.value.spelling)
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

    /// Counts that the user typed `word` after `previous`. Only words of letters count, so no
    /// number gets in. A removed word does not count. A word whose case is not known counts only
    /// for a pair that has a spelling.
    mutating func follow(_ word: String, after previous: String, caseKnown: Bool, at date: Date) {
        guard Self.isPlain(word), Self.isPlain(previous), !isRemoved(word) else { return }
        let first = Self.key(previous), key = Self.key(word)
        guard var follower = followers[first]?[key] ?? (caseKnown ? Follower(spelling: word, uses: 0, lastUse: date) : nil) else { return }
        if caseKnown { follower.spelling = word }
        follower.uses += 1
        follower.lastUse = date
        followers[first, default: [:]][key] = follower
        guard followerCount > Self.followerLimit else { return }
        var oldest: (first: String, key: String, lastUse: Date)?
        for (first, pairs) in followers {
            for (key, follower) in pairs where oldest.map({ follower.lastUse < $0.lastUse }) ?? true {
                oldest = (first, key, follower.lastUse)
            }
        }
        if let oldest { dropFollower(oldest.key, of: oldest.first) }
    }

    /// The user removed `word` from the suggestions after `previous`: forget the pair.
    mutating func removeFollower(_ word: String, of previous: String) {
        dropFollower(Self.key(word), of: Self.key(previous))
    }

    /// The user removed the word from the suggestions: forget it, and do not suggest it again.
    mutating func remove(_ word: String, at date: Date) {
        let key = Self.key(word)
        entries[key] = nil
        dropFollowers(key)
        removed[key] = Removal(spelling: word, date: date)
        if removed.count > Self.removedLimit, let oldest = removed.min(by: { $0.value.date < $1.value.date })?.key {
            removed[oldest] = nil
        }
    }

    /// Forgets the words and the pairs that the user did not use for `forgetAfter`. True when it
    /// forgot one.
    mutating func forgetUnused(at date: Date) -> Bool {
        func isRecent(_ lastUse: Date) -> Bool { date.timeIntervalSince(lastUse) < Self.forgetAfter }
        let count = entries.count + followerCount
        entries = entries.filter { isRecent($0.value.lastUse) }
        followers = followers.compactMapValues { pairs in
            let recent = pairs.filter { isRecent($0.value.lastUse) }
            return recent.isEmpty ? nil : recent
        }
        return entries.count + followerCount != count
    }

    private var followerCount: Int {
        followers.values.reduce(0) { $0 + $1.count }
    }

    /// Drops the pairs that end in the word.
    private mutating func dropFollowers(_ key: String) {
        for first in followers.keys where followers[first]?[key] != nil {
            dropFollower(key, of: first)
        }
    }

    private mutating func dropFollower(_ key: String, of first: String) {
        followers[first]?[key] = nil
        if followers[first]?.isEmpty == true { followers[first] = nil }
    }

    /// Over the limit, a word that is not learned goes first, then the word unused for the longest
    /// time. Its pairs go with it, so that a word with no entry is always a word that the spell
    /// checker knows.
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
        if let dropped {
            entries[dropped.key] = nil
            dropFollowers(dropped.key)
        }
    }

    /// The form by which words match.
    static func key(_ word: String) -> String {
        form(word).lowercased()
    }

    private static func form(_ word: String) -> String {
        word.replacingOccurrences(of: "\u{2019}", with: "'")
    }

    private static func isPlain(_ word: String) -> Bool {
        !word.isEmpty && form(word).allSatisfy { $0.isLetter || $0 == "'" }
    }
}
