import Foundation
import NaturalLanguage

/// The user as a named person in a question about who does what, in a call
/// whose other people Suniye cannot name. The transcript holds the "I" and the
/// "you" of several people, and a small model mixes them up with the "you" of
/// its answer. So it reads and writes a name for the user, and the answer gets
/// its "you" back.
struct MeetingAskUser: Sendable {
    private static let names = ["Alex", "Robin", "Kim", "Chris"]

    let name: String
    /// The question with the names of the prompt: "What does Alex have to
    /// do?", or "What will Others do?" for "What will they do?".
    let question: String

    /// Nil when the user stays "User". Only two kinds of questions get better
    /// answers with the name: "Who sends the deck?", and a general question
    /// about the tasks or the words of the user or the others. For "When will
    /// the design be ready?", the model would give the design to the person
    /// who speaks.
    init?(question: String, input: MeetingAskInput) {
        // The answer would show the name in place of an "I" that is not the
        // user: in quoted words, and in "Phase I".
        guard input.speakerLabels == .call(them: MeetingTrack.them.speakerLabel), !question.contains(/["“”]|\b(?:phase|part|type|stage|level|class|tier|round|section) I\b/.ignoresCase()) else { return nil }
        let texts = [question, input.facts.title] + input.facts.invited + input.notes + input.lines.map(\.text)
        let words = Set(texts.joined(separator: "\n").lowercased().split { !$0.isLetter })
        // Not "Alex" in a meeting with an Alexandra.
        guard let name = Self.names.first(where: { name in !words.contains { $0.hasPrefix(name.lowercased()) } }) else { return nil }
        let named = Self.question(question, of: name)
        guard question.contains(Self.whoDoesIt) || named != question && Self.isGeneral(question),
              // Not half of a question: "myself" stays.
              !named.contains(/\bI['’]|\b(?:I|id|ill|me|my|mine|myself)\b/.ignoresCase()) else { return nil }
        self.name = name
        self.question = named
    }

    /// Not "Who did I talk to?", and not "an email to the person who called".
    private static let whoDoesIt = /(?:^|\b(?:and|so|ok|okay|me) )\W*who(?:['’]?s)?\b(?! (?:do|did|does|am|are|is|was|were|have|has|had|will|would|can|could|shall|should|may|might|must) (?:I|we|you|they|he|she)\b)/.ignoresCase()

    /// The question names no subject: it has nouns, verbs or adjectives, and
    /// all of them are among `generalWords`.
    private static func isGeneral(_ question: String) -> Bool {
        let tagger = NLTagger(tagSchemes: [.lexicalClass, .lemma])
        tagger.string = question
        tagger.setLanguage(.english, range: question.startIndex ..< question.endIndex)
        var isGeneral = false
        tagger.enumerateTags(in: question.startIndex ..< question.endIndex, unit: .word, scheme: .lexicalClass, options: [.omitPunctuation, .omitWhitespace]) { tag, range in
            let word = String(question[range])
            // An emoji is no subject.
            guard let tag, [.noun, .verb, .adjective, .number, .otherWord].contains(tag), word.contains(where: { $0.isLetter || $0.isNumber }) else { return true }
            isGeneral = generalWords.contains((tagger.tag(at: range.lowerBound, unit: .word, scheme: .lemma).0?.rawValue ?? word).lowercased())
            return isGeneral
        }
        return isGeneral
    }

    private static let generalWords: Set<String> = [
        "be", "'s", "’s", "have", "do", "will", "would", "shall", "should", "can", "could", "may", "might", "must", "go", "get", "make", "give", "show", "tell", "list", "remind",
        "need", "want", "expect", "suppose", "promise", "commit", "commitment", "agree", "offer", "owe", "follow", "up", "wait", "handle", "take", "care", "leave", "ask", "say",
        "task", "todo", "action", "item", "step", "thing", "one", "mine", "anything", "something", "nothing", "everything", "part", "plate", "next", "first", "short", "quick",
        "other", "person", "people", "side", "party", "meeting", "call",
    ]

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
            (#"(?-i:^\W*My\b|\bmy\b)|(?<=\b(?:is|are|was|were|what['’]?s) )mine\b"#, "\(name)'s"),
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
            switch word {
            case name:
                words.append(last == nil ? "You" : "you")
            case "Others":
                let isObject = last.map { [.verb, .preposition, .particle].contains($0.tag) && !Self.conjunctions.contains($0.word.lowercased()) }
                words.append(isObject.map { $0 ? "them" : "they" } ?? "They")
            case "'s" where last?.word == name, "’s" where last?.word == name:
                words[words.count - 1] += "r"
            case _ where verbs.contains(tag):
                tag = .verb
                words.append(Self.plural(word, base: tagger.tag(at: range.lowerBound, unit: .word, scheme: .lemma).0?.rawValue ?? word))
            default:
                words.append(word)
            }
            if word == name || word == "Others" {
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
