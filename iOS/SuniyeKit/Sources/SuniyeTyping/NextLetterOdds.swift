import Foundation

/// How likely each letter is to come next in the word being typed. The keys use it to pick
/// between two letters when a touch lands near the border between them.
public struct NextLetterOdds: Sendable {
    /// The natural log of each letter's weight. A letter that is not listed weighs `rest`.
    private let logs: [Character: Double]
    private let rest: Double

    /// No knowledge: every letter weighs the same.
    public static let even = NextLetterOdds(logs: [:], rest: 0)

    /// The percentage of English words in running text that start with each letter.
    private static let firstLetterShares: [Character: Double] = [
        "a": 11.7, "b": 4.4, "c": 5.2, "d": 3.2, "e": 2.8, "f": 4, "g": 1.6, "h": 4.2, "i": 7.3,
        "j": 0.51, "k": 0.86, "l": 2.4, "m": 3.8, "n": 2.3, "o": 7.6, "p": 4.3, "q": 0.22, "r": 2.8,
        "s": 6.7, "t": 16, "u": 1.2, "v": 0.82, "w": 5.5, "x": 0.045, "y": 0.76, "z": 0.045,
    ]

    /// The first letter of a word.
    static let wordStart = NextLetterOdds(logs: firstLetterShares.mapValues { Foundation.log($0) }, rest: Foundation.log(0.045))

    private init(logs: [Character: Double], rest: Double) {
        self.logs = logs
        self.rest = rest
    }

    /// From the words that complete `prefix`, most likely first. The word at rank `r` (from 0)
    /// weighs 1 / (r + 1) and gives that weight to the letter that follows the prefix in it.
    /// A letter that follows in no word keeps a small weight, so it stays possible. When no word
    /// gives a letter, every letter weighs the same.
    init(prefix: String, completions: [String]) {
        let typed = prefix.lowercased()
        var weights: [Character: Double] = [:]
        for (rank, word) in completions.enumerated() {
            let lower = word.lowercased()
            guard lower.hasPrefix(typed), let next = lower.dropFirst(typed.count).first, next.isLetter else { continue }
            weights[next, default: 0] += 1 / Double(rank + 1)
        }
        let floor = 0.02
        logs = weights.mapValues { Foundation.log($0 + floor) }
        rest = weights.isEmpty ? 0 : Foundation.log(floor)
    }

    /// How many natural-log units more likely `letter` is to come next than `other`.
    public func logOdds(of letter: Character, over other: Character) -> Double {
        (logs[letter] ?? rest) - (logs[other] ?? rest)
    }
}
