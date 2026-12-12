import Foundation

/// The emoji panel's frequently used section: the emoji the user picked, the last one first, then
/// Apple's default list.
struct FrequentEmoji {
    static let count = 30
    private static let recentsKey = "emoji.recents"
    /// Apple's frequently used emoji before the user picks any, in its order.
    private static let defaults = [
        "😂", "❤️", "😍", "😒", "👌", "☺️", "😊", "😘", "😭", "😩", "💕", "😔", "😏", "😁", "😳",
        "👍", "✌️", "😉", "😌", "💁", "🙈", "😎", "🎶", "👀", "😑", "😴", "😄", "😜", "😋", "👏",
    ]

    let store: UserDefaults

    var list: [String] {
        let recents = store.stringArray(forKey: Self.recentsKey) ?? []
        return Array((recents + Self.defaults.filter { !recents.contains($0) }).prefix(Self.count))
    }

    func remember(_ emoji: String) {
        var recents = store.stringArray(forKey: Self.recentsKey) ?? []
        recents.removeAll { $0 == emoji }
        recents.insert(emoji, at: 0)
        store.set(Array(recents.prefix(Self.count)), forKey: Self.recentsKey)
    }
}
