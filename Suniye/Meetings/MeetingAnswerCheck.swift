import Foundation
import NaturalLanguage

/// The sentences of a model's reply and the times that it cites.
enum MeetingReply {
    /// A time of the reply, "[00:47]", or "[2 00:47]" for the line at
    /// 00:47 of meeting 2 of a prompt that numbers its meetings.
    struct Time: Equatable {
        let meeting: Int?
        let seconds: Int
    }

    struct Sentence: Equatable {
        let text: String
        /// The readable times of the sentence, in reply order.
        let times: [Time]
        /// The reply line that holds the sentence, counted from 0 over the
        /// lines with a sentence.
        let line: Int
        let start: MeetingAnswer.Sentence.Start
    }

    /// The sentences of the reply, line by line, without their times. A time
    /// belongs to the sentence that holds it or that it ends; a time at the
    /// start of a line, or on a line with no sentence, belongs to the next
    /// sentence.
    static func sentences(of reply: String) -> (sentences: [Sentence], unreadableTimes: Int) {
        var sentences: [Sentence] = []
        var unreadable = 0
        var carried: [Time] = []
        var lineNumber = 0
        for line in reply.components(separatedBy: .newlines) {
            let parsed = parse(line)
            unreadable += parsed.unreadable
            guard let first = parsed.sentences.first else {
                carried += parsed.loose
                continue
            }
            sentences.append(Sentence(text: first.text, times: carried + first.times, line: lineNumber, start: parsed.isItem ? .item : .line))
            sentences += parsed.sentences.dropFirst().map { Sentence(text: $0.text, times: $0.times, line: lineNumber, start: .sameLine) }
            carried = []
            lineNumber += 1
        }
        return (sentences, unreadable)
    }

    /// A sentence that says the source lacks the answer.
    static func isRefusal(_ text: String) -> Bool {
        text.lowercased().contains(refusal)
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
            if let seconds = seconds(String(match.output.2)) {
                times.append((plain.count, Time(meeting: match.output.1.flatMap { Int($0) }, seconds: seconds)))
            } else {
                unreadable += 1
            }
            rest = rest[match.range.upperBound...]
            if let next = rest.first, next.isLetter || next.isNumber, !plain.isEmpty {
                plain += " "
            }
        }
        plain += rest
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

    /// The seconds of "m:ss", "mm:ss" or "h:mm:ss"; nil for anything else.
    static func seconds(_ clock: String) -> Int? {
        let parts = clock.split(separator: ":", omittingEmptySubsequences: false)
        guard (2 ... 3).contains(parts.count), parts[0].count <= 2, parts.dropFirst().allSatisfy({ $0.count == 2 }) else {
            return nil
        }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == parts.count, numbers.dropFirst().allSatisfy({ $0 < 60 }) else {
            return nil
        }
        return numbers.reduce(0) { $0 * 60 + $1 }
    }

    /// A bracketed time, or a range of times whose start counts, with the
    /// space before it; a meeting number can come before the time.
    private static let marker = /\s*\[\s*(?:(\d+)\s+)?(\d+(?::\d+)+)\s*(?:[-–]\s*\d+(?::\d+)+\s*)?\]/
    private static let listMark = /(?:[-*•]|\d+[.)])\s+/
    private static let refusal = /\b(?:(?:transcript|meetings?|notes|conversation|text|it|they)\s+(?:does|do|did)(?: not|n't)(?: \w+ly)? (?:say|mention|contain|include|specify|state|have|tell|answer|indicate|provide)|i (?:cannot|can't|could not|couldn't|do not|don't) (?:find|answer|tell|determine|have|see|know)|no (?:information|mention|details?)|(?:is|are|was|were)(?: not|n't)(?: \w+ly)? (?:mentioned|discussed|stated|specified|said|given))\b/
}

/// Which lines a question is about: a line shares a term with the question
/// or its search words that few lines hold and that does not only frame the
/// question.
struct MeetingAnswerRelevance {
    /// Words that frame or negate a question, such as "What did we decide
    /// about X?", and tell nothing about what it asks. English only.
    static let frameWords: Set<String> = ["decide", "decision", "agree", "say", "discuss", "talk", "plan", "next", "step", "think", "want", "not"]
    /// A term in more than this share of the lines is too common to show
    /// that a line is about the question.
    static let share = 0.05

    private let wanted: Set<String>

    init(question: String, searchWords: String, tagger: NLTagger) {
        let wanted = MeetingTerms.terms(in: question, tagger: tagger, keepsAuxiliaries: false)
            .union(MeetingTerms.terms(in: searchWords, tagger: tagger, keepsAuxiliaries: false))
        self.wanted = NLLanguageRecognizer.dominantLanguage(for: question) == .english ? wanted.subtracting(Self.frameWords) : wanted
    }

    func lines(_ candidates: some Sequence<Int>, in terms: MeetingTerms) -> [Int] {
        lines(candidates, of: terms.lines, counts: terms)
    }

    /// `counts`: of the whole text; for Ask your meetings, of every meeting
    /// that it reads from.
    func lines(_ candidates: some Sequence<Int>, of lineTerms: [Set<String>], counts: some MeetingTermCounts) -> [Int] {
        let limit = max(2, Int((Self.share * Double(counts.lineCount)).rounded(.down)))
        return candidates.filter { index in
            lineTerms[index].contains { wanted.contains($0) && counts.count(of: $0) <= limit }
        }
    }
}

/// The checked sentences of a reply.
struct MeetingAnswerResult: Sendable {
    let sentences: [MeetingAnswerCheck.Sentence]
    /// Bracketed times of the reply that are not a time, such as [14:201].
    let unreadableTimes: Int

    var answer: MeetingAnswer {
        MeetingAnswer(sentences: sentences.compactMap(\.kept))
    }
}

/// Keeps the sentences of a reply that a line supports. A time of the reply
/// counts only when a kept line near it shares the sentence's words, so the
/// app never shows a time that the model made up.
struct MeetingAnswerCheck {
    /// A time of the reply cites a line at most this far from it.
    static let nearSeconds = 60

    enum Outcome: Equatable, Sendable {
        /// A time of the reply led to a line; `moved` when the line's time
        /// is not that time.
        case cited(MeetingAnswer.Cite, moved: Bool)
        /// No time of the reply led to a line, and the words found one.
        case placedByWords(MeetingAnswer.Cite)
        case fromNotes
        /// The first or last line of a recipe's reply with no fact in it,
        /// such as an email's greeting.
        case frame
        /// A sentence with no time that says the meeting lacks something.
        case refusal
        /// Only a line that the question is not about shares its words.
        case irrelevant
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
            case .frame:
                return "frame"
            case .refusal:
                return "refusal"
            case .irrelevant:
                return "irrelevant"
            case .noLine:
                return "no_line"
            }
        }
    }

    struct Sentence: Equatable, Sendable {
        let text: String
        let outcome: Outcome
        let start: MeetingAnswer.Sentence.Start

        /// Nil for a sentence that the answer leaves out.
        var kept: MeetingAnswer.Sentence? {
            switch outcome {
            case let .cited(cite, _), let .placedByWords(cite):
                return MeetingAnswer.Sentence(text: text, cite: cite, start: start)
            case .fromNotes, .frame:
                return MeetingAnswer.Sentence(text: text, cite: nil, start: start)
            case .refusal, .irrelevant, .noLine:
                return nil
            }
        }
    }

    let lines: [MeetingAskLine]
    /// The terms of every line of the transcript.
    let transcript: MeetingTerms
    /// The lines that the model read.
    let kept: [Int]
    /// The kept lines that the question is about.
    let candidates: [Int]
    let notes: MeetingTerms
    /// The note lines that the question is about.
    let noteCandidates: [Int]
    /// A recipe's reply keeps its first and last line when they hold no
    /// fact: an email's greeting and closing.
    var keepsFrame = false
    /// The meeting of each number of a prompt that numbers its meetings.
    /// Each time cites a line of its own meeting only: near the time, else by
    /// the words. A time with no number, or with a number that the prompt
    /// does not have, is no time, and a sentence whose times are all no time
    /// goes. Empty for one meeting: its times have no number.
    var meetings: [Int: UUID] = [:]

    func result(of reply: String) -> MeetingAnswerResult {
        let parsed = MeetingReply.sentences(of: reply)
        let tagger = MeetingTerms.tagger()
        let terms = parsed.sentences.map { MeetingTerms.terms(in: $0.text, tagger: tagger) }
        let frameLines = keepsFrame ? self.frameLines(of: parsed.sentences, terms: terms) : []
        var checked = zip(parsed.sentences, terms).map { check($0, terms: $1, frame: frameLines.contains($0.line)) }
        // The first kept sentence of a line starts the line, also when the
        // sentence before it on the line goes.
        var started: Set<Int> = []
        for index in checked.indices where checked[index].kept != nil {
            let line = parsed.sentences[index].line
            guard started.insert(line).inserted, checked[index].start == .sameLine,
                  let first = parsed.sentences.first(where: { $0.line == line }) else { continue }
            checked[index] = Sentence(text: checked[index].text, outcome: checked[index].outcome, start: first.start)
        }
        return MeetingAnswerResult(sentences: checked, unreadableTimes: parsed.unreadableTimes)
    }

    /// The first and the last line of a reply of more than one line, when
    /// no sentence on the line holds a term of the transcript or the notes.
    private func frameLines(of sentences: [MeetingReply.Sentence], terms: [Set<String>]) -> Set<Int> {
        guard let last = sentences.last?.line, last > 0 else { return [] }
        return Set([0, last].filter { line in
            !zip(sentences, terms).contains { sentence, terms in
                sentence.line == line && terms.contains { transcript.count(of: $0) > 0 || notes.count(of: $0) > 0 }
            }
        })
    }

    private func check(_ sentence: MeetingReply.Sentence, terms: Set<String>, frame: Bool) -> Sentence {
        func outcome(_ outcome: Outcome) -> Sentence {
            Sentence(text: sentence.text, outcome: outcome, start: sentence.start)
        }
        if meetings.isEmpty {
            for time in sentence.times {
                let near = candidates.filter { abs(lines[$0].seconds - time.seconds) <= Self.nearSeconds }
                if let best = transcript.best(for: terms, in: near) {
                    return outcome(.cited(cite(best.index), moved: lines[best.index].seconds != time.seconds))
                }
            }
        } else if !sentence.times.isEmpty {
            for time in sentence.times {
                guard let meeting = time.meeting.flatMap({ meetings[$0] }) else { continue }
                let own = candidates.filter { lines[$0].meetingID == meeting }
                if let best = transcript.best(for: terms, in: own.filter { abs(lines[$0].seconds - time.seconds) <= Self.nearSeconds }) {
                    return outcome(.cited(cite(best.index), moved: lines[best.index].seconds != time.seconds))
                }
                if let line = transcript.best(for: terms, in: own) {
                    return outcome(.placedByWords(cite(line.index)))
                }
            }
            return outcome(dropped(terms))
        }
        if sentence.times.isEmpty, MeetingReply.isRefusal(sentence.text) {
            return outcome(.refusal)
        }
        let line = transcript.best(for: terms, in: candidates)
        let note = notes.best(for: terms, in: noteCandidates)
        if let line, line.share >= note?.share ?? 0 {
            return outcome(.placedByWords(cite(line.index)))
        }
        if note != nil {
            return outcome(.fromNotes)
        }
        return outcome(frame ? .frame : dropped(terms))
    }

    /// Why a sentence with no line goes: a line that the question is not
    /// about shares its words, or none does.
    private func dropped(_ terms: Set<String>) -> Outcome {
        let anyLine = transcript.best(for: terms, in: kept) ?? notes.best(for: terms, in: notes.lines.indices)
        return anyLine == nil ? .noLine : .irrelevant
    }

    private func cite(_ index: Int) -> MeetingAnswer.Cite {
        MeetingAnswer.Cite(lines[index])
    }
}
