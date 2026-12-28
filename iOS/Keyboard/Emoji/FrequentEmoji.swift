import Foundation

/// The emoji panel's frequently used section: the emoji the user picks most, then Apple's default
/// list. Each pick weighs the earlier picks down, so that recent use counts more than old use.
struct FrequentEmoji {
    static let count = 30
    private static let scoresKey = "emoji.frequent"
    private static let decay = 0.9
    /// An emoji drops out when its score falls below this: about 60 picks of other emoji.
    private static let forgotten = 0.002
    /// Apple's frequently used emoji before the user picks any, in its order.
    private static let defaults = [
        "😂", "❤️", "😍", "😒", "👌", "☺️", "😊", "😘", "😭", "😩", "💕", "😔", "😏", "😁", "😳",
        "👍", "✌️", "😉", "😌", "💁", "🙈", "😎", "🎶", "👀", "😑", "😴", "😄", "😜", "😋", "👏",
    ]

    let store: UserDefaults

    var list: [String] {
        let scores = self.scores
        let picked = scores.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
        return Array((picked + Self.defaults.filter { scores[$0] == nil }).prefix(Self.count))
    }

    func remember(_ emoji: String) {
        var scores = self.scores.mapValues { $0 * Self.decay }.filter { $0.value >= Self.forgotten }
        scores[emoji, default: 0] += 1
        store.set(scores, forKey: Self.scoresKey)
    }

    private var scores: [String: Double] {
        store.dictionary(forKey: Self.scoresKey) as? [String: Double] ?? [:]
    }
}
