import Foundation
import NaturalLanguage

/// The sentences of a model's reply to an Ask and the times that they cite.
struct MeetingReply {
    /// A time of the reply, "[00:47]", or "[2 00:47]" for the line at
    /// 00:47 of meeting 2 of a prompt that numbers its meetings.
    struct Time: Equatable {
        let meeting: Int?
        let seconds: Int
    }

    /// "[2 00:47]" names a line, and "[2]" the summary of meeting 2 of a
    /// prompt that numbers its meetings.
    enum Mark: Equatable {
        case time(Time)
        case summary(meeting: Int)

        var time: Time? {
            guard case let .time(time) = self else { return nil }
            return time
        }

        var meeting: Int? {
            switch self {
            case let .time(time): time.meeting
            case let .summary(meeting): meeting
            }
        }
    }

    struct Sentence: Equatable {
        /// Without its marks.
        let text: String
        /// The readable marks of the sentence, in reply order.
        let marks: [Mark]
        /// The sentence holds a bracket, also one with no readable mark.
        let isMarked: Bool
        let start: MeetingAnswer.Sentence.Start

        var times: [Time] {
            marks.compactMap(\.time)
        }
    }

    let sentences: [Sentence]
    /// Bracketed times of the reply that are not a time, such as [14:201].
    let unreadableTimes: Int

    /// Reads the reply line by line. A mark belongs to the sentence that
    /// holds it or that it ends; a mark at the start of a line belongs to
    /// the next sentence, and so does a line of marks alone when `numbered`
    /// is false. `numbered`: the prompt numbers its meetings, as Ask your
    /// meetings does: "[2]" is a summary mark, a line of marks alone goes,
    /// and a reply of marks alone has no sentence. Three or more lines of
    /// only a time and a label such as "Others" that end the reply, below a
    /// complete sentence, go: a small model lists the lines that it used.
    /// Fewer can be a list of people. Throws for a reply with no sentence
    /// (and with `numbered`, no mark): that is a failure of the model, not
    /// an answer.
    init(_ reply: String, to question: String, numbered: Bool = false) throws {
        // With the question: "28. Januar." alone reads as Danish.
        let isGerman = NLLanguageRecognizer.dominantLanguage(for: question + "\n" + reply) == .german
        var sentences: [Sentence] = []
        var unreadable = 0
        var carried: [Mark] = []
        var marked = false
        var sources = 0
        for line in reply.components(separatedBy: .newlines) {
            let parsed = Self.parse(line, numbered: numbered, isGerman: isGerman)
            unreadable += parsed.unreadable
            guard let first = parsed.sentences.first else {
                marked = marked || !parsed.loose.isEmpty
                if !numbered {
                    carried += parsed.loose
                }
                continue
            }
            sentences.append(Sentence(text: first.text, marks: carried + first.marks, isMarked: !carried.isEmpty || first.isMarked, start: parsed.isItem ? .item : .line))
            sentences += parsed.sentences.dropFirst().map { Sentence(text: $0.text, marks: $0.marks, isMarked: $0.isMarked, start: .sameLine) }
            carried = []
            sources = parsed.isSource ? sources + 1 : 0
        }
        if sources > 2, let end = sentences.dropLast(sources).last?.text.last, ".!?…।。！？".contains(end) {
            sentences.removeLast(sources)
        }
        guard !sentences.isEmpty || numbered && marked else {
            throw MeetingSummaryError.failed(.empty)
        }
        self.sentences = sentences
        unreadableTimes = unreadable
    }

    /// `text` is `phrase`, with other marks or cases.
    static func says(_ phrase: String, _ text: String) -> Bool {
        let marks = CharacterSet.whitespaces.union(.punctuationCharacters)
        return text.trimmingCharacters(in: marks).lowercased() == phrase.trimmingCharacters(in: marks).lowercased()
    }

    /// `loose`: the marks of a line with no sentence. `isItem`: the line is
    /// a list item. `isSource`: it holds only a time and one of
    /// `sourceLabels`.
    private static func parse(_ line: String, numbered: Bool, isGerman: Bool) -> (sentences: [(text: String, marks: [Mark], isMarked: Bool)], loose: [Mark], unreadable: Int, isItem: Bool, isSource: Bool) {
        let text = line.replacingOccurrences(of: "**", with: "").replacing(copiedMark, with: "")
        var rest = Substring((isGerman ? text.replacing(germanDay) { $0.output.1 + dayPeriod } : text).trimmingCharacters(in: .whitespaces))
        let mark = rest.prefixMatch(of: listMark)
        if let mark {
            rest = rest[mark.range.upperBound...]
        }
        var plain = ""
        var marks: [(offset: Int, mark: Mark)] = []
        var brackets: [Int] = []
        var unreadable = 0
        while let match = rest.firstMatch(of: numbered ? numberedMarker : marker) {
            plain += rest[..<match.range.lowerBound]
            brackets.append(plain.count)
            let marked = numbered ? Self.numberedMarks(in: match.output.1) : Self.times(in: match.output.1).map(Mark.time)
            marks += marked.map { (plain.count, $0) }
            unreadable += marked.isEmpty ? 1 : 0
            rest = rest[match.range.upperBound...]
            if plain.isEmpty {
                rest = rest.trimmingPrefix(leadingTimeColon)
            } else if let next = rest.first, next.isLetter || next.isNumber {
                plain += " "
            }
        }
        plain += rest
        plain = plain.replacing(lowercaseStart) { $0.output.1 + $0.output.2.capitalized }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = plain
        let ranges = tokenizer.tokens(for: plain.startIndex ..< plain.endIndex)
        var sentences: [(text: String, marks: [Mark], isMarked: Bool)] = []
        for (index, range) in ranges.enumerated() {
            let start = index == 0 ? 0 : plain.distance(from: plain.startIndex, to: range.lowerBound)
            let end = index == ranges.count - 1 ? Int.max : plain.distance(from: plain.startIndex, to: range.upperBound)
            let text = plain[range].replacing(dayPeriod, with: ".").trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            sentences.append((text, marks.filter { $0.offset >= start && $0.offset < end }.map(\.mark), brackets.contains { $0 >= start && $0 < end }))
        }
        let isSource = mark == nil && marks.contains { $0.offset == 0 && $0.mark.time != nil } && sourceLabels.contains { says($0, plain) }
        return (sentences, sentences.isEmpty ? marks.map(\.mark) : [], unreadable, mark != nil, isSource)
    }

    /// The times in a bracket: "00:47", "00:47, 01:12", "00:47-00:52", or
    /// "2 00:47" with the number of a meeting.
    private static func times(in bracket: Substring) -> [Time] {
        var meeting: Int?
        var times: [Time] = []
        for word in words(of: bracket) {
            if let number = Int(word) {
                meeting = number
            } else if let seconds = seconds(String(word)) {
                times.append(Time(meeting: meeting, seconds: seconds))
            }
        }
        return times
    }

    /// The marks of a bracket of a numbered prompt, part by part, with the
    /// fields split at spaces and a leading "Meeting" dropped: "2" or
    /// "Meeting 2" is a summary, "2 00:47" a line, and "00:47" a line of the
    /// meeting before it. A range such as "2 00:47-00:52" is the line at its
    /// start. Any other part, such as "2 04:99", "3-00:15" or "8 8 18:33", is
    /// no mark.
    private static func numberedMarks(in bracket: Substring) -> [Mark] {
        var meeting: Int?
        var marks: [Mark] = []
        for part in bracket.split(separator: ",") {
            let fields = part.replacing(/^\s*(?i:meeting)\s+/, with: "").replacing(/\s*[-–]\s*/, with: "-").split(whereSeparator: \.isWhitespace).map(String.init)
            switch (fields.count, fields.first.flatMap(Self.meetingNumber)) {
            case let (1, number?):
                meeting = number
                marks.append(.summary(meeting: number))
            case let (2, number?):
                meeting = number
                marks += start(of: fields[1]).map { [.time(Time(meeting: number, seconds: $0))] } ?? []
            case (1, nil) where meeting != nil:
                marks += start(of: fields[0]).map { [.time(Time(meeting: meeting, seconds: $0))] } ?? []
            default:
                continue
            }
        }
        return marks
    }

    /// The seconds of "00:47", or of the start of "00:47-00:52".
    private static func start(of field: String) -> Int? {
        field.split(separator: "-", omittingEmptySubsequences: false).first.flatMap { seconds(String($0)) }
    }

    /// The number of "2" or "12"; nil for "0", "-1", "+2" or a number too
    /// large for an Int.
    private static func meetingNumber(_ field: String) -> Int? {
        guard field.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(field), number > 0 else { return nil }
        return number
    }

    private static func words(of bracket: Substring) -> [Substring] {
        bracket.replacing(/\s*:\s*/, with: ":").split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != ":" })
    }

    /// The seconds of "m:ss", "mm:ss", "mmm:ss" or "h:mm:ss"; nil for
    /// anything else.
    static func seconds(_ clock: String) -> Int? {
        let parts = clock.split(separator: ":", omittingEmptySubsequences: false)
        guard (2 ... 3).contains(parts.count), parts[0].count <= 3, parts.dropFirst().allSatisfy({ $0.count == 2 }),
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else {
            return nil
        }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == parts.count, numbers.dropFirst().allSatisfy({ $0 < 60 }) else {
            return nil
        }
        return numbers.reduce(0) { $0 * 60 + $1 }
    }

    /// A bracket with a time, and the spaces or commas before it. Of a
    /// bracket that does not close, only the times. Also a time that no clock
    /// shows, such as "14:201": it never shows as text.
    private static let marker = /[\s,]*\[([^\[\]]*?\d+(?:\s*:\s*\d+)+(?:[^\[\]]*(?=\])|(?:[\s,–-]+\d+(?:\s*:\s*\d+)+)*))\]*/
    /// Also a closed bracket of meeting numbers alone, "[2]", "[2, 3]" or
    /// "[Meeting 2]" as the prompt's header names it, and one that starts
    /// with a meeting number and holds no time, such as "[1 1013]" or
    /// "[1 Dates and numbers]": no mark, and no text. With a comma before the
    /// heading, "[1, Dates and numbers]", it is the mark of summary 1. "[1,000
    /// users]" is text.
    private static let numberedMarker = /[\s,]*\[(\s*(?:(?i:meeting)\s+)?\d+(?:\s*,\s*(?:(?i:meeting)\s+)?\d+)*\s*(?=\])|[^\[\]]*?\d+(?:\s*:\s*\d+)+(?:[^\[\]]*(?=\])|(?:[\s,–-]+\d+(?:\s*:\s*\d+)+)*)|\s*(?:(?i:meeting)\s+)?\d+(?:\s+|,\s+(?=\p{Lu}))[^\[\]]+(?=\]))\]*/
    /// Words of the prompt that a model writes as the source of a sentence. The
    /// "[Meeting]" of an email is a placeholder, and it stays.
    private static let copiedMark = /[\s,]*(?:\[(?:mm:ss|meeting|notes|end of notes|transcript)\]|\[Part [12]\](?=\s*(?:[.,;:!?\[]|$))|<\/?(?:meeting|notes|transcript)>)/
    /// Apple's model starts sentences with these words of the prompt as the
    /// prompt writes them, and the tokenizer finds no sentence that starts in
    /// lower case.
    private static let lowercaseStart = /(^\s*|[.!?]\s+)(you|they|this)\b/

    /// The day of a German date, "27. Januar". Its period ends no sentence and
    /// makes no list mark, but the tokenizer ends a sentence before the capital
    /// letter of the month. So `parse` puts `dayPeriod` in its place. In
    /// English, "We chose option 2. April sales doubled." is two sentences.
    private static let germanDay = /\b(0?[1-9]|[12]\d|3[01])\.(?=\s+(?:Januar|Jänner|Februar|März|April|Mai|Juni|Juli|August|September|Oktober|November|Dezember|Jan|Feb|Mär|Apr|Jun|Jul|Aug|Sept?|Okt|Nov|Dez)\b)/
    /// A private character: no reply holds it.
    private static let dayPeriod = "\u{E000}"
    private static let listMark = /(?:[-*•]|\d+[.)])\s+/
    /// The labels of a call that name nobody, with the words that
    /// `MeetingAskUser` writes for them.
    private static let sourceLabels = [MeetingAnswerPrompt.userLabel, "You", MeetingAnswerPrompt.others(nil), "They"]
    /// The colon after a time that starts a line: "[00:10]: Thursday."
    private static let leadingTimeColon = /\s*:\s*/
}

/// Which text a question is about: it shares a term with the question or its
/// search words that does not only frame the question.
struct MeetingAnswerRelevance {
    /// Words that frame or negate a question, such as "What did we decide
    /// about X?", and tell nothing about what it asks. English only.
    static let frameWords: Set<String> = ["decide", "decision", "agree", "say", "discuss", "talk", "plan", "next", "step", "think", "want", "not"]
    /// They name no subject: "What did we decide in this meeting?"
    private static let meetingWords: Set<String> = ["meeting", "call"]

    private let wanted: Set<String>
    /// All terms of the question.
    private let asked: Set<String>
    /// The question names no subject, so each fact of the meeting is about it.
    let isBroad: Bool

    init(question: String, searchWords: String, isBroad: Bool, tagger: NLTagger) {
        let frame = NLLanguageRecognizer.dominantLanguage(for: question) == .english ? Self.frameWords : []
        asked = MeetingTerms.terms(in: MeetingTime.writtenOut(question), tagger: tagger, keepsAuxiliaries: false)
        let own = asked.subtracting(frame)
        wanted = own.union(MeetingTerms.terms(in: MeetingTime.writtenOut(searchWords), tagger: tagger, keepsAuxiliaries: false).subtracting(frame))
        self.isBroad = isBroad
    }

    /// A fact of the meeting with these terms is about the question.
    func isShared(by terms: Set<String>) -> Bool {
        isBroad || !wanted.subtracting(Self.meetingWords).isDisjoint(with: terms)
    }

    /// A line or a note with the terms `fact` is about the question and holds
    /// a term that `answer` adds to it. The agenda item "Board meeting" is not
    /// an answer to "Who presents at the board meeting?", and it does not say
    /// that Marta does.
    func isAnswer(_ answer: Set<String>, from fact: Set<String>, speaker: Set<String> = []) -> Bool {
        isShared(by: fact) && !answer.subtracting(asked).isDisjoint(with: fact.union(speaker))
    }
}

/// The sentences of a reply that the answer shows.
struct MeetingAnswerResult: Sendable {
    enum Outcome: Equatable, Sendable {
        /// A time of the reply led to a line; `moved` when the line's time
        /// is not that time.
        case cited(MeetingAnswer.Cite, moved: Bool)
        /// The words found the line: no time of the reply led to one that
        /// shares them, or a line holds far more of them than the line at
        /// the time.
        case placedByWords(MeetingAnswer.Cite)
        /// Or from `MeetingAskFacts`.
        case fromNotes
        /// The saved summary of this meeting holds the fact, or for Ask your
        /// meetings the header that the prompt shows above that summary.
        case summary(UUID)
        case noLine

        var logName: String {
            switch self {
            case .cited(_, moved: false):
                return "cited"
            case .cited(_, moved: true):
                return "moved"
            case .placedByWords:
                return "by_words"
            case .fromNotes:
                return "from_notes"
            case .summary:
                return "summary"
            case .noLine:
                return "no_line"
            }
        }
    }

    struct Sentence: Equatable, Sendable {
        let text: String
        let outcome: Outcome
        let start: MeetingAnswer.Sentence.Start

        var cite: MeetingAnswer.Cite? {
            switch outcome {
            case let .cited(cite, _), let .placedByWords(cite):
                return cite
            case .fromNotes, .summary, .noLine:
                return nil
            }
        }

        var summaryOf: UUID? {
            guard case let .summary(meeting) = outcome else { return nil }
            return meeting
        }
    }

    /// Empty when the source lacks the answer.
    let sentences: [Sentence]
    let unreadableTimes: Int
    /// Of an Ask of one meeting: the model read only some lines of the
    /// transcript.
    var isFromPart = false

    /// The first `count` points, without the line before a list, such as "Here
    /// are the main points:". A small model can write more than it was asked
    /// for, mostly wrong tasks.
    func points(_ count: Int) -> MeetingAnswerResult {
        var points = sentences[...]
        if let first = points.first, first.start == .line, first.text.hasSuffix(":") {
            points = points.dropFirst()
        }
        let starts = points.indices.filter { points[$0].start != .sameLine }
        let end = starts.dropFirst(count).first ?? points.endIndex
        return MeetingAnswerResult(sentences: Array(points[..<end]), unreadableTimes: unreadableTimes, isFromPart: isFromPart)
    }

    var answer: MeetingAnswer {
        MeetingAnswer(
            sentences: sentences.map { MeetingAnswer.Sentence(text: $0.text, cite: $0.cite, summaryOf: $0.summaryOf, start: $0.start) },
            isFromPart: isFromPart
        )
    }
}

extension MeetingAnswerResult {
    /// `outcome`: of each sentence and its position, nil when the answer
    /// leaves the sentence out. A sentence that repeats the one before it
    /// goes too: a small model can write it again and again. The first
    /// sentence that stays on a line of the reply starts that line.
    init(_ reply: MeetingReply, isFromPart: Bool = false, outcome: (Int, MeetingReply.Sentence) -> Outcome?) {
        var sentences: [Sentence] = []
        var start = MeetingAnswer.Sentence.Start.line
        for (index, sentence) in reply.sentences.enumerated() {
            if sentence.start != .sameLine {
                start = sentence.start
            }
            guard let outcome = outcome(index, sentence) else { continue }
            let next = Sentence(text: sentence.text, outcome: outcome, start: start)
            if let last = sentences.last, last.text == next.text, last.cite?.meetingID == next.cite?.meetingID, last.summaryOf == next.summaryOf { continue }
            sentences.append(next)
            start = .sameLine
        }
        self.init(sentences: sentences, unreadableTimes: reply.unreadableTimes, isFromPart: isFromPart)
    }
}

/// Finds the transcript line behind each sentence of a reply about one
/// meeting, so the app never shows a time that the model made up. A sentence
/// with no such line shows with no time: the model alone decides if the
/// meeting answers the question, with the phrase
/// `MeetingAnswerPrompt.notSaid`.
struct MeetingAnswerCheck {
    private let lines: [MeetingAskLine]
    private let question: String
    private let transcript: MeetingTerms
    private let notes: MeetingTerms
    private let facts: MeetingTerms
    private let relevance: MeetingAnswerRelevance
    private let tagger = MeetingTerms.tagger()

    /// A read line that holds this share of a sentence's words is its line,
    /// also when the model wrote the time of a line that holds `quoteLead`
    /// less, such as the reply after it.
    private static let quoteShare = 0.8
    private static let quoteLead = 0.3

    /// `searchWords`: "" when the Ask did not need them. `facts`: of the
    /// requests, when they do not hold all facts of the input.
    init(_ input: MeetingAskInput, question: String, searchWords: String, facts: String? = nil) {
        lines = input.lines
        self.question = question
        transcript = MeetingTerms(lines: input.lines.map { MeetingTime.writtenOut(input.shown($0.text)) })
        notes = MeetingTerms(lines: input.notes.map { MeetingTime.writtenOut(input.shown($0)) })
        self.facts = MeetingTerms(lines: [MeetingTime.writtenOut(facts ?? input.facts.text)])
        relevance = MeetingAnswerRelevance(question: question, searchWords: searchWords, isBroad: MeetingQuestionScope.namesNoSubject(question, tagger: tagger), tagger: tagger)
    }

    /// A model that refuses gets a second request, but not for "What did we
    /// decide?" about a part of the transcript: the part often holds no answer,
    /// and `resultAfterRefusal` takes any line of it for one.
    func asksAgain(about part: MeetingAnswerPrompt.Part) -> Bool {
        if case .whole = part { return true }
        return !relevance.isBroad
    }

    /// `read`: the transcript lines that the model read.
    func result(of reply: String, read: [Int]) throws -> MeetingAnswerResult {
        let reply = try MeetingReply(reply, to: question)
        let sources = sources(of: reply, read: read)
        // Some models write the phrase before a good answer, and some write
        // it before facts beside the question.
        let isAnswered = sources.compactMap { $0 }.contains { $0.isSupported && relevance.isShared(by: $0.terms) }
        let isRefusal = Self.isNotSaid(reply.sentences[0].text) && !isAnswered
        return MeetingAnswerResult(reply, isFromPart: read.count < lines.count) { index, _ in isRefusal ? nil : sources[index]?.outcome }
    }

    /// The result of the answers in a reply to `answerAfterRefusal`, nil when
    /// the model refuses again. When no line answers, a small model copies a
    /// line beside the question and answers from it, often with the words of
    /// the question. So the text behind the answer must be about the question
    /// too, and hold what the answer adds to it.
    func resultAfterRefusal(of answers: String, read: [Int]) throws -> MeetingAnswerResult? {
        let reply = try MeetingReply(answers, to: question)
        let sources = sources(of: reply, read: read)
        let isAnswered = sources.compactMap { $0 }.contains { $0.isSupported && $0.isAnswer }
        let result = MeetingAnswerResult(reply, isFromPart: read.count < lines.count) { index, _ in sources[index]?.outcome }
        return isAnswered && !Self.isRefusal(result) ? result : nil
    }

    /// The model says that the meeting does not answer the question, with the
    /// phrase or in its own words: "The transcript does not say who owns it."
    /// A sentence with "and", "but", "although" or "though", when that is not
    /// its last word, can hold a fact too, and so can a clause before "is not
    /// mentioned": "It ships on Friday, while the hour is not mentioned in the
    /// transcript."
    static func isRefusal(_ result: MeetingAnswerResult) -> Bool {
        isRefusal(result.sentences.map(\.text))
    }

    static func isRefusal(_ sentences: [String]) -> Bool {
        guard sentences.count == 1 else { return sentences.isEmpty }
        let text = sentences[0].lowercased()
        guard !text.contains(/\b(?:and|but|although|though(?!\W*$))\b/) else { return false }
        if let match = text.firstMatch(of: notMentioned),
           !text[..<match.range.lowerBound].contains(/[,:](?!\d)|[;—–]| - |\b(?:while|whereas)\b/) {
            return true
        }
        return text.contains(refusal)
    }

    /// The phrase of the prompt, also as a small model varies it. It must be
    /// the whole sentence: "The meeting does not say who tests it, but Tom
    /// builds it." holds a fact.
    private static func isNotSaid(_ sentence: String) -> Bool {
        [MeetingAnswerPrompt.notSaid, "The meeting does not say.", "The meeting did not say.", "The transcript does not say."].contains { MeetingReply.says($0, sentence) }
    }

    /// Of a line, or of all the talk when the line is too short to tell it.
    private func language(at line: Int, read: [Int]) -> NLLanguage? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(lines[line].text)
        return recognizer.languageHypotheses(withMaximum: 1).first { $0.value >= 0.9 }?.key
            ?? NLLanguageRecognizer.dominantLanguage(for: read.map { lines[$0].text }.joined(separator: "\n"))
    }

    private struct Source {
        /// Of the sentence.
        let terms: Set<String>
        let outcome: MeetingAnswerResult.Outcome
        /// A line or a note shares words with the sentence. `MeetingAskFacts`
        /// counts only for a sentence that shows no time: the title shares
        /// words with many sentences.
        let isSupported: Bool
        /// By one of the lines, or the note, that share words with the
        /// sentence. `outcome` names only one of them.
        let isAnswer: Bool
    }

    /// Nil for the phrase.
    private func sources(of reply: MeetingReply, read: [Int]) -> [Source?] {
        // With the question: "Marta." alone reads as Catalan.
        let replyLanguage = NLLanguageRecognizer.dominantLanguage(for: ([question] + reply.sentences.map(\.text)).joined(separator: "\n"))
        return reply.sentences.map { Self.isNotSaid($0.text) ? nil : source(of: $0, read: read, replyLanguage: replyLanguage) }
    }

    private func source(of sentence: MeetingReply.Sentence, read: [Int], replyLanguage: NLLanguage?) -> Source {
        let terms = MeetingTerms.terms(in: MeetingTime.writtenOut(sentence.text), tagger: tagger)
        let named = sentence.times.map { time in read.filter { lines[$0].seconds == time.seconds } }
        let timedMatches = named.compactMap { transcript.best(for: terms, in: $0) }
        let timed = timedMatches.map(\.index)
        // Without the auxiliary verbs: "Where is the release?" is not the
        // line of "The release is planned for Tuesday."
        let content = MeetingTerms.terms(in: MeetingTime.writtenOut(sentence.text), tagger: tagger, keepsAuxiliaries: false)
        let line = transcript.best(for: terms, in: read.filter { content.intersection(transcript.lines[$0]).count >= min(2, content.count) })
        let bestNote = notes.best(for: terms, in: notes.lines.indices)
        let isAnswer = (timed + [line?.index].compactMap { $0 }).contains {
            relevance.isAnswer(content, from: transcript.lines[$0], speaker: MeetingTerms.terms(in: lines[$0].speaker ?? "", tagger: tagger))
        } || bestNote.map { relevance.isAnswer(content, from: notes.lines[$0.index]) } ?? false
        func source(_ outcome: MeetingAnswerResult.Outcome, isSupported: Bool = true) -> Source {
            Source(terms: terms, outcome: outcome, isSupported: isSupported, isAnswer: isAnswer)
        }

        if let timedLine = timedMatches.first {
            if let line, line.share >= Self.quoteShare, line.share >= timedLine.share + Self.quoteLead {
                return source(.placedByWords(MeetingAnswer.Cite(lines[line.index])))
            }
            return source(.cited(MeetingAnswer.Cite(lines[timedLine.index]), moved: false))
        }
        // "You have to do the following:" holds no fact.
        guard !sentence.text.hasSuffix(":") else { return source(.noLine, isSupported: false) }
        let note = bestNote?.share ?? 0
        let fact = facts.best(for: terms, in: facts.lines.indices)?.share ?? 0
        // A small model often cites the "Yes." after the line.
        if let line, line.share >= max(note, fact) {
            return source(.placedByWords(MeetingAnswer.Cite(lines[line.index])))
        }
        // It writes a time after a fact of the notes too, and the first
        // line's time after a fact about the meeting itself. An English
        // sentence shares no words with its Hindi line, so there the time
        // tells the line.
        if let cited = named.lazy.compactMap(\.first).first, note == 0 || language(at: cited, read: read) != replyLanguage, fact <= note || cited > 0 {
            return source(.cited(MeetingAnswer.Cite(lines[cited]), moved: false), isSupported: line != nil || note > 0)
        }
        let isSupported = note > 0 || fact > 0
        return source(isSupported ? .fromNotes : .noLine, isSupported: isSupported)
    }

    /// A match runs a further request, which can replace the answer. "They did
    /// not have approval.", "The fee was not specified in the contract." and
    /// "It ends on Friday, although the notes do not say the hour." are
    /// answers. "Okay, the meeting does not say." is none.
    private static let refusal = #/
        ^(?:\w+,\ )?(?:the|this|these|your)(?:\ provided)?(?:\ (?:meetings?|transcripts?|conversation|notes|minutes|lines|parts|summary|summaries))+(?:\ provided)?
            \ (?:does|do|did)(?:\ not|n['\u{2019}]t)(?:\ \w+ly)?
            \ (?:say|mention|specify|state|(?:contain|provide|include|give)(?:\ (?:any|an|the|specific|enough))*\ (?:information|details?|answer))\b
        | ^it\ (?:is|was)(?:\ not|n['\u{2019}]t)(?:\ \w+ly)?\ (?:said|mentioned|specified|stated)\b
        /#

    /// "The price is not mentioned in the provided transcript." It matches
    /// only at the end of the sentence: "The fee was not discussed in the
    /// meeting with the vendor." is an answer.
    private static let notMentioned = #/
        \ (?:is|was|are|were)(?:\ not|n['\u{2019}]t)(?:\ \w+ly)?\ (?:mentioned|specified|stated|discussed)
            \ in\ (?:the|this|these|your)(?:\ provided)?
            (?:\ (?:meetings?|transcripts?|conversation|notes|minutes|lines|parts|summary|summaries|context|text|segments?))+(?:\ provided)?[.!]?$
        /#
}
