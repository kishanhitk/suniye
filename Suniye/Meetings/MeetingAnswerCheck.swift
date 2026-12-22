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

    struct Sentence: Equatable {
        /// Without its times.
        let text: String
        /// The readable times of the sentence, in reply order.
        let times: [Time]
        let start: MeetingAnswer.Sentence.Start
    }

    let sentences: [Sentence]
    /// Bracketed times of the reply that are not a time, such as [14:201].
    let unreadableTimes: Int

    /// Reads the reply line by line. A time belongs to the sentence that
    /// holds it or that it ends; a time at the start of a line, or on a line
    /// with no sentence, belongs to the next sentence. Throws for a reply
    /// with no sentence: that is a failure of the model, not an answer.
    init(_ reply: String) throws {
        var sentences: [Sentence] = []
        var unreadable = 0
        var carried: [Time] = []
        for line in reply.components(separatedBy: .newlines) {
            let parsed = Self.parse(line)
            unreadable += parsed.unreadable
            guard let first = parsed.sentences.first else {
                carried += parsed.loose
                continue
            }
            sentences.append(Sentence(text: first.text, times: carried + first.times, start: parsed.isItem ? .item : .line))
            sentences += parsed.sentences.dropFirst().map { Sentence(text: $0.text, times: $0.times, start: .sameLine) }
            carried = []
        }
        guard !sentences.isEmpty else {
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

    /// `loose`: the times of a line with no sentence. `isItem`: the line is
    /// a list item.
    private static func parse(_ line: String) -> (sentences: [(text: String, times: [Time])], loose: [Time], unreadable: Int, isItem: Bool) {
        var rest = Substring(line.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces))
        let mark = rest.prefixMatch(of: listMark)
        if let mark {
            rest = rest[mark.range.upperBound...]
        }
        var plain = ""
        var times: [(offset: Int, time: Time)] = []
        var unreadable = 0
        while let match = rest.firstMatch(of: marker) {
            plain += rest[..<match.range.lowerBound]
            let marked = Self.times(in: match.output.1)
            times += marked.map { (plain.count, $0) }
            unreadable += marked.isEmpty ? 1 : 0
            rest = rest[match.range.upperBound...]
            if let next = rest.first, next.isLetter || next.isNumber, !plain.isEmpty {
                plain += " "
            }
        }
        plain += rest
        plain = plain.replacing(lowercaseStart) { $0.output.1 + $0.output.2.capitalized }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = plain
        let ranges = tokenizer.tokens(for: plain.startIndex ..< plain.endIndex)
        var sentences: [(text: String, times: [Time])] = []
        for (index, range) in ranges.enumerated() {
            let start = index == 0 ? 0 : plain.distance(from: plain.startIndex, to: range.lowerBound)
            let end = index == ranges.count - 1 ? Int.max : plain.distance(from: plain.startIndex, to: range.upperBound)
            let text = plain[range].trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            sentences.append((text, times.filter { $0.offset >= start && $0.offset < end }.map(\.time)))
        }
        return (sentences, sentences.isEmpty ? times.map(\.time) : [], unreadable, mark != nil)
    }

    /// The times in a bracket: "00:47", "00:47, 01:12", "00:47-00:52", or
    /// "2 00:47" with the number of a meeting.
    private static func times(in bracket: Substring) -> [Time] {
        var meeting: Int?
        var times: [Time] = []
        for word in bracket.replacing(/\s*:\s*/, with: ":").split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != ":" }) {
            if let number = Int(word) {
                meeting = number
            } else if let seconds = seconds(String(word)) {
                times.append(Time(meeting: meeting, seconds: seconds))
            }
        }
        return times
    }

    /// The seconds of "m:ss", "mm:ss", "mmm:ss" or "h:mm:ss"; nil for
    /// anything else.
    static func seconds(_ clock: String) -> Int? {
        let parts = clock.split(separator: ":", omittingEmptySubsequences: false)
        guard (2 ... 3).contains(parts.count), parts[0].count <= 3, parts.dropFirst().allSatisfy({ $0.count == 2 }) else {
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
    /// Apple's model starts sentences with these words of the prompt as the
    /// prompt writes them, and the tokenizer finds no sentence that starts in
    /// lower case.
    private static let lowercaseStart = /(^\s*|[.!?]\s+)(you|they|this)\b/
    private static let listMark = /(?:[-*•]|\d+[.)])\s+/
}

/// Which text a question is about: it shares a term with the question or its
/// search words that does not only frame the question.
struct MeetingAnswerRelevance {
    /// Words that frame or negate a question, such as "What did we decide
    /// about X?", and tell nothing about what it asks. English only.
    static let frameWords: Set<String> = ["decide", "decision", "agree", "say", "discuss", "talk", "plan", "next", "step", "think", "want", "not"]
    /// A term in more than this share of the lines of many meetings is too
    /// common to show that a line is about the question.
    static let share = 0.05
    /// They name no subject: "What did we decide in this meeting?"
    private static let meetingWords: Set<String> = ["meeting", "call"]

    private let wanted: Set<String>
    /// The question names no subject.
    private let isBroad: Bool

    init(question: String, searchWords: String, tagger: NLTagger) {
        let frame = NLLanguageRecognizer.dominantLanguage(for: question) == .english ? Self.frameWords : []
        let own = MeetingTerms.terms(in: question, tagger: tagger, keepsAuxiliaries: false).subtracting(frame)
        wanted = own.union(MeetingTerms.terms(in: searchWords, tagger: tagger, keepsAuxiliaries: false).subtracting(frame))
        isBroad = own.isSubset(of: Self.meetingWords)
    }

    /// A fact of the meeting with these terms is about the question.
    func isShared(by terms: Set<String>) -> Bool {
        isBroad || !wanted.subtracting(Self.meetingWords).isDisjoint(with: terms)
    }

    /// The lines that share a term that few lines hold. `counts`: of every
    /// meeting that an Ask your meetings reads from.
    func lines(of terms: MeetingTerms, counts: some MeetingTermCounts) -> [Int] {
        let limit = max(2, Int((Self.share * Double(counts.lineCount)).rounded(.down)))
        return terms.lines.indices.filter { index in
            terms.lines[index].contains { wanted.contains($0) && counts.count(of: $0) <= limit }
        }
    }
}

/// The sentences of a reply that the answer shows.
struct MeetingAnswerResult: Sendable {
    enum Outcome: Equatable, Sendable {
        /// A time of the reply led to a line; `moved` when the line's time
        /// is not that time.
        case cited(MeetingAnswer.Cite, moved: Bool)
        /// The words found the line: no time of the reply led to one that
        /// shares them.
        case placedByWords(MeetingAnswer.Cite)
        /// Or from `MeetingAskFacts`.
        case fromNotes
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
            case .fromNotes, .noLine:
                return nil
            }
        }
    }

    /// Empty when the source lacks the answer.
    let sentences: [Sentence]
    let unreadableTimes: Int

    var answer: MeetingAnswer {
        MeetingAnswer(sentences: sentences.map { MeetingAnswer.Sentence(text: $0.text, cite: $0.cite, start: $0.start) })
    }
}

extension MeetingAnswerResult {
    /// `outcome`: of each sentence and its position, nil when the answer
    /// leaves the sentence out. The first sentence that stays on a line of
    /// the reply starts that line.
    init(_ reply: MeetingReply, outcome: (Int, MeetingReply.Sentence) -> Outcome?) {
        var sentences: [Sentence] = []
        var start = MeetingAnswer.Sentence.Start.line
        for (index, sentence) in reply.sentences.enumerated() {
            if sentence.start != .sameLine {
                start = sentence.start
            }
            guard let outcome = outcome(index, sentence) else { continue }
            sentences.append(Sentence(text: sentence.text, outcome: outcome, start: start))
            start = .sameLine
        }
        self.init(sentences: sentences, unreadableTimes: reply.unreadableTimes)
    }
}

/// Finds the transcript line behind each sentence of a reply about one
/// meeting, so the app never shows a time that the model made up. A sentence
/// with no such line shows with no time: the model alone decides if the
/// meeting answers the question, with the phrase
/// `MeetingAnswerPrompt.notSaid`.
struct MeetingAnswerCheck {
    private let lines: [MeetingAskLine]
    private let read: [Int]
    private let question: String
    private let transcript: MeetingTerms
    private let notes: MeetingTerms
    private let facts: MeetingTerms
    private let relevance: MeetingAnswerRelevance
    private let tagger = MeetingTerms.tagger()

    /// `read`: the transcript lines that the model read. `searchWords`: ""
    /// when the Ask did not need them.
    init(_ input: MeetingAskInput, read: [Int], question: String, searchWords: String) {
        lines = input.lines
        self.read = read
        self.question = question
        transcript = MeetingTerms(lines: input.lines.map(\.text))
        notes = MeetingTerms(lines: input.notes)
        facts = MeetingTerms(lines: [input.facts.text])
        relevance = MeetingAnswerRelevance(question: question, searchWords: searchWords, tagger: tagger)
    }

    func result(of reply: String) throws -> MeetingAnswerResult {
        let reply = try MeetingReply(reply)
        // With the question: "Marta." alone reads as Catalan.
        let replyLanguage = NLLanguageRecognizer.dominantLanguage(for: ([question] + reply.sentences.map(\.text)).joined(separator: "\n"))
        let sources = reply.sentences.map { Self.isNotSaid($0.text) ? nil : source(of: $0, replyLanguage: replyLanguage) }
        // Some models write the phrase before a good answer, and some write
        // it before facts beside the question.
        let isAnswered = sources.compactMap { $0 }.contains { $0.isSupported && relevance.isShared(by: $0.terms) }
        let isRefusal = Self.isNotSaid(reply.sentences[0].text) && !isAnswered
        return MeetingAnswerResult(reply) { index, _ in isRefusal ? nil : sources[index]?.outcome }
    }

    /// The phrase of the prompt, also as a small model varies it. It must be
    /// the whole sentence: "The meeting does not say who tests it, but Tom
    /// builds it." holds a fact.
    private static func isNotSaid(_ sentence: String) -> Bool {
        [MeetingAnswerPrompt.notSaid, "The meeting does not say.", "The meeting did not say.", "The transcript does not say."].contains { MeetingReply.says($0, sentence) }
    }

    /// Of a line, or of all the talk when the line is too short to tell it.
    private func language(at line: Int) -> NLLanguage? {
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
    }

    private func source(of sentence: MeetingReply.Sentence, replyLanguage: NLLanguage?) -> Source {
        let terms = MeetingTerms.terms(in: sentence.text, tagger: tagger)
        let named = sentence.times.map { time in read.filter { lines[$0].seconds == time.seconds } }
        if let line = named.lazy.compactMap({ transcript.best(for: terms, in: $0)?.index }).first {
            return Source(terms: terms, outcome: .cited(MeetingAnswer.Cite(lines[line]), moved: false), isSupported: true)
        }
        // "You have to do the following:" holds no fact.
        guard !sentence.text.hasSuffix(":") else { return Source(terms: terms, outcome: .noLine, isSupported: false) }
        let note = notes.best(for: terms, in: notes.lines.indices)?.share ?? 0
        let fact = facts.best(for: terms, in: facts.lines.indices)?.share ?? 0
        // Without the auxiliary verbs: "Where is the release?" is not the
        // line of "The release is planned for Tuesday."
        let content = MeetingTerms.terms(in: sentence.text, tagger: tagger, keepsAuxiliaries: false)
        let line = transcript.best(for: terms, in: read.filter { content.intersection(transcript.lines[$0]).count >= min(2, content.count) })
        // A small model often cites the "Yes." after the line.
        if let line, line.share >= max(note, fact) {
            return Source(terms: terms, outcome: .placedByWords(MeetingAnswer.Cite(lines[line.index])), isSupported: true)
        }
        // It writes a time after a fact of the notes too, and the first
        // line's time after a fact about the meeting itself. An English
        // sentence shares no words with its Hindi line, so there the time
        // tells the line.
        if let cited = named.lazy.compactMap(\.first).first, note == 0 || language(at: cited) != replyLanguage, fact <= note || cited > 0 {
            return Source(terms: terms, outcome: .cited(MeetingAnswer.Cite(lines[cited]), moved: false), isSupported: line != nil || note > 0)
        }
        let isSupported = note > 0 || fact > 0
        return Source(terms: terms, outcome: isSupported ? .fromNotes : .noLine, isSupported: isSupported)
    }
}
