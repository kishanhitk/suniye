import Foundation
import NaturalLanguage

/// A question of Ask your meetings for the meetings in which a subject came
/// up: "When did we talk about the wedding catering?", "In which meeting did
/// we talk about parking?", "when did we last discuss the kitchen leak". The
/// search index, the titles and the saved summaries answer it with the title
/// and the day of each meeting, and no model runs. A question with a time, or
/// with "and" or "or" in its subject, is not one. English only.
///
/// "the budget last" and "the budget again" are no subjects: "last" at the
/// end asks for the newest rows, and "again", "before" or "first" at the end
/// asks for one meeting that the rows cannot tell. "the latest design" is no
/// subject either: `MeetingQuestionScope` reads it as the newest meeting.
/// A part of a day, as "parking this morning", is a time that the list does
/// not read. The index keeps no word of one letter, so "Project X" would
/// find "Project Y": a subject with one is none, but for the article "a" at
/// its start.
struct MeetingTopicMeetings {
    /// The subject as the question writes it: "the wedding catering".
    let topic: String
    /// "last", "most recently", "recently", "the last time": the newest rows
    /// first.
    let newestFirst: Bool

    static let shownRows = 5

    init?(in question: String, now: Date, calendar: Calendar) {
        guard question.count <= 200 else { return nil }
        var text = question.replacing(/\s+/, with: " ").replacing("’", with: "'")
            .replacing(/[?.!\s]+$/, with: "").trimmingCharacters(in: .whitespaces)
        guard (try? Self.unclearEnd.firstMatch(in: text)) == nil else { return nil }
        let endsInLast = (try? Self.lastEnd.firstMatch(in: text)) != nil
        text = text.replacing(Self.lastEnd, with: "")
        guard let form = Self.read(text) else { return nil }
        let words = MeetingTerms.words(in: form.topic)
        guard (1 ... 8).contains(words.count), Self.frameWords.isDisjoint(with: words),
              (try? Self.partOfDay.firstMatch(in: form.topic)) == nil,
              (try? Self.oneLetter.firstMatch(in: form.topic.replacing(Self.apostrophe) { "\($0.output.1)\($0.output.2)" })) == nil,
              case .none = MeetingQuestionTime.find(in: form.topic, now: now, calendar: calendar),
              MeetingDateWords.found(in: form.topic).isEmpty else { return nil }
        // "When was parking first discussed?" asks for one meeting.
        guard (try? Self.unclearEnd.firstMatch(in: form.topic)) == nil,
              !Self.holdsClause(form.topic, in: text, orVerb: text.firstMatch(of: #/(?i)^what (?:day|date) /#) != nil) else { return nil }
        topic = form.topic
        newestFirst = form.newestFirst || endsInLast
    }

    private static let lastEnd = try! Regex(#" (?:(?:for )?(?:the )?last(?: time)?|most recently|recently|lately)$"#).ignoresCase()
    private static let unclearEnd = try! Regex(#" (?:(?:for )?(?:the )?first(?: time)?|again|before|earlier|previously)$"#).ignoresCase()
    private static let partOfDay = try! Regex(#"\b(?:tonight|(?:this|last|yesterday|in the) (?:morning|afternoon|evening|night))\b"#).ignoresCase()
    /// A word of one letter, but for "a" before a word at the start. "series
    /// a funding" is no "series funding". It reads "Priya's" and "don't" as
    /// one word, and "'X'" and "X's" as "X".
    private static let oneLetter = try! Regex(#"(?:^(?!a \p{L})|[^\p{L}\p{N}])\p{L}(?![\p{L}\p{N}])"#)
    private static let apostrophe = /(\p{L}{2,})'(\p{L})/
    /// Words that make the subject two subjects or the newest meeting, and
    /// words that the index does not keep and that change it: "not urgent" is
    /// no "urgent", and "my laptop" is no "a laptop".
    private static let frameWords: Set<String> = ["and", "or", "last", "latest", "newest", "previous", "recent", "recently", "not", "no", "my", "your", "his", "her", "our", "their"]

    /// `topic` in `question` holds a preposition other than "of" or ends in
    /// one: the index keeps none, so "leave with pay" can find "leave without
    /// pay", and "What date did we discuss for the launch?" asks for the date
    /// of the launch. With `orVerb`, a verb counts too: "What date did we
    /// mention the launch would happen?" asks for that date, "What day did we
    /// discuss the test phones?" for a meeting. The tagger reads the question
    /// with its question mark: without it, "timeout" in "the webhook
    /// timeout" is a preposition.
    private static func holdsClause(_ topic: String, in question: String, orVerb: Bool) -> Bool {
        let sentence = question + "?"
        guard let range = sentence.range(of: topic) else { return true }
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = sentence
        var words: [(word: Substring, tag: NLTag?)] = []
        tagger.enumerateTags(in: range, unit: .word, scheme: .lexicalClass, options: [.omitPunctuation, .omitWhitespace]) { tag, word in
            words.append((sentence[word], tag))
            return true
        }
        return words.last?.tag == .preposition || words.contains { $0.tag == .preposition && $0.word.lowercased() != "of" || orVerb && $0.tag == .verb }
    }

    /// The subject of the first form that `text` matches, and if the form
    /// asks for the newest meeting.
    private static func read(_ text: String) -> (topic: String, newestFirst: Bool)? {
        for (form, isLast) in forms {
            guard let match = try? form.wholeMatch(in: text), let topic = match.output["topic"]?.substring else { continue }
            return (String(topic), isLast || match.output["last"]?.substring != nil)
        }
        return nil
    }

    /// The forms, and if each one asks for the newest meeting.
    private static let forms: [(Regex<AnyRegexOutput>, Bool)] = [
        (#"when did (?:we|i) (?<last>last |most recently )?(?:talk|speak|chat) about (?<topic>.+)"#, false),
        (#"when did (?:we|i) (?<last>last |most recently )?(?:discuss|cover|mention|bring up|go over|go through) (?<topic>.+)"#, false),
        (#"when was (?<topic>.+?) (?<last>last )?(?:discussed|mentioned|covered|talked about|brought up)"#, false),
        (#"when was the (?:last|latest|most recent) time (?:we|i) (?:discussed|talked about|mentioned|covered|went over) (?<topic>.+)"#, true),
        (#"what (?:day|date) did (?:we|i) (?:talk about|discuss|cover|mention|go over) (?<topic>.+)"#, false),
        (#"(?:in )?(?:which|what) (?:meeting|call) (?:was about|covered|discussed|mentioned|talked about) (?<topic>.+)"#, false),
        (#"(?:in )?(?:which|what) (?:meeting|call) did (?:we|i) (?:talk about|discuss|cover|mention|go over) (?<topic>.+?)(?: in)?"#, false),
    ].map { pattern, isLast in (try! Regex(pattern).ignoresCase(), isLast) }

    /// The meetings of `meetings` that hold the subject, under a heading, with
    /// the title and the day of each: no model runs. A row opens the summary
    /// of its meeting, or the transcript at the line with the most subject
    /// words when the meeting has no summary. Nil when no meeting holds the
    /// words together: a model can find other words for the subject. The
    /// result reads all `meetings`, so a change of any transcript clears the
    /// answer.
    @concurrent
    func list(of meetings: [MeetingLibraryMeeting], question: String, index: MeetingIndex, after indexWrite: Int, store: MeetingStore, calendar: Calendar) async throws -> MeetingLibraryResult? {
        await index.wait(through: indexWrite)
        try Task.checkCancellation()
        let tagger = MeetingTerms.tagger()
        let scope = MeetingQuestionScope(question: topic, meetings: meetings, dates: nil, tagger: tagger)
        guard let subject = scope.subject(named: topic, in: question, tagger: tagger) else { return nil }
        let ids = Set(scope.all.map(\.id))
        let lines = try await index.lineCounts(of: subject.words, in: ids)
        let best = try await index.bestLines(holding: subject.words, in: ids)
        var summaries: [UUID: String] = [:]
        for meeting in scope.all {
            let summary: String?
            do {
                summary = try await store.savedSummary(of: meeting.id)
            } catch {
                AppLogger.shared.log(.error, "meeting topic list skips an unreadable summary: \(error.localizedDescription)")
                summary = nil
            }
            try Task.checkCancellation()
            let text = summary.map { MarkdownPlainText.lines(of: $0, headings: false).joined(separator: "\n") }
            if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                summaries[meeting.id] = text
            }
        }
        let rows = scope.meetings(holding: subject, lines: lines, best: best.mapValues(\.terms), summaries: summaries, newestFirst: newestFirst, tagger: tagger)
        guard !rows.isEmpty else { return nil }
        let line = { (text: String) in MeetingAnswerResult.Sentence(text: text, outcome: .noLine, start: .line) }
        var sentences = [line(newestFirst ? "Meetings that mention \(topic), newest first:" : "Meetings that mention \(topic):")]
        if rows.count > Self.shownRows {
            sentences.append(line("Shows \(Self.shownRows) of \(rows.count) meetings."))
        }
        var spoken: [UUID: String] = [:]
        for meeting in rows.prefix(Self.shownRows) {
            let text = "\(meeting.title), \(MeetingLibraryPrompt.day(meeting.startedAt, calendar: calendar))"
            if summaries[meeting.id] != nil {
                sentences.append(MeetingAnswerResult.Sentence(text: text, outcome: .summary(meeting.id), start: .meetingRow))
            } else if let found = best[meeting.id]?.line {
                let cited = MeetingAskLine(
                    meetingID: found.meetingID,
                    id: found.segmentID,
                    track: found.track,
                    audioStart: found.audioStart,
                    seconds: found.seconds,
                    speaker: meeting.speakerLabels?.label(track: found.track, speaker: found.speaker),
                    text: found.text
                )
                spoken[cited.id] = cited.spoken
                sentences.append(MeetingAnswerResult.Sentence(text: text, outcome: .cited(MeetingAnswer.Cite(cited), moved: false), start: .meetingRow))
            } else {
                sentences.append(MeetingAnswerResult.Sentence(text: text, outcome: .noLine, start: .meetingRow))
            }
        }
        return MeetingLibraryResult(result: MeetingAnswerResult(sentences: sentences, unreadableTimes: 0), numbered: meetings.map(\.id), lines: spoken)
    }
}
