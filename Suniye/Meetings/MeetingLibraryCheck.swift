import Foundation
import NaturalLanguage

/// Keeps the sentences of an Ask your meetings reply that the prompt supports.
/// A sentence links the first of its marks whose source shares a word with it
/// that the question does not hold: a line with the lines near it, or a line of
/// a summary, with its heading, that is about the question
/// (`MeetingAnswerRelevance`). For a sentence with no bracket, the number of a
/// meeting in it is such a mark, and so is one before it on its line, when the
/// summary line shares two words with it. A summary that only the bracket of
/// another sentence names also has to hold all its numbers. With no such mark,
/// it links the summary of the meeting whose number stands at one of its times,
/// when such a line of that summary shares more than half of those words and
/// has all its numbers. Any other sentence stays when it shares two such words
/// with one meeting of the prompt, and it, or a line of that meeting that
/// shares two of them, with the lines near it, or such a line of the meeting's
/// summary, is about the question; else it goes. For a meeting that it names by
/// its number, the words of the question count too. One that stays links the
/// summary that it names, or that its line names before it, when a line of that
/// summary shares two of those words, or when it copies the header of that
/// meeting; else it has no link. When only one of its times names the meeting,
/// the line also has to have all its numbers.
/// Each fact is about a question with no subject. A German sentence shares no
/// words with an English summary, so there the mark alone tells its source.
struct MeetingLibraryCheck {
    /// The lines on each side of a cited line that also support it.
    private static let nearLines = 3

    private struct Line {
        let ask: MeetingAskLine
        let position: Int
        /// As the prompt shows it, after its time, but with the words of the
        /// line and not its dates.
        let spoken: String
        /// Of the text as the prompt shows it, without the speaker.
        let terms: Set<String>
        /// The line's speaker shows as "Others".
        let isOthers: Bool
    }

    private struct Meeting {
        let id: UUID
        /// The terms of each line of the saved summary, with those of the
        /// heading above it.
        let summary: [Set<String>]?
        let lines: [Line]
        /// Of the header, the lines with their speakers, and the summary.
        let terms: Set<String>
        /// Of the title, the day and the attendees, as `copyTerms` gives them.
        let header: Set<String>
        /// The words of the header as they are and with its date written out.
        /// They give no term in a text that is compared with it: the tagger
        /// can give a word another base form in each text, "hire" for
        /// "Hiring" and "sit" for "Sat".
        let headerWords: Set<String>
        /// The question asks only about the meeting itself: "When did I last
        /// talk to Priya?", but not "When did Priya approve the discount?".
        let isAskedAbout: Bool
        /// Of the lines that the prompt shows.
        let language: NLLanguage?
        /// Of the saved summary with no headings: a Hindi summary has them in
        /// English.
        let summaryLanguages: [NLLanguage: Double]
    }

    private let meetings: [Meeting]
    /// Of the meetings in prompt order.
    private let titles: [String]
    private let question: String
    private let questionLanguages: [NLLanguage: Double]
    private let asked: Set<String>
    /// The first names of the attendees of the prompt's meetings, as
    /// `MeetingLibraryMeeting.nameWords` gives them.
    private let names: Set<String>
    private let relevance: MeetingAnswerRelevance
    private let listsMeetings: Bool
    private let tagger: NLTagger

    init(groups: [MeetingLibraryPrompt.Group], prompt: MeetingLibraryPrompt, relevance: MeetingAnswerRelevance, tagger: NLTagger) {
        self.tagger = tagger
        self.relevance = relevance
        listsMeetings = prompt.listsMeetings
        question = prompt.searchText
        questionLanguages = Self.languages(of: question)
        asked = Self.terms(in: question, tagger: tagger)
        names = Set(groups.flatMap(\.meeting.attendees).compactMap { MeetingLibraryMeeting.nameWords(in: $0).first })
        titles = groups.map(\.meeting.title)
        meetings = groups.map { group in
            let others: Bool = if case .call = group.meeting.speakerLabels {
                MeetingAnswerPrompt.otherPerson(group.meeting.speakerLabels) == nil
            } else {
                false
            }
            let lines = zip(group.lines, group.askLines).map { indexed, ask in
                Line(ask: ask, position: indexed.position, spoken: MeetingAnswerPrompt.spoken(ask, as: ask.text, speakerLabels: group.meeting.speakerLabels, user: nil), terms: Self.terms(in: prompt.dated(ask.text, of: group.meeting), tagger: tagger), isOthers: others && ask.track == .them)
            }
            // A speaker is no source of a line, but of the meeting, as an
            // attendee of the header is: "Priya owns the contract." with no
            // mark, of a transcript whose lines Priya speaks.
            let speakers = Set(group.askLines.compactMap { MeetingAnswerPrompt.speaker(of: $0, speakerLabels: group.meeting.speakerLabels, user: nil) })
                .reduce(into: Set<String>()) { $0.formUnion(Self.terms(in: $1, tagger: tagger)) }
            let shownSummary = group.summary.map { prompt.dated($0, of: group.meeting) }
            let summary = shownSummary.map { Self.lineTerms(of: $0, tagger: tagger) }
            // "The meeting was on Tue 16 Dec 2025." has its source in the
            // header of the meeting.
            let facts = prompt.facts(group)
            let header = Self.copyTerms(in: facts, tagger: tagger)
            let headerWords = Set(MeetingTerms.words(in: facts) + MeetingTerms.words(in: MeetingTime.writtenOut(facts)))
            return Meeting(
                id: group.meeting.id,
                summary: summary,
                lines: lines,
                terms: (lines.map(\.terms) + (summary ?? [])).reduce(header.subtracting(Self.plainWords).union(speakers)) { $0.union($1) },
                header: header,
                headerWords: headerWords,
                isAskedAbout: Self.terms(in: prompt.searchText, except: headerWords, tagger: tagger).subtracting(Self.meetingWords).isSubset(of: header),
                language: NLLanguageRecognizer.dominantLanguage(for: group.lines.map(\.text).joined(separator: "\n")),
                summaryLanguages: Self.languages(of: (shownSummary ?? "").replacing(/(?m)^\s*#.*/, with: ""))
            )
        }
    }

    func result(of reply: String) throws -> MeetingAnswerResult {
        let text = listsMeetings ? reply.replacing(Self.itemNumber) { "\($0.output.1)Meeting \($0.output.2):" } : reply
        let reply = try MeetingReply(text, to: question, numbered: true)
        let language = NLLanguageRecognizer.dominantLanguage(for: ([question] + reply.sentences.map(\.text)).joined(separator: "\n"))
        let labeled = Self.labeledMeetings(of: reply.sentences)
        let marks = Self.marks(of: reply.sentences, labeled: labeled)
        let outcomes = Self.headings(of: reply.sentences, outcomes: reply.sentences.indices.map { outcome(of: reply.sentences[$0], marks: marks[$0], labeled: labeled[$0], replyLanguage: language) })
        // A model writes the phrase before or after facts beside the
        // question. No fact is beside a question that asks for everything.
        if reply.sentences.contains(where: { Self.isNotSaid($0.text) }) {
            let answers = zip(reply.sentences, outcomes).contains { sentence, outcome in
                guard let outcome, outcome != .noLine else { return false }
                return listsMeetings || !Self.terms(in: sentence.text, tagger: tagger).isDisjoint(with: asked)
            }
            if !answers {
                return MeetingAnswerResult(sentences: [], unreadableTimes: reply.unreadableTimes)
            }
        }
        let result = MeetingAnswerResult(reply) { index, _ in outcomes[index] }
        return MeetingAnswerResult(
            sentences: result.sentences.map { MeetingAnswerResult.Sentence(text: MeetingPronouns.withoutLabels(titled($0.text)), outcome: $0.outcome, start: $0.start) },
            unreadableTimes: result.unreadableTimes
        )
    }

    /// The start of an item in a list of the meetings: "- 3: Corvel signs.",
    /// not "- 3:00 is the new time.".
    private static let itemNumber = /(?m)^(\s*[-*•]\s*)(\d+):(?!\d)/

    /// "Meeting 3" as the header of the prompt writes it, not "Meeting 3:00".
    private static let numberedMeeting = /\bMeeting (\d+)(?!\d|:\d)/

    /// "- Meeting 3: " before the text of an item.
    private static let itemLabel = /^\W*Meeting \d+\W*:\s+/

    /// "Meeting 3: Corvel and Ostra." and "Action items from Meeting 3 are:"
    /// with the title of meeting 3 of the prompt, whose numbers the user does
    /// not see: the model copies the header's capital M. "The meeting 2 days
    /// ago" and "Meeting 3:00" stay. A copied header shows its title once:
    /// "Meeting 3: Corvel, Tue 16 Dec 2025", "Meeting 3 (Corvel, Tue 16 Dec
    /// 2025)" and "Meeting 3 (Corvel)" as "Corvel, Tue 16 Dec 2025", "Corvel
    /// (Tue 16 Dec 2025)" and "Corvel".
    private func titled(_ text: String) -> String {
        var shown = ""
        var rest = text[...]
        for match in text.matches(of: Self.numberedMeeting) where match.range.lowerBound >= rest.startIndex {
            shown += text[rest.startIndex ..< match.range.lowerBound]
            rest = text[match.range.upperBound...]
            guard let number = Int(match.output.1), titles.indices.contains(number - 1) else {
                shown += match.output.0
                continue
            }
            let title = titles[number - 1]
            shown += title
            if rest.hasPrefix(": \(title)") {
                rest = rest.dropFirst(title.count + 2)
            } else if rest.hasPrefix(" (\(title))") {
                rest = rest.dropFirst(title.count + 3)
            } else if rest.hasPrefix(" (\(title), ") {
                shown += " ("
                rest = rest.dropFirst(title.count + 4)
            }
        }
        return shown + rest
    }

    /// The marks that check each sentence: with a `labeled` meeting, the summary
    /// of that meeting and the marks of its list for that meeting, else all
    /// marks of its list.
    private static func marks(of sentences: [MeetingReply.Sentence], labeled: [Int?]) -> [[MeetingReply.Mark]] {
        zip(listMarks(of: sentences), labeled).map { marks, meeting in
            guard let meeting else { return marks }
            return [.summary(meeting: meeting)] + marks.filter { $0.meeting == meeting }
        }
    }

    /// For each sentence with no bracket, the one meeting that it names by its
    /// number, or that its line names before it: "Meeting 8 [8]: You hire a
    /// tester. Priya writes the listing." A mark of another meeting ends it.
    private static func labeledMeetings(of sentences: [MeetingReply.Sentence]) -> [Int?] {
        var labeled: Int?
        return sentences.map { sentence in
            let labels = labels(in: sentence.text)
            if !labels.isEmpty || sentence.start != .sameLine {
                labeled = labels.count == 1 ? labels.first : nil
            }
            if sentence.marks.contains(where: { $0.meeting != nil && $0.meeting != labeled }) {
                labeled = nil
            }
            return sentence.isMarked || sentence.text.hasSuffix(":") ? nil : labeled
        }
    }

    /// Of the meetings that the text names: 3 of "Meeting 3: Corvel signs."
    private static func labels(in text: String) -> Set<Int> {
        Set(text.matches(of: numberedMeeting).compactMap { Int($0.output.1) })
    }

    /// The marks that check each sentence: its own, or for a list item with
    /// no bracket, those of the next item that has marks before the next
    /// heading of its list, else those of the line before the list. A model
    /// can mark only the last item: "* Corvel / * Ostra / * Pinewood [1
    /// 01:00]". An item with a bracket that holds no mark keeps none.
    private static func listMarks(of sentences: [MeetingReply.Sentence]) -> [[MeetingReply.Mark]] {
        var marks = sentences.map(\.marks)
        var inList = false
        var lead: [MeetingReply.Mark] = []
        for index in sentences.indices {
            let sentence = sentences[index]
            if sentence.start == .item {
                inList = true
            } else if sentence.start == .line {
                inList = false
            }
            guard inList else {
                lead = sentence.marks
                continue
            }
            guard !sentence.isMarked else { continue }
            let rest = sentences.indices.dropFirst(index + 1).prefix { sentences[$0].start != .line && !sentences[$0].text.hasSuffix(":") }
            marks[index] = rest.lazy.map { sentences[$0].marks }.first { !$0.isEmpty } ?? lead
        }
        return marks
    }

    /// A heading, such as "Action items included:", stays when a sentence
    /// after it stays, up to the next heading or plain line; else it goes.
    /// "Your meetings do not say who owns these:" with no link goes.
    private static func headings(of sentences: [MeetingReply.Sentence], outcomes: [MeetingAnswerResult.Outcome?]) -> [MeetingAnswerResult.Outcome?] {
        var outcomes = outcomes
        for (index, sentence) in sentences.enumerated() where sentence.text.hasSuffix(":") && !startsNotSaid(sentence.text) {
            let items = sentences.indices.dropFirst(index + 1).prefix { sentences[$0].start != .line && !sentences[$0].text.hasSuffix(":") }
            outcomes[index] = items.contains { outcomes[$0] != nil } ? outcomes[index] ?? .noLine : nil
        }
        return outcomes
    }

    /// Nil for a sentence that the answer leaves out.
    private func outcome(of sentence: MeetingReply.Sentence, marks: [MeetingReply.Mark], labeled: Int?, replyLanguage: NLLanguage?) -> MeetingAnswerResult.Outcome? {
        let text = sentence.text.trimmingCharacters(in: CharacterSet(charactersIn: " -*•."))
        // "Meeting 2: Your meetings do not say." holds no fact of meeting 2.
        guard !text.isEmpty, !Self.isNotSaid(sentence.text.replacing(Self.itemLabel, with: "")) else { return nil }
        // The number of "Meeting 2" is no word of the fact: "Hire 2 engineers."
        // is no source of "Meeting 2: Priya approved the lease."
        let labels = Self.labels(in: sentence.text)
        let terms = Self.terms(in: sentence.text.replacing(Self.numberedMeeting, with: ""), tagger: tagger)
        let added = terms.subtracting(asked)
        let numbers = terms.filter { $0.contains(where: \.isNumber) }
        // "You are not shipping dark mode this quarter." adds no word to "Do
        // we ship dark mode this quarter?", so only its mark can place it.
        let wanted = added.isEmpty ? terms : added
        guard !wanted.isEmpty else { return nil }
        let shown = titled(sentence.text)
        // No mark alone proves "Your meetings do not say who owns it [2]."
        let languages = Self.startsNotSaid(sentence.text) ? [:] : Self.languages(of: sentence.text)
        let named = sentence.text.firstMatch(of: Self.speaks) == nil ? [] : names.intersection(MeetingLibraryMeeting.nameWords(in: MeetingTime.withoutDates(sentence.text)))
        // Only the bracket of another sentence names the meeting.
        let isBorrowed = { (number: Int) in !sentence.isMarked && number != labeled && !labels.contains(number) }
        for mark in marks {
            switch mark {
            case let .summary(number):
                // One word can be there by chance when only the line names the
                // meeting.
                let least = number == labeled && !labels.contains(number) ? 2 : 1
                // A model names the day of the meeting, and writes "January 21"
                // for "January twenty-first", so its numbers are no test of a
                // meeting that it names.
                if let link = summaryLink(number, shown: shown, languages: languages, numbers: isBorrowed(number) ? numbers : [], where: { $0.intersection(wanted).count >= least }) {
                    return link
                }
            case let .time(time):
                let numbered = time.meeting.map { $0 - 1 }.flatMap { meetings.indices.contains($0) ? $0 : nil }
                var seconds = time.seconds
                // "[1 1:00:20]" for 00:20 of meeting 1: the model writes the
                // number twice.
                if let numbered, seconds / 3600 == numbered + 1, !meetings[numbered].lines.contains(where: { $0.ask.seconds == seconds }) {
                    seconds %= 3600
                }
                if let numbered, let source = source(at: seconds, in: numbered, wanted: wanted, named: named, replyLanguage: replyLanguage) {
                    return .cited(MeetingAnswer.Cite(meetings[numbered].lines[source.index].ask), moved: false)
                }
                // The line of the sentence names its meeting.
                guard labeled == nil else { continue }
                // A model can write the number of the rule's example. Then
                // the line at that time of another meeting is the source when
                // it shares two terms, and more than such a line of each other
                // meeting.
                let least = min(2, wanted.count)
                var best: [(meeting: Int, index: Int, shared: Int)] = []
                for meeting in meetings.indices where meeting != numbered {
                    guard let source = source(at: seconds, in: meeting, wanted: wanted, named: named, replyLanguage: replyLanguage), source.shared >= least else { continue }
                    if best.isEmpty || source.shared > best[0].shared {
                        best = [(meeting, source.index, source.shared)]
                    } else if source.shared == best[0].shared {
                        best.append((meeting, source.index, source.shared))
                    }
                }
                if best.count == 1 {
                    return .cited(MeetingAnswer.Cite(meetings[best[0].meeting].lines[best[0].index].ask), moved: false)
                }
            }
        }
        guard !added.isEmpty || !labels.isEmpty, !Self.startsNotSaid(sentence.text) else { return nil }
        // A model can write a time that the meeting does not have after a
        // fact of its summary: "The video budget is $400 [1 10:33]."
        for case let .time(time) in marks {
            if let number = time.meeting,
               let link = summaryLink(number, shown: shown, numbers: numbers, where: { $0.intersection(added).count * 2 > added.count }) {
                return link
            }
        }
        let isAbout = relevance.isShared(by: terms)
        let supported = meetings.enumerated().contains { index, meeting in
            // "The vendor demo was in Meeting 1." answers with the number.
            guard meeting.terms.intersection(labels.contains(index + 1) ? terms : wanted).count >= 2 else { return false }
            if isAbout { return true }
            if sources(in: meeting, shown: shown).contains(where: { $0.intersection(wanted).count >= 2 && relevance.isShared(by: $0) }) { return true }
            return meeting.lines.indices.contains { meeting.lines[$0].terms.intersection(wanted).count >= 2 && relevance.isShared(by: Self.near($0, in: meeting.lines)) }
        }
        guard supported else { return nil }
        // The sentence shows in any case. So the summary that it cites is its
        // source also when only the sentence is about the question. A time
        // cites no summary: "$900 [1 10:33]" can stand for its "$400".
        for mark in marks {
            guard let number = mark.meeting, !isBorrowed(number) else { continue }
            let isCited = if case .summary = mark { true } else { labels.contains(number) }
            if let link = summaryLink(number, shown: shown, numbers: isCited ? [] : numbers, isAbout: true, where: { $0.intersection(wanted).count >= 2 }) {
                return link
            }
        }
        return .noLine
    }

    /// The link to the summary of meeting `number` of the prompt when one of
    /// its lines is about the question, `holds` is true for its terms, and it
    /// has each of `numbers`. A summary in another language than the question,
    /// or than a sentence of `languages`, shares no words with it, so there
    /// each line will do. `isAbout`: the sentence is about the question.
    private func summaryLink(
        _ number: Int,
        shown: String,
        languages: [NLLanguage: Double] = [:],
        numbers: Set<String> = [],
        isAbout: Bool = false,
        where holds: (Set<String>) -> Bool
    ) -> MeetingAnswerResult.Outcome? {
        guard meetings.indices.contains(number - 1) else { return nil }
        let meeting = meetings[number - 1]
        let isForeign = Self.areForeign(languages, meeting.summaryLanguages)
        let isForeignQuestion = Self.areForeign(questionLanguages, meeting.summaryLanguages)
        // The day of the meeting alone is no answer to "When are the
        // interviews?".
        let rest = MeetingTime.withoutDates(shown)
        let isDay = rest.count < shown.count && !rest.contains(where: \.isLetter)
        let sources = sources(in: meeting, shown: shown, isAbout: isAbout || isForeignQuestion && !isDay)
        let isLinked = meeting.summary != nil && sources.contains { line in
            (isForeign || holds(line)) && numbers.isSubset(of: line) && (isAbout || isForeignQuestion || relevance.isShared(by: line))
        }
        return isLinked ? .summary(meeting.id) : nil
    }

    /// True when it is almost certain that two texts are in different
    /// languages: the chance that both are in one is less than 1 in 1,000. A
    /// short text gives no clear answer: "No agenda." reads as Portuguese.
    /// False when one of the texts tells no language.
    private static func areForeign(_ first: [NLLanguage: Double], _ second: [NLLanguage: Double]) -> Bool {
        guard !first.isEmpty, !second.isEmpty else { return false }
        return first.reduce(0) { $0 + $1.value * (second[$1.key] ?? 0) } < 0.001
    }

    /// The chance of each language for the text; empty for a text that holds
    /// only names and numbers, such as "José de la Cruz" and "$900."
    static func languages(of text: String) -> [NLLanguage: Double] {
        guard text.contains(plainWord) else { return [:] }
        let recognizer = NLLanguageRecognizer()
        // The recognizer takes each Hindi text with "₹" in it for Marathi.
        recognizer.processString(text.replacing("₹", with: ""))
        var languages = recognizer.languageHypotheses(withMaximum: 30)
        // It reads one script: "Marta lease sign करेंगी." is English to it. So
        // two texts that both hold letters of another script than Latin have
        // this language in common.
        if text.contains(/[\p{L}--\p{Script=Latin}]/) {
            languages[.undetermined] = 1
        }
        return languages
    }

    /// The start of a word that is no part of a name: four small letters, as
    /// "de", "von" and "los" have fewer, or any word in a script with no
    /// capital letters, where a name looks like every other word.
    private static let plainWord = /\b(?:\p{Ll}{4}|\p{Lo})/

    /// The terms of each line of the meeting's summary, and of its header
    /// when the question asks only about the meeting, or the sentence is
    /// about the question (`isAbout`), and the sentence, as `shown`, adds no
    /// term to the header: "Corvel review, Tue 16 Dec 2025." A meeting with no
    /// summary gets no header link.
    private func sources(in meeting: Meeting, shown: String, isAbout: Bool = false) -> [Set<String>] {
        let isCopy = (isAbout || meeting.isAskedAbout) && Self.copyTerms(in: shown, except: meeting.headerWords, tagger: tagger).isSubset(of: meeting.header)
        return (meeting.summary ?? []) + (isCopy ? [meeting.header] : [])
    }

    /// The words of a question about a meeting itself: when the user met a
    /// person, or who attended. "Join" is none: "When did Dana join?" asks
    /// about another fact.
    private static let meetingWords: Set<String> = ["last", "first", "latest", "meet", "meeting", "see", "speak", "attend", "attendee"]

    /// The terms of a header or of its copy, with the words that deny or
    /// move it, which the tagger drops: "The Corvel review was without
    /// Priya." "Not" and "never" are terms.
    private static func copyTerms(in text: String, except: Set<String> = [], tagger: NLTagger) -> Set<String> {
        MeetingTerms.terms(in: MeetingTime.writtenOut(text), tagger: tagger, keepsAuxiliaries: false, except: except)
            .union(negations.intersection(MeetingTerms.words(in: text)).subtracting(except))
    }

    private static let negations: Set<String> = ["no", "none", "neither", "nor", "without", "except", "minus", "before", "after", "until", "since"]

    /// The line at `seconds` of `meetings[meeting]`, and how many terms of
    /// `wanted` it shares with the lines near it; nil when it shares none,
    /// unless the line is in another language than the reply: an English
    /// sentence shares no words with its Hindi line. An "Others" line is no
    /// source of what a named person said unless it names that person.
    private func source(at seconds: Int, in meeting: Int, wanted: Set<String>, named: Set<String>, replyLanguage: NLLanguage?) -> (index: Int, shared: Int)? {
        let lines = meetings[meeting].lines
        guard let index = lines.firstIndex(where: { $0.ask.seconds == seconds }) else { return nil }
        if lines[index].isOthers, !named.isEmpty, named.isDisjoint(with: MeetingLibraryMeeting.nameWords(in: MeetingTime.withoutDates(lines[index].spoken))) {
            return nil
        }
        let shared = Self.near(index, in: lines).intersection(wanted).count
        guard shared == 0 else { return (index, shared) }
        return replyLanguage != nil && language(of: lines[index], in: meetings[meeting]) != replyLanguage ? (index, 0) : nil
    }

    /// Of the line, or of the meeting's lines when the line is too short to
    /// tell it.
    private func language(of line: Line, in meeting: Meeting) -> NLLanguage? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(line.ask.text)
        return recognizer.languageHypotheses(withMaximum: 1).first { $0.value >= 0.9 }?.key ?? meeting.language
    }

    /// The terms of the line and of the lines near it that the prompt shows
    /// next to it, with no "…" between.
    private static func near(_ line: Int, in lines: [Line]) -> Set<String> {
        var terms = lines[line].terms
        var index = line
        while index > 0, line - index < nearLines, lines[index - 1].position == lines[index].position - 1 {
            index -= 1
            terms.formUnion(lines[index].terms)
        }
        index = line
        while index + 1 < lines.count, index - line < nearLines, lines[index + 1].position == lines[index].position + 1 {
            index += 1
            terms.formUnion(lines[index].terms)
        }
        return terms
    }

    /// The phrase of the prompt, also as a model varies it.
    private static let notSaid = [MeetingLibraryPrompt.notSaid, "The meetings do not say.", MeetingAnswerPrompt.notSaid, "The meeting does not say.", "The transcript does not say."]

    /// The phrase as the whole sentence: "The notes do not say the date, but
    /// Priya sends it on Friday." holds a fact.
    private static func isNotSaid(_ sentence: String) -> Bool {
        notSaid.contains { MeetingReply.says($0, sentence) }
    }

    /// "Your meetings do not say anything about other features.": with no
    /// source, a claim about meetings that the model read only a part of.
    private static func startsNotSaid(_ sentence: String) -> Bool {
        let text = sentence.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters)).lowercased()
        return notSaid.contains { text.hasPrefix($0.dropLast().lowercased()) }
    }

    /// Words that hold no fact, as the measured check had them.
    private static let plainWords: Set<String> = [
        "yes", "no", "not", "so", "then", "there", "here", "more", "most", "only", "own", "same", "too", "very", "just", "also",
        "again", "ever", "still", "yet", "let", "get", "give", "tell", "say", "talk", "discuss", "decide", "happen", "one", "two",
    ]

    /// The terms of each line of a summary, with those of the heading above
    /// it. "Femi owns the load test." has no source in a summary whose line
    /// about Femi is about the auditors.
    private static func lineTerms(of summary: String, tagger: NLTagger) -> [Set<String>] {
        var heading: Set<String> = []
        var lines: [Set<String>] = []
        for line in summary.components(separatedBy: .newlines) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("#") {
                heading = terms(in: text, tagger: tagger)
            } else if !text.isEmpty {
                lines.append(terms(in: text, tagger: tagger).union(heading))
            }
        }
        return lines
    }

    private static func terms(in text: String, except: Set<String> = [], tagger: NLTagger) -> Set<String> {
        MeetingTerms.terms(in: MeetingTime.writtenOut(text), tagger: tagger, keepsAuxiliaries: false, except: except).subtracting(plainWords)
    }

    /// A sentence that tells what a person said or does.
    private static let speaks = /(?i)\b(said|says|asked|asks|wants|will|suggested|proposed|pushed|owns|agreed|promised|offered)\b/
}
