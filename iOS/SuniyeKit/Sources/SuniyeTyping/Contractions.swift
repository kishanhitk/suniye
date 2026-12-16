/// English contractions typed without the apostrophe. Forms that are also
/// words ("its", "well", "were", "ill", "id", "lets", "shell", "hell") are left out.
enum Contractions {
    static let expansions: [String: String] = [
        "aint": "ain\u{2019}t", "arent": "aren\u{2019}t", "cant": "can\u{2019}t", "couldnt": "couldn\u{2019}t",
        "couldve": "could\u{2019}ve", "didnt": "didn\u{2019}t", "doesnt": "doesn\u{2019}t", "dont": "don\u{2019}t",
        "hadnt": "hadn\u{2019}t", "hasnt": "hasn\u{2019}t", "havent": "haven\u{2019}t", "hes": "he\u{2019}s",
        "heres": "here\u{2019}s", "hows": "how\u{2019}s", "im": "I\u{2019}m", "isnt": "isn\u{2019}t",
        "itll": "it\u{2019}ll", "ive": "I\u{2019}ve", "mightve": "might\u{2019}ve", "mustnt": "mustn\u{2019}t",
        "neednt": "needn\u{2019}t", "shes": "she\u{2019}s", "shouldnt": "shouldn\u{2019}t", "shouldve": "should\u{2019}ve",
        "thatll": "that\u{2019}ll", "thats": "that\u{2019}s", "theres": "there\u{2019}s", "theyd": "they\u{2019}d",
        "theyll": "they\u{2019}ll", "theyre": "they\u{2019}re", "theyve": "they\u{2019}ve", "wasnt": "wasn\u{2019}t",
        "weve": "we\u{2019}ve", "werent": "weren\u{2019}t", "whats": "what\u{2019}s", "wheres": "where\u{2019}s",
        "whos": "who\u{2019}s", "wont": "won\u{2019}t", "wouldnt": "wouldn\u{2019}t", "wouldve": "would\u{2019}ve",
        "yall": "y\u{2019}all", "youd": "you\u{2019}d", "youll": "you\u{2019}ll", "youre": "you\u{2019}re",
        "youve": "you\u{2019}ve",
    ]

    /// The contractions, with a straight apostrophe and in lowercase: the ones above, and the
    /// ones whose form without the apostrophe is also a word.
    private static let words: Set<String> = Set(expansions.values.map(plain))
        .union([
            "it's", "we'll", "we're", "i'll", "i'd", "let's", "she'll", "he'll", "we'd", "he'd", "she'd", "it'd",
            "that'd", "who'd", "who'll", "what'll", "must've",
        ])

    static func contains(_ word: String) -> Bool {
        words.contains(plain(word))
    }

    private static func plain(_ word: String) -> String {
        word.replacingOccurrences(of: "\u{2019}", with: "'").lowercased()
    }
}
