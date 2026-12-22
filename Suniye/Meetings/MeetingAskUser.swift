import Foundation
import NaturalLanguage

/// The user as a named person in an Ask about a call whose other people
/// Suniye cannot name. The transcript holds the "I" and the "you" of several
/// people, and a small model mixes them up with the "you" of its answer. So
/// it reads and writes a name for the user, and the answer gets its "you"
/// back.
struct MeetingAskUser: Sendable {
    private static let names = ["Alex", "Robin", "Kim", "Chris"]

    let name: String
    /// The question with the names of the prompt: "What does Alex have to
    /// do?", or "What will Others do?" for "What will they do?".
    let question: String

    /// Nil when the user stays "User": the change to "you" is for English
    /// answers about the meeting. It would spoil a text that the user wants
    /// to send, and quoted words.
    init?(question: String, input: MeetingAskInput) {
        guard input.speakerLabels == .call(them: MeetingTrack.them.speakerLabel),
              Self.isEnglish(question),
              !question.contains(/["“”]|\b(?:phase|part|type|stage|level|class|tier|round) I\b/.ignoresCase()),
              !question.contains(Self.textToSend) else { return nil }
        let texts = [question, input.facts.title] + input.facts.invited + input.notes + input.lines.map(\.text)
        let words = Set(texts.joined(separator: "\n").lowercased().split { !$0.isLetter })
        guard let name = Self.names.first(where: { !words.contains(Substring($0.lowercased())) }) else { return nil }
        let named = Self.question(question, of: name)
        // Not half of a question: "Find My" and "myself" stay.
        guard !named.contains(/\bI['’]|\b(?:I|me|my|mine|myself|ill)\b/.ignoresCase()) else { return nil }
        self.name = name
        self.question = named
    }

    /// The recognizer takes some short questions, such as "tldr", for another
    /// language. It takes Hindi in Latin letters for English, and the "me" of
    /// Hindi is "in".
    private static func isEnglish(_ question: String) -> Bool {
        question.contains(short) || NLLanguageRecognizer.dominantLanguage(for: question) == .english && !question.contains(hindi)
    }

    private static let short = /^\W*(?:(?:my|any|quick|open|tl;?dr|recap|to-?dos?|list|questions|summarise|for me|pls|please)\b\W*)+$/.ignoresCase()
    private static let hindi = /\b(?:kya|kyun?|kab|kaun|kahan|kaise|kitn[aei]|kis(?:ne|k[aeio])?|ek|hai|hain|hua|hui|ka|ki|ke|ko|ne|mein|mujhe|batao)\b/.ignoresCase()

    private static let textToSend = /^\W*prepare\b|\b(?:write|draft|compose|e-?mail|message|reply|letter|post|slack|translate|a follow-?up|(?:summary|recap|update|note)s? (?:for|to)|I can (?:send|share|forward|paste|use))\b/.ignoresCase()

    private static func question(_ question: String, of name: String) -> String {
        let afterNoHelper = #"(?<!\b(?:did|do|can|could|should|will|would|must|may|might|let) )"#
        let changes = [
            (#"(?<=\b(?:do|does|did|will|would|can|could|should|must|has|have) )the other (?:person|people|party|side(?! of\b))\b(?!['’])"#, "Others"),
            // In a question with a noun, "they" can be something else.
            (#"^(\W*(?:what|when|how|why)? ?(?:will|did|do|should|must|have|would|can|are(?= they going)) )they((?: (?:do|say|want|need|promise|ask|think|agree|have|going|to|next|from|for|about|me))*\W*)$"#, "$1Others$2"),
            (#"\bI(?:['’]m| am)\b|(?-i:\bim\b)"#, "\(name) is"),
            (#"\bI['’]ve\b|(?-i:\bive\b)"#, "\(name) has"),
            (#"\bI['’]ll\b"#, "\(name) will"),
            (#"\bI don['’]?t\b"#, "\(name) doesn't"),
            (#"\bam I\b"#, "is \(name)"),
            (#"\bdo I\b"#, "does \(name)"),
            (#"\bhave I\b"#, "has \(name)"),
            (afterNoHelper + #"\bI (need|want)\b"#, "\(name) $1s"),
            (afterNoHelper + #"\bI have\b"#, "\(name) has"),
            (#"\bI\b(?= \w)"#, name),
            (#"(?-i:\bme\b)"#, name),
            (#"(?-i:^\W*My\b|\bmy\b)"#, "\(name)'s"),
        ]
        return changes.reduce(question) { text, change in
            text.replacingOccurrences(of: change.0, with: change.1, options: [.regularExpression, .caseInsensitive])
        }
    }

    /// The reply as the user reads it: "You need the number from them." for
    /// "Alex needs the number from Others."
    func answer(_ reply: String) -> String {
        let tagger = NLTagger(tagSchemes: [.lexicalClass, .lemma])
        tagger.string = reply
        tagger.setLanguage(.english, range: reply.startIndex ..< reply.endIndex)
        var words: [String] = []
        /// Nil at the start of a sentence.
        var last: (word: String, tag: NLTag)?
        /// The classes that the user's verb has here, after the name and
        /// adverbs; none after another word. The tagger takes some verbs, such
        /// as "submits", for nouns. In "Send Alex notes", "notes" is a noun.
        var verbs: Set<NLTag> = []
        tagger.enumerateTags(in: reply.startIndex ..< reply.endIndex, unit: .word, scheme: .lexicalClass) { tag, range in
            let word = String(reply[range])
            guard let tag, word.contains(where: \.isLetter) else {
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
            switch word {
            case name:
                words.append(last == nil ? "You" : "you")
            case "Others":
                let isObject = last.map { [.verb, .preposition, .particle].contains($0.tag) && !Self.conjunctions.contains($0.word.lowercased()) }
                words.append(isObject.map { $0 ? "them" : "they" } ?? "They")
            case "'s" where last?.word == name, "’s" where last?.word == name:
                words[words.count - 1] += "r"
            case _ where verbs.contains(tag):
                words.append(Self.afterYou(word, base: tagger.tag(at: range.lowerBound, unit: .word, scheme: .lemma).0?.rawValue ?? word))
            default:
                words.append(word)
            }
            if word == name {
                let isObject = Self.beforeObject.contains(last?.word.lowercased() ?? "")
                verbs = isObject ? [] : last?.tag == .verb ? [.verb] : [.verb, .noun]
            } else if tag != .adverb {
                verbs = []
            }
            last = (word, tag)
            return true
        }
        return words.joined()
    }

    /// The verb after the name is not the user's: "The next step for Alex is".
    private static let beforeObject: Set<String> = ["for", "to", "of", "from", "with", "by", "about"]
    /// The tagger takes them for prepositions: "They call if Others agree."
    private static let conjunctions: Set<String> = ["that", "if", "until", "once", "because", "whether", "unless", "while", "since", "although", "though"]

    /// Only the forms of "he" and "she" change: "needs" is "need", and "sent"
    /// stays.
    private static func afterYou(_ verb: String, base: String) -> String {
        switch verb {
        case "is": "are"
        case "was": "were"
        default: verb.hasSuffix("s") ? base : verb
        }
    }
}
