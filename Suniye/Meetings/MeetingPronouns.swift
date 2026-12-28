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
        func pronouns(_ line: String) -> String {
            isEnglish(line, labels: [you, "User"] + others) ? Self.pronouns(line, you: you, others: others) ?? line : line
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

    /// `line` with "you" and "they" for the labels; nil when a label has a
    /// place where the pronoun can be wrong.
    private static func pronouns(_ line: String, you: String, others: Set<String>) -> String? {
        var text = line
        // "Email Them the deck": the tagger takes a verb at the start of a line for a noun.
        if let match = text.firstMatch(of: /^(\p{L}+) (\p{L}+)\b/), others.contains(String(match.output.2)),
           !others.contains(String(match.output.1)), String(match.output.1) != you,
           firstVerb(of: text.prefix(1).lowercased() + text.dropFirst(), afterTo: true) != nil {
            text = match.output.1 + " them" + text[match.range.upperBound...]
        }
        guard !hasLabelBetweenVerbs(text, you: you, others: others) else { return nil }
        for label in others {
            // "send them to Them" is not "send them to them".
            text = text.replacingOccurrences(
                of: #"(\bthem\b[^.;!?]*?\b(?:to|for|with|from|of|about|by)) \#(label)\b(?!['’]s)"#,
                with: "$1 the others",
                options: .regularExpression
            )
        }
        text = labelForms(pairs(text, you: you, others: others), you: you, others: others)
        // "Pricing agreed, Them to send the contract": no subject can go before "to". "ask Them to send" has an object.
        let owners = ([you, "User"] + others).joined(separator: "|")
        let subjectBeforeTo = #"(?<!\b(?i:\#(askers)) )\b(?:\#(owners))(?: and (?:\#(owners)))?(?: \([^)]*\))? to \p{Ll}"#
        guard text.range(of: subjectBeforeTo, options: .regularExpression) == nil else { return nil }
        text = replacing(text, user: [you], others: others)
        return caseFaults(in: text) > caseFaults(in: line) ? nil : text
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
    private static func hasLabelBetweenVerbs(_ text: String, you: String, others: Set<String>) -> Bool {
        let tokens = tokens(of: text)
        guard tokens.count >= 3 else { return false }
        return (1 ..< tokens.count - 1).contains { i in
            guard tokens[i].word == you || others.contains(tokens[i].word), tokens[i - 1].tag == .verb, tokens[i + 1].tag == .verb else { return false }
            let next = tokens[i + 1]
            return tokens[i].word == you ? next.isFinite && next.word.hasSuffix("s") : next.isFinite || modals.contains(next.word.lowercased())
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
    /// "tak" and "karenge", is not English. A short sentence can score less
    /// than the `text` that holds it.
    private static func isEnglish(_ line: String, labels: [String], in text: String? = nil) -> Bool {
        let withoutLabels = line.replacingOccurrences(of: #"\b(?:\#(labels.joined(separator: "|")))\b"#, with: "", options: .regularExpression)
        let scores = [line, withoutLabels, text].compactMap(\.self).contains { text in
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

    /// An answer with "you" and "they" for the labels of its prompt: "You
    /// asked them to send it" for "User asked Others to send it".
    static func answer(_ reply: String, labels: Set<String>, said: String) -> String {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = reply
        let ranges = tokenizer.tokens(for: reply.startIndex ..< reply.endIndex)
        let shown = answer(ranges.map { String(reply[$0]) }, labels: ranges.map { _ in labels }, said: said)
        var text = reply
        for (range, sentence) in zip(ranges, shown).reversed() {
            text.replaceSubrange(range, with: sentence)
        }
        return text
    }

    /// The sentences of an answer, each with the labels of its meeting. A
    /// quoted line gets the label of the Transcript tab: "Them: Okay". A
    /// sentence stays when one of its labels can be something else, or when a
    /// pronoun can be the user. `said` has the words of the question and the
    /// meeting, without the labels of its lines.
    static func answer(_ sentences: [String], labels: [Set<String>], said: String) -> [String] {
        let user = MeetingAnswerPrompt.userLabel
        let answer = sentences.joined(separator: "\n")
        guard Set(labels.joined()).contains(where: answer.contains), let name = MeetingAskUser.names.first(where: { !answer.contains($0) }) else { return sentences }
        // The words after "user", "users'" and "user's" in the meeting, as "report" for "reports"; "" when no word follows.
        let afterUser = Set(said.lowercased().matches(of: /\busers?\b(?:['’]s?)? *(\w*)/).map { stem($0.output.1) })
        return sentences.indices.map { i in
            var sentence = sentences[i]
            // "User: read only" can name a role, when the meeting is about users.
            for label in labels[i] where label != user || afterUser.isEmpty {
                sentence = speakers(in: sentence, label: label, as: label == user ? .you : .them)
            }
            // The mark of a list item, or a time before the first word
            let start = sentence.prefix { !$0.isLetter }
            let line = String(sentence.dropFirst(start.count))
            let others = labels[i].subtracting([user])
            // "Some agreed. Others wanted a refund."
            if i > 0, others.contains(where: line.hasPrefix), sentences[i - 1].contains(/^\P{L}*(?:a )?(?:some|most|many|few|several|half)\b/.ignoresCase()) { return sentence }
            let next = i + 1 < sentences.count ? sentences[i + 1] : ""
            guard let named = named(line, before: next, user: labels[i].contains(user) ? user : nil, name: name, others: others, afterUser: afterUser),
                  isEnglish(named, labels: [name] + others, in: answer),
                  let shown = pronouns(named, you: name, others: others) else { return sentence }
            return start + shown
        }
    }

    /// "Them: Okay" for "Others: Okay", and "(Them)" for the owner of a task.
    /// "ask User: is it ready" has no speaker, and "the role (User) can read"
    /// no owner.
    private static func speakers(in text: String, label: String, as track: MeetingTrack) -> String {
        var output = text
        for match in text.matches(of: try! Regex(#"\b\#(label)\b(?=\**:|\)\s*(?:$|[\[.,;]|(?:by|before|due|on)\b))"#)).reversed() {
            let isOwner = text[match.range.upperBound] == ")"
            guard text[..<match.range.lowerBound].range(of: isOwner ? #"\($"# : #"(?:^|[^\p{L}\p{N},;"“” ]) ?$"#, options: .regularExpression) != nil else { continue }
            output.replaceSubrange(match.range, with: track.speakerLabel)
        }
        return output
    }

    /// `sentence` with `name` for the label of the user; nil when it has no
    /// label, and when one of its labels can be something else than a speaker.
    /// In "User said they do not know" and "User asked for it. He needs it",
    /// the pronoun can be the user, so "You said they do not know" would name
    /// the others.
    private static func named(_ sentence: String, before next: String, user: String?, name: String, others: Set<String>, afterUser: Set<String>) -> String? {
        let tokens = tokens(of: sentence)
        var text = sentence
        var hasLabel = false, namesUser = false
        for i in tokens.indices.reversed() {
            let word = tokens[i].word
            guard word == user || others.contains(word) else { continue }
            let start = i > 0 && tokens[i - 1].word.lowercased() == "the" ? i - 1 : i
            let before = start > 0 ? tokens[start - 1] : nil
            let quotes = sentence[..<tokens[i].range.lowerBound].count { "\"“”".contains($0) }
            guard quotes.isMultiple(of: 2), sentence[tokens[i].range.upperBound...].firstMatch(of: /^(?:-|\**:|['’](?!s)|\))/) == nil,
                  word == user ? isPerson(before: before, after: tokens[(i + 1)...], afterUser: afterUser, in: sentence) : isOthers(before: before, after: tokens[(i + 1)...]) else { return nil }
            hasLabel = true
            namesUser = namesUser || word == user
            text.replaceSubrange(tokens[start].range.lowerBound ..< tokens[i].range.upperBound, with: word == user ? name : word)
        }
        let pronoun = /\b(?:they|them|their|theirs|themselves|themself|he|him|his|himself|she|her|hers|herself)\b/.ignoresCase()
        let nextSubject = /^\W*(?:They|Their|He|His|She|Her)\b/
        guard hasLabel, !namesUser || !sentence.contains(pronoun) && !next.contains(nextSubject) else { return nil }
        return text
    }

    /// "User asked" and "to User." name the user. "User research", "the role is
    /// User", "Admin and User" and words that somebody said, such as "user
    /// reports", do not. In a meeting about users, only the forms of a person
    /// count: "User agreed", "User will send it" and "asked User to send it",
    /// but not "User can read it" and "the access of User".
    private static func isPerson(before: Token?, after: ArraySlice<Token>, afterUser: Set<String>, in sentence: String) -> Bool {
        let isObject = before.map { [.verb, .preposition, .particle].contains($0.tag) } ?? false
        guard let next = after.first, next.word.contains(where: \.isLetter) else {
            return afterUser.isEmpty && (before == nil || isObject && before?.lemma != "be")
        }
        let word = next.word.lowercased()
        guard afterUser.isEmpty || before?.tag != .preposition && word != "can" && (next.tag == .verb || modals.contains(word) || word == "to") else { return false }
        // "Lena sends it to User today."
        guard !["today", "tonight", "tomorrow", "yesterday"].contains(word) else { return true }
        guard ![.noun, .adjective].contains(next.tag), !word.hasSuffix("ing"), !afterUser.contains(stem(word)),
              // "Is User ready?"
              !["is", "was", "has", "does"].contains(before?.word.lowercased()) else { return false }
        guard next.tag == .verb, !modals.contains(word), !["is", "was", "has", "does", "'s", "’s"].contains(word) else { return true }
        // The tagger takes nouns for verbs: "User accounts from Berlin".
        guard next.isFinite else { return before.map { isCausative($0, in: sentence) } ?? false }
        guard word.hasSuffix("s") else { return true }
        // "User needs the deck", "User plans to call", "User wants Arjun to call"
        return after.dropFirst().first.map { [.determiner, .pronoun, .number].contains($0.tag) || ["to", "that"].contains($0.word) || $0.word.first?.isUppercase == true } ?? false
    }

    /// "Notify Marta and Others when ready" is no "and they", "Is Others
    /// ready?" no "Is them", and "the last category is Others" names no
    /// person.
    private static func isOthers(before: Token?, after: ArraySlice<Token>) -> Bool {
        guard !["and", "or", "is", "are", "was", "were", "has", "does", "do", "did"].contains(before?.word.lowercased()) else { return false }
        guard !after.contains(where: { $0.word.contains(where: \.isLetter) }) else { return true }
        return before.map { [.verb, .preposition, .particle].contains($0.tag) && $0.lemma != "be" } ?? false
    }

    private static func stem(_ word: some StringProtocol) -> String {
        String(word.hasSuffix("s") ? word.dropLast() : word[...])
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
            let afterUser = last.map { user.contains($0.word) } ?? false
            let afterOthers = last.map { others.contains($0.word) } ?? false
            switch word {
            case _ where user.contains(word):
                words.append(last == nil ? "You" : "you")
            case _ where others.contains(word):
                // "The next steps are: Others will send it."
                let isSubject = isAfterColon && reply[range.upperBound...].prefixMatch(of: /\ (?:will|would|can|could|should|must|was|were|is|are|has|have|\w+ed)\b/) != nil
                let isObject = last.map { !isSubject && [.verb, .preposition, .particle].contains($0.tag) && !Self.conjunctions.contains($0.word.lowercased()) }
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
