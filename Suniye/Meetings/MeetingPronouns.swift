import Foundation
import NaturalLanguage

/// "You" and "they" in a model's text in place of the names and labels of
/// the prompt.
enum MeetingPronouns {
    /// The summary with the labels of a call's transcript as the words that
    /// the user reads: "Them will send" is "They will send", and "email it
    /// to You" is "email it to you". A model copies the labels into its
    /// answer. The lines of the user's notes, lines in another language and
    /// the name of the other person of a 1:1 stay. An item that is the same
    /// as an earlier item of its section after the change goes.
    static func summary(_ summary: MeetingSummary, of input: MeetingSummaryInput) -> MeetingSummary {
        guard case let .call(them) = input.speakerLabels else { return summary }
        let you = MeetingTrack.you.speakerLabel
        let others: Set<String> = them == MeetingTrack.them.speakerLabel ? [them, "Others"] : []
        let notes = Set(input.noteLines)
        let labels = [you, "User"] + others
        func rewrite(_ line: String) -> String {
            guard isEnglish(line, labels: labels) else { return line }
            var text = line
            // "Email Them the deck": the tagger takes a verb at the start of a line for a noun.
            if let match = text.firstMatch(of: /^(\p{L}+) (\p{L}+)\b/), others.contains(String(match.output.2)),
               !others.contains(String(match.output.1)), String(match.output.1) != you,
               firstVerb(of: text.prefix(1).lowercased() + text.dropFirst(), afterTo: true) != nil {
                text = match.output.1 + " them" + text[match.range.upperBound...]
            }
            guard !hasLabelBetweenVerbs(text, labels: Set([you] + others)) else { return line }
            if !others.isEmpty {
                // "send them to Them" is not "send them to them".
                text = text.replacingOccurrences(
                    of: #"(\bthem\b[^.;!?]*?\b(?:to|for|with|from|of|about|by)) \#(them)\b(?!['’]s)"#,
                    with: "$1 the others",
                    options: .regularExpression
                )
            }
            text = labelForms(pairs(text, you: you, others: others), you: you, others: others)
            // "Pricing agreed, Them to send the contract": no subject can go before "to". "ask Them to send" has an object.
            let owners = labels.joined(separator: "|")
            let subjectBeforeTo = #"(?<!\b(?i:\#(askers)) )\b(?:\#(owners))(?: and (?:\#(owners)))?(?: \([^)]*\))? to \p{Ll}"#
            guard text.range(of: subjectBeforeTo, options: .regularExpression) == nil else { return line }
            return replacing(text, user: [you], others: others)
        }
        func pronouns(_ line: String) -> String {
            let text = rewrite(line)
            return caseFaults(in: text) > caseFaults(in: line) ? line : text
        }
        var body: [String] = []
        var seen: Set<[String]> = []
        for line in summary.body.components(separatedBy: "\n") {
            guard let text = MeetingSummarySource.line(line), line.hasSuffix(text) else {
                if line.hasPrefix("#") {
                    seen = []
                }
                body.append(line)
                continue
            }
            let isNote = notes.contains(text)
            let changed = isNote ? text : pronouns(text)
            let isRepeat = MeetingActionItems.itemText(line) != nil && !seen.insert(MeetingTranscript.words(in: changed)).inserted
            if isRepeat, !isNote {
                continue
            }
            body.append(line.dropLast(text.count) + changed)
        }
        return MeetingSummary(title: summary.title.map(pronouns), body: body.joined(separator: "\n"), parts: summary.parts)
    }

    /// `text` of a summary of an older version as a list or an answer shows
    /// it, with pronouns in place of the labels: "Them to call" is "They will
    /// call", "let Them know" is "let them know" and "email it to You" is
    /// "email it to you". A "You" after a colon stays: "Standup: You will call".
    static func withoutLabels(_ text: String) -> String {
        guard text.contains("Them") || text.dropFirst().contains("You") else { return text }
        var shown = withoutLiterals(text)
        // "Them: send the deck"
        if shown.hasPrefix("Them:") {
            shown = labelForms(shown, you: MeetingTrack.you.speakerLabel, others: [MeetingTrack.them.speakerLabel])
        }
        let start = #"(?<=^|[.!?:] )"#, inside = #"(?<=\(|[\p{L}\p{N},;)”\#(placeholder)] )"#
        let changes = [
            (start + #"Them to(?= \p{Ll})"#, "They will"),
            (start + #"Them(?= \p{Ll})"#, "They"),
            (inside + #"Them(?= (?:\#(modals.joined(separator: "|")))\b)"#, "they"),
            (inside + #"Them\b(?!['’])"#, "them"),
            (inside + #"You\b"#, "you"),
        ]
        shown = changes.reduce(shown) { $0.replacingOccurrences(of: $1.0, with: $1.1, options: .regularExpression) }
        for match in text.matches(of: literal) {
            shown.replace(placeholder, with: text[match.range], maxReplacements: 1)
        }
        return shown
    }

    /// The forms of a label that `replacing` does not read as a person: an
    /// owner in front of a task, "Them: send the deck" or "Them to send the
    /// deck", an owner after it, "(Them)" or "for You and Them", and "User
    /// will". "User" is a label only in these places and in "(User)": "User
    /// research" and "Admin and User" stay.
    private static func labelForms(_ text: String, you: String, others: Set<String>) -> String {
        var text = text.replacingOccurrences(of: "(User)", with: "(you)")
        for (labels, pronoun) in [([you], "you"), (Array(others), "them")] {
            for label in labels {
                text = text.replacingOccurrences(of: #"\(\#(label)(?=\)|,| and | or )"#, with: "(\(pronoun)", options: .regularExpression)
                text = text.replacingOccurrences(of: #"\b(and|or) \#(label)(?=\s*(?:[.;,)]|$))"#, with: "$1 \(pronoun)", options: .regularExpression)
                // "Owner: Them" and "Send the deck - Them by Friday": an owner with no verb after it.
                text = text.replacingOccurrences(of: #"(?<=: |, | - | — | – )\#(label)(?=\s*(?:[;.)]|$| by | due | before |, (?:due|by|before) ))"#, with: pronoun, options: .regularExpression)
            }
        }
        // "Send the deck to You and Them by Friday": both are objects.
        let objects = ([you] + others).map { (label: $0, pronoun: $0 == you ? "you" : "them") }
        for first in objects {
            for second in objects where second.label != first.label {
                text = text.replacingOccurrences(
                    of: #"\b(to|with|for|from|by|of|about|between|among) \#(first.label) (and|or) \#(second.label)\b(?!['’]s)"#,
                    with: "$1 \(first.pronoun) $2 \(second.pronoun)",
                    options: .regularExpression
                )
            }
        }
        for label in others {
            text = text.replacingOccurrences(
                of: #"\b(to|with|for|from|by|of|about|between|among) (\p{Lu}\p{Ll}+) (and|or) \#(label)\b(?!['’]s)"#,
                with: "$1 $2 $3 them",
                options: .regularExpression
            )
        }
        if text.hasPrefix("User will ") {
            text = you + text.dropFirst("User".count)
        }
        guard let match = text.firstMatch(of: /^(?<label>\p{L}+)(?<mark>:| to) (?<rest>.+)/) else { return text }
        let label = String(match.output.label)
        let rest = String(match.output.rest)
        guard label == you || label == "User" || others.contains(label) else { return text }
        let owner = label == "User" ? you : label
        // A label form that stays gets its pronoun here: `replacing` would read the word after the colon as a verb of it.
        let subject = owner == you ? "You" : "They"
        guard let verb = firstVerb(of: rest, afterTo: match.output.mark == " to") else {
            return match.output.mark == ":" ? "\(subject): \(rest)" : text
        }
        let task = rest.prefix(1).lowercased() + rest.dropFirst()
        if verb.isBase {
            return modals.contains(verb.word) ? "\(owner) \(task)" : "\(owner) will \(task)"
        }
        // "Them: needs the numbers" is "Them needs the numbers", and `replacing` makes it "They need".
        // "Them: asked to send" and "Them: sending the deck" have no form with a subject.
        return verb.word.hasSuffix("s") ? "\(owner) \(task)" : "\(subject): \(rest)"
    }

    /// "send You details" and "confirmed Them will": the tagger cannot tell
    /// an object before a noun from a subject before a verb.
    private static func hasLabelBetweenVerbs(_ text: String, labels: Set<String>) -> Bool {
        let tokens = tokens(of: text)
        guard tokens.count >= 3 else { return false }
        return (1 ..< tokens.count - 1).contains { i in
            guard labels.contains(tokens[i].word), tokens[i - 1].tag == .verb, tokens[i + 1].tag == .verb else { return false }
            let next = tokens[i + 1]
            return tokens[i].word == "You" ? next.isFinite && next.word.hasSuffix("s") : next.isFinite || modals.contains(next.word.lowercased())
        }
    }

    /// A pair of one label of the user and one of the others as "you and
    /// them" where it is an object: "Email you and them the notes", "Owner:
    /// you and them by Friday". A subject pair keeps its labels, with "User"
    /// as "You", and `replacing` writes "they": "You and they will".
    private static func pairs(_ text: String, you: String, others: Set<String>) -> String {
        let users = [you, "User"]
        let names = (users + others).joined(separator: "|")
        let matches = text.matches(of: try! Regex(#"\b(\#(names)) (and|or) (\#(names))(?![\p{L}'’])"#))
        guard !matches.isEmpty else { return text }
        let tokens = tokens(of: text).filter { !["both", "either", "each", "all"].contains($0.word.lowercased()) }
        var output = "", cursor = text.startIndex
        for match in matches {
            let words = text[match.range].split(separator: " ").map(String.init)
            let before = tokens.last { $0.range.upperBound <= match.range.lowerBound }
            let clause = tokens.drop { $0.range.lowerBound < match.range.upperBound }.prefix { ![",", ";", ".", "?", "!", ")"].contains($0.word) }
            guard users.contains(words[0]) != users.contains(words[2]), clause.first?.word != "to" else { continue }
            let pair = isObject(after: before, clause: clause, in: text)
                ? words.map { users.contains($0) ? "you" : others.contains($0) ? "them" : $0 }
                : words.map { $0 == "User" ? you : $0 }
            let start = before == nil || before?.tag == .sentenceTerminator
            output += text[cursor ..< match.range.lowerBound] + (start ? pair[0].prefix(1).uppercased() + pair[0].dropFirst() : pair[0]) + " " + pair[1...].joined(separator: " ")
            cursor = match.range.upperBound
        }
        return output + text[cursor...]
    }

    /// A pair is an object before a determiner, a pronoun or a number, and
    /// at the end of its clause. With a verb in the clause, it is a subject,
    /// except before a base verb after a verb of `causatives`, such as "let".
    /// With no verb, it is an object after a word or before "by" or
    /// "before"; else a subject, because the tagger misses verbs such as
    /// "sign" and "review".
    private static func isObject(after before: Token?, clause: ArraySlice<Token>, in text: String) -> Bool {
        guard let next = clause.first, ![.determiner, .pronoun, .number].contains(next.tag) else { return true }
        if let verb = clause.first(where: { $0.tag == .verb || modals.contains($0.word.lowercased()) }) {
            // "let you and them make a call"
            return !verb.isFinite && before.map { isCausative($0, in: text) } ?? false
        }
        return before?.word.first?.isLetter == true || ["by", "before"].contains(next.word.lowercased())
    }

    /// The words of `text` with their class and lemma. The tagger gives no
    /// lemma for a word that it does not know.
    private static func tokens(of text: String) -> [Token] {
        let tagger = NLTagger(tagSchemes: [.lexicalClass, .lemma])
        tagger.string = text
        tagger.setLanguage(.english, range: text.startIndex ..< text.endIndex)
        var tokens: [Token] = []
        tagger.enumerateTags(in: text.startIndex ..< text.endIndex, unit: .word, scheme: .lexicalClass, options: [.omitWhitespace]) { tag, range in
            let lemma = tagger.tag(at: range.lowerBound, unit: .word, scheme: .lemma).0?.rawValue.lowercased()
            tokens.append(Token(word: String(text[range]), range: range, tag: tag, lemma: lemma))
            return true
        }
        return tokens
    }

    private struct Token {
        let word: String
        let range: Range<String.Index>
        let tag: NLTag?
        let lemma: String?

        var isFinite: Bool { lemma != word.lowercased() }
    }

    private static let askers = "ask|asks|asked|tell|tells|told|remind|reminds|reminded|want|wants|wanted|need|needs|needed|get|gets|got|allow|allows|allowed|expect|expects|expected"

    private static let modals: Set<String> = ["will", "would", "can", "could", "should", "must", "may", "might", "shall"]

    /// The first word of `text` when it is a verb: "send the deck" and
    /// "agreed to ship". The tagger takes "test" in "test two systems" for a
    /// noun, so a word that is a verb after "to" counts when a determiner, a
    /// number or a pronoun follows it, or when `afterTo`: the text of "Them
    /// to conduct market research". "deck review on Friday" and "deadline
    /// this Friday" have no verb.
    private static func firstVerb(of text: String, afterTo: Bool) -> (word: String, isBase: Bool)? {
        let word = text.prefix { $0.isLetter }.lowercased()
        let time = #"^\p{L}+ (?:this|next|last|every|each) (?:monday|tuesday|wednesday|thursday|friday|saturday|sunday|week|weekend|month|quarter|year|morning|afternoon|evening|sprint)\b"#
        guard text.range(of: time, options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        let infinitive = "to " + text
        let tagger = NLTagger(tagSchemes: [.lexicalClass, .lemma])
        tagger.string = infinitive
        tagger.setLanguage(.english, range: infinitive.startIndex ..< infinitive.endIndex)
        let start = infinitive.index(infinitive.startIndex, offsetBy: 3)
        guard tagger.tag(at: start, unit: .word, scheme: .lexicalClass).0 == .verb else { return nil }
        let alone = NLTagger(tagSchemes: [.lexicalClass])
        alone.string = text
        alone.setLanguage(.english, range: text.startIndex ..< text.endIndex)
        if !afterTo, alone.tag(at: text.startIndex, unit: .word, scheme: .lexicalClass).0 != .verb {
            let next = text.dropFirst(word.count).drop { !$0.isLetter && !$0.isNumber }
            guard !next.isEmpty,
                  let tag = alone.tag(at: next.startIndex, unit: .word, scheme: .lexicalClass).0,
                  [.determiner, .number, .pronoun].contains(tag) else { return nil }
        }
        // The tagger gives no lemma for a word that it does not know, such as "prioritises".
        guard let lemma = tagger.tag(at: start, unit: .word, scheme: .lemma).0?.rawValue.lowercased() else { return nil }
        return (word, lemma == word)
    }

    /// English pronouns do not go into a line in another language. A
    /// Hinglish line can score highest for English, at about 0.3 to 0.8, with
    /// or without its labels. An English line scores 0.9 or more with them or
    /// without them: the labels lower the score of "Them's draft is the
    /// base", and the empty "()" lowers the score of "Update the page ()".
    /// A Hinglish line with English words can also score 0.9, so a line with
    /// two lowercase words that the English tagger does not know, such as
    /// "tak" and "karenge", is not English.
    private static func isEnglish(_ line: String, labels: [String]) -> Bool {
        let withoutLabels = line.replacingOccurrences(of: #"\b(?:\#(labels.joined(separator: "|")))\b"#, with: "", options: .regularExpression)
        let scores = [line, withoutLabels].contains { text in
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(text)
            return recognizer.languageHypotheses(withMaximum: 1)[.english] ?? 0 >= 0.9
        }
        guard scores else { return false }
        let tagger = NLTagger(tagSchemes: [.lemma])
        tagger.string = line
        tagger.setLanguage(.english, range: line.startIndex ..< line.endIndex)
        var unknown = 0
        tagger.enumerateTags(in: line.startIndex ..< line.endIndex, unit: .word, scheme: .lemma, options: [.omitPunctuation, .omitWhitespace]) { tag, range in
            let word = line[range]
            if tag == nil, word.first?.isLowercase == true, word.allSatisfy(\.isLetter) {
                unknown += 1
            }
            return unknown < 2
        }
        return unknown < 2
    }

    /// The count of "them" before a verb and of "they" after a preposition:
    /// "Agreed them will own the rollout" and "Send it to they". A rewrite
    /// that adds one read a label in the wrong case. "let them know" and
    /// "help you and them finish" are right.
    private static func caseFaults(in text: String) -> Int {
        let words = tokens(of: text)
        return words.indices.dropLast().count { i in
            let (word, next) = (words[i], words[i + 1])
            if word.word == "them", next.tag == .verb || modals.contains(next.word.lowercased()) {
                guard !next.isFinite, !modals.contains(next.word.lowercased()) else { return true }
                let verb = words[..<i].last { !["and", "or", "you", "them"].contains($0.word.lowercased()) }
                return verb.map { !isCausative($0, in: text) } ?? true
            }
            return word.tag == .preposition && next.word == "they"
        }
    }

    private static let causatives: Set<String> = ["let", "help", "make", "have", "see", "watch", "hear"]

    /// "Have Them review the deck", but not "have" in a question, where it
    /// is a helping verb: "Has Them set up the account?"
    private static func isCausative(_ verb: Token, in text: String) -> Bool {
        guard causatives.contains(verb.lemma ?? "") else { return false }
        return verb.lemma != "have" || !text.trimmingCharacters(in: .whitespaces).hasSuffix("?")
    }

    /// `reply` with each word of `user` as "you" and each word of `others` as
    /// "they" or "them", and the verbs after them in the form of "you" and
    /// "they".
    static func replacing(_ reply: String, user: Set<String>, others: Set<String>) -> String {
        let tagger = NLTagger(tagSchemes: [.lexicalClass, .lemma])
        tagger.string = reply
        tagger.setLanguage(.english, range: reply.startIndex ..< reply.endIndex)
        var words: [String] = []
        var isAfterColon = false
        /// Nil at the start of a sentence.
        var last: (word: String, tag: NLTag)?
        /// The classes that a verb has here, after a word of `user` or
        /// `others` that is not an object and after adverbs that follow it;
        /// none after another word. The tagger takes some verbs, such as
        /// "submits", for nouns. In "Send Alex notes", "notes" is a noun.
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
                    isAfterColon = word == ":"
                }
                return true
            }
            defer { isAfterColon = false }
            if isAfterColon, user.contains(word) || others.contains(word),
               let next = reply[range.upperBound...].prefixMatch(of: /\ (\w+)/)?.1.lowercased(),
               Self.modals.contains(next) || ["was", "were", "is", "are", "has", "have"].contains(next) {
                // A subject: `last` skips the colon, and in "The task was
                // assigned to: Them has to send it.", it is "to".
                last = (":", .otherPunctuation)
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

    /// `item` in the words of the user, who sends it: "You will send the
    /// deck" is "I will send the deck", "Lena will call you" is "Lena will
    /// call me", "You and Tom will meet" is "Tom and I will meet", and "You
    /// to send the deck" is "Me to send the deck". "You" is "I" at the start
    /// of a sentence and where it is a subject, else "me". Quotes, code,
    /// links and email addresses stay. An item that speaks to others stays
    /// whole: "all of you", "you three", "See you at the next meeting" and
    /// "can you send your slides?", but not "send you all the notes".
    static func firstPerson(_ item: String) -> String {
        guard !withoutLiterals(item).contains(toOthers) else { return item }
        let text = item.replacing(pairAtStart) { match in
            let other = match.1 == "them" ? "they" : match.1
            return "\(other.prefix(1).uppercased())\(other.dropFirst()) and I "
        }
        guard text.contains(youWord) else { return text }
        let literals = text.ranges(of: literal)
        let tokens = tokens(of: text)
        return text.replacing(youWord) { match in
            let (whole, _, own, mark, form, be, not) = match.output
            guard !literals.contains(where: { $0.overlaps(match.range) }) else { return String(whole) }
            let index = tokens.firstIndex { $0.range.lowerBound == match.range.lowerBound }
            let before = index.flatMap { $0 > 0 ? tokens[$0 - 1] : nil }
            let isStart = match.range.lowerBound == text.startIndex || before?.tag == .sentenceTerminator
            switch own?.lowercased() {
            case "r": return isStart ? "My" : "my"
            case "rs": return "mine"
            case "rself": return "myself"
            default: break
            }
            if let mark, let form {
                return "I\(mark)\(form == "re" ? "m" : form)"
            }
            let after = index.flatMap { tokens[($0 + 1)...].first { $0.tag != .adverb } }
            if isStart, be == nil, ["to", ":"].contains(after?.word.lowercased()) {
                return "Me"
            }
            guard isStart || isSubject(after: before, next: after, hasBe: be != nil, in: text) else {
                return "me" + (be.map { " \($0)\(not ?? "")" } ?? "")
            }
            guard let be else { return "I" }
            if let index, isPairedSubject(beforeYou: index, in: tokens) {
                return "I \(be)\(not ?? "")"
            }
            return be == "are" ? "I am" + (not == nil ? "" : " not") : "I was\(not ?? "")"
        }
    }

    /// "you" after `before` and before `next` is a subject. After a
    /// preposition or a verb of `causatives` it is an object: "send it to
    /// you", "help you do it". After another verb it is a subject only before
    /// "are", a modal, "have" or "do": "confirmed you will lead", but "keep
    /// you posted". After a conjunction or a verb of `clauseVerbs`, it is
    /// also a subject before a verb in the form of "you": "before you leave",
    /// "Tom and you own" and "said you need the login", but "mentioned you
    /// leading the pilot".
    private static func isSubject(after before: Token?, next: Token?, hasBe: Bool, in text: String) -> Bool {
        let isClauseStart = before.map { clauseStarts.contains($0.word.lowercased()) } ?? true
        if !isClauseStart, [.preposition, .particle].contains(before?.tag) || before.map({ isCausative($0, in: text) }) == true {
            return false
        }
        if hasBe {
            return true
        }
        guard let next else { return false }
        let word = next.word.lowercased()
        if modals.contains(word) || ["have", "had", "do", "did"].contains(word) {
            return true
        }
        let isSaid = before.map { clauseVerbs.contains($0.lemma ?? $0.word.lowercased()) } ?? false
        guard isClauseStart || isSaid || before?.tag != .verb, next.tag == .verb else { return false }
        return next.lemma.map { word == $0 || !["s", "ing"].contains(where: word.hasSuffix) } ?? true
    }

    /// "you" at `index` is the second of two subjects, so "are" stays: "Tom
    /// and you are", "The team and you are" and "confirmed Tom and you are".
    /// After an object or a verb, "and" joins two clauses: "Priya owns
    /// design and you are", "presents it to Priya Shah and you are", "will
    /// onboard Sam and you are", "Tom leads and you are" and "send it, and
    /// you are".
    private static func isPairedSubject(beforeYou index: Int, in tokens: [Token]) -> Bool {
        guard index >= 2, ["and", "or"].contains(tokens[index - 1].word.lowercased()),
              tokens[index - 2].word.contains(where: \.isLetter) else { return false }
        func isName(_ token: Token) -> Bool {
            token.word.first?.isUppercase == true && token.word.contains(where: \.isLowercase)
        }
        var first = index - 2
        while first > 0, isName(tokens[first]), isName(tokens[first - 1]) {
            first -= 1
        }
        let head = first > 0 ? tokens[first - 1] : nil
        if let head, [.preposition, .particle].contains(head.tag), !clauseStarts.contains(head.word.lowercased()) {
            return false
        }
        if isName(tokens[index - 2]) {
            guard let head, head.tag == .verb else { return true }
            return reportingVerbs.contains(head.lemma ?? head.word.lowercased())
        }
        let clause = tokens[..<(index - 1)].reversed().prefix { token in
            !",;:".contains(token.word) && token.tag != .sentenceTerminator && !clauseStarts.contains(token.word.lowercased())
        }
        return !clause.contains { $0.tag == .verb || modals.contains($0.word.lowercased()) }
    }

    /// The verbs after which a name and "you" are the subjects of what was
    /// said: "confirmed Tom and you are".
    private static let reportingVerbs: Set<String> = ["confirm", "agree", "say", "decide", "note", "think", "expect", "mention", "announce", "report", "believe", "hope", "assume"]
    /// The verbs after which "you" alone is such a subject. A name after one
    /// of the added verbs is an object: "recommends Tom and you are".
    private static let clauseVerbs = reportingVerbs.union(["suggest", "recommend", "propose", "know"])
    /// "You and Tom", "You and they", "You and the sales team" and "You and
    /// your team" before a verb as the words in the order of the user: "Tom
    /// and I".
    private static let pairAtStart = #/^[Yy]ou and (they|them(?= to\b)|(?:the|your)(?: \p{Ll}[\w-]*){1,3}(?= (?:will|would|can|could|should|must|may|might|shall|to|are|were|have|had)\b)|\p{Lu}[\w-]*(?:['’]\p{Lu}[\w-]*)?(?: \p{Lu}[\w-]*(?:['’]\p{Lu}[\w-]*)?)?) /#
    /// "you" of other people: of more than one, in a goodbye, or in a
    /// question: "Femi, can you send your slides?"
    private static let toOthers = try! Regex(#"(?i:\b(?:all|both|each) of you\b|\b(?:\#(modals.joined(separator: "|"))|do|does|did) you\b|\byou (?:all|both|two|three|four|five)\b(?! (?:the|these|those|my|our|his|her|their|its|a|an|\p{L}+s)\b))|(?:^|[.!?:] )See you\b"#)
    private static let youWord = /\b([Yy]ou)(?:(r|rs|rself)\b|(['’])(re|ll|ve|d)\b|\b)(?: (are|were)(n['’]t)?\b)?/
    /// `text` with `placeholder` for each `literal`.
    private static func withoutLiterals(_ text: String) -> String {
        text.replacing(literal, with: placeholder)
    }

    private static let placeholder = "\u{E000}"
    /// Quotes, code spans, links and email addresses, which a rewrite must
    /// not change.
    private static let literal = /"[^"\n]*"|“[^”\n]*”|‘(?:[^’\n]|’(?=\w))*’|(?:^|[\s(])'(?:[^'\n]|'(?=\w))*'(?!\w)|`[^`\n]*`|(?:\S+:\/\/|\bwww\.)\S*[^\s.,;:!?)]|[\w.+-]+@[\w-]+(?:\.[\w-]+)+/
    /// `conjunctions` and the other words that the tagger takes for
    /// prepositions before a subject: "before you leave", "as soon as you
    /// approve" and "better than you thought".
    private static let clauseStarts = conjunctions.union(["before", "after", "as", "than"])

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
