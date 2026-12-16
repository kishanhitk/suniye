/// Rules that read the text before the cursor.
enum TextRules {
    private static let apostrophes: Set<Character> = ["'", "\u{2019}"]
    private static let closers: Set<Character> = [")", "]", "}", "\"", "'", "\u{201D}", "\u{2019}", "\u{00BB}"]
    private static let sentenceEnds: Set<Character> = [".", "!", "?", "\u{2026}"]
    private static let openers: Set<Character> = ["(", "[", "{", "\"", "'", "\u{201C}", "\u{2018}", "\u{00AB}", "\u{00BF}", "\u{00A1}"]

    static func isWordCharacter(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || apostrophes.contains(c)
    }

    /// The word being typed: the letters, digits and apostrophes right before the cursor.
    /// A leading apostrophe is an opening quote, so it is not part of the word.
    static func currentWord(in text: String) -> Substring {
        var start = text.endIndex
        while start > text.startIndex {
            let previous = text.index(before: start)
            guard isWordCharacter(text[previous]) else { break }
            start = previous
        }
        var word = text[start...]
        while let first = word.first, apostrophes.contains(first) {
            word = word.dropFirst()
        }
        return word
    }

    /// The word that the next word follows in its sentence: the word before the spaces that end
    /// `text`. Nil at the start of a sentence, a clause or a line.
    static func previousWord(in text: String) -> String? {
        var rest = text[...]
        while rest.last == " " {
            rest = rest.dropLast()
        }
        guard rest.endIndex < text.endIndex else { return nil }
        let word = currentWord(in: String(rest))
        // A handle, a hashtag, an address or a word after a bracket is not a plain word.
        let token = rest.reversed().prefix { !$0.isWhitespace }
        return word.isEmpty || word.count != token.count ? nil : String(word)
    }

    /// The next letter starts a sentence: start of the field, a new line, or
    /// whitespace after a sentence end, also with a closing quote or bracket between.
    /// Opening quotes and brackets right before the letter do not change this.
    static func startsSentence(_ text: String) -> Bool {
        var rest = text[...]
        while let c = rest.last, openers.contains(c) {
            rest = rest.dropLast()
        }
        guard let last = rest.last else { return true }
        if last.isNewline { return true }
        guard last == " " || last == "\t" else { return false }
        while let c = rest.last, c == " " || c == "\t" {
            rest = rest.dropLast()
        }
        guard let end = rest.last else { return true }
        if end.isNewline { return true }
        while let c = rest.last, closers.contains(c) {
            rest = rest.dropLast()
        }
        return rest.last.map(sentenceEnds.contains) ?? false
    }

    static func startsWord(_ text: String) -> Bool {
        guard let last = text.last else { return true }
        return last.isWhitespace || "([{\"\u{201C}".contains(last)
    }

    /// A second space turns "word " into "word. ".
    static func endsWithWordAndSpace(_ text: String) -> Bool {
        guard text.last == " " else { return false }
        let rest = text.dropLast()
        guard let previous = rest.last else { return false }
        return previous.isLetter || previous.isNumber || closers.contains(previous)
    }

    /// How many characters one word-sized delete removes: the spaces before the
    /// cursor and the word before them, or one other character.
    static func wordDeleteLength(_ text: String) -> Int {
        guard let last = text.last else { return 0 }
        if last.isNewline { return 1 }
        var count = 0
        var rest = text[...]
        while let c = rest.last, c == " " || c == "\t" {
            count += 1
            rest = rest.dropLast()
        }
        guard let end = rest.last, !end.isNewline else { return max(count, 1) }
        if isWordCharacter(end) {
            while let c = rest.last, isWordCharacter(c) {
                count += 1
                rest = rest.dropLast()
            }
        } else {
            count += 1
        }
        return count
    }

    /// Typographic quotes: an opening quote after whitespace or an opening bracket.
    static func smartQuote(_ quote: Character, after text: String) -> String {
        let opens = text.last.map { $0.isWhitespace || "([{\u{201C}\u{2018}".contains($0) } ?? true
        switch quote {
        case "\"": return opens ? "\u{201C}" : "\u{201D}"
        case "'": return opens ? "\u{2018}" : "\u{2019}"
        default: return String(quote)
        }
    }
}
