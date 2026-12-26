import Foundation
import NaturalLanguage

/// "You" and "they" in a model's text in place of the names and labels of
/// the prompt.
enum MeetingPronouns {
    /// `reply` with each word of `user` as "you" and each word of `others` as
    /// "they" or "them", and the verbs after them in the form of "you" and
    /// "they".
    static func replacing(_ reply: String, user: Set<String>, others: Set<String>) -> String {
        let tagger = NLTagger(tagSchemes: [.lexicalClass, .lemma])
        tagger.string = reply
        tagger.setLanguage(.english, range: reply.startIndex ..< reply.endIndex)
        var words: [String] = []
        /// Nil at the start of a sentence.
        var last: (word: String, tag: NLTag)?
        /// The classes that a verb has here, after the name or "Others" and
        /// adverbs; none after another word. The tagger takes some verbs, such
        /// as "submits", for nouns. In "Send Alex notes", "notes" is a noun.
        var verbs: Set<NLTag> = []
        tagger.enumerateTags(in: reply.startIndex ..< reply.endIndex, unit: .word, scheme: .lexicalClass) { tag, range in
            let word = String(reply[range])
            guard var tag, word.contains(where: \.isLetter) else {
                words.append(word)
                if tag == .sentenceTerminator || word.contains(where: \.isNewline) {
                    last = nil
                    verbs = []
                } else if word.contains(where: { !" *_".contains($0) }) {
                    // "Alex: Sales deck" has no verb, "Alex [00:15] needs" has.
                    verbs.remove(.noun)
                }
                return true
            }
            let afterUser = last.map { user.contains($0.word) } ?? false
            let afterOthers = last.map { others.contains($0.word) } ?? false
            switch word {
            case _ where user.contains(word):
                words.append(last == nil ? "You" : "you")
            case _ where others.contains(word):
                let isObject = last.map { [.verb, .preposition, .particle].contains($0.tag) && !Self.conjunctions.contains($0.word.lowercased()) }
                words.append(isObject.map { $0 ? "them" : "they" } ?? "They")
            case "'s" where afterUser, "’s" where afterUser:
                words[words.count - 1] += "r"
            case "'s" where afterOthers, "’s" where afterOthers:
                words[words.count - 1] = words[words.count - 1] == "They" ? "Their" : "their"
            case _ where verbs.contains(tag):
                tag = .verb
                words.append(Self.plural(word, base: tagger.tag(at: range.lowerBound, unit: .word, scheme: .lemma).0?.rawValue ?? word))
            default:
                words.append(word)
            }
            if user.contains(word) || others.contains(word) {
                let isObject = words.last == "them" || Self.beforeObject.contains(last?.word.lowercased() ?? "")
                verbs = isObject ? [] : last?.tag == .verb ? [.verb] : [.verb, .noun]
            } else if tag != .adverb {
                verbs = []
            }
            last = (word, tag)
            return true
        }
        return words.joined()
    }

    /// The verb after the name does not belong to it: "The next step for Alex is".
    private static let beforeObject: Set<String> = ["for", "to", "of", "from", "with", "by", "about"]
    /// The tagger takes them for prepositions: "They call if Others agree."
    private static let conjunctions: Set<String> = ["that", "if", "so", "until", "once", "because", "whether", "unless", "while", "since", "although", "though"]

    /// The verb after "you" and "they". Only the forms of "he" and "she"
    /// change: "needs" is "need", and "sent" stays. A capital letter starts a
    /// quote: "Alex: Is the plan ready?"
    private static func plural(_ verb: String, base: String) -> String {
        switch verb {
        case "is": "are"
        case "was": "were"
        default: verb.hasSuffix("s") && verb.first?.isLowercase == true ? base : verb
        }
    }
}
