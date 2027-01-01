import Foundation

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
              case .none = MeetingQuestionTime.find(in: form.topic, now: now, calendar: calendar),
              MeetingDateWords.found(in: form.topic).isEmpty else { return nil }
        topic = form.topic
        newestFirst = form.newestFirst || endsInLast
    }

    private static let lastEnd = try! Regex(#" (?:(?:for )?(?:the )?last(?: time)?|most recently|recently|lately)$"#).ignoresCase()
    private static let unclearEnd = try! Regex(#" (?:(?:for )?(?:the )?first(?: time)?|again|before|earlier|previously)$"#).ignoresCase()
    /// Words that make the subject two subjects, or the newest meeting.
    private static let frameWords: Set<String> = ["and", "or", "last", "latest", "newest", "previous", "recent", "recently"]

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
    /// words when the meeting has no summary. Nil when no meeting holds each
    /// word: a model can find other words for the subject. The result reads
    /// all `meetings`, so a change of any transcript clears the answer.
    @concurrent
    func list(of meetings: [MeetingLibraryMeeting], question: String, index: MeetingIndex, after indexWrite: Int, store: MeetingStore, calendar: Calendar) async throws -> MeetingLibraryResult? {
        await index.wait(through: indexWrite)
        try Task.checkCancellation()
        let tagger = MeetingTerms.tagger()
        let scope = MeetingQuestionScope(question: topic, meetings: meetings, dates: nil, tagger: tagger)
        guard let subject = scope.subject(named: topic, in: question, tagger: tagger) else { return nil }
        let ids = Set(scope.all.map(\.id))
        let lines = try await index.lineCounts(of: subject.words, in: ids)
        let best = try await index.bestLines(holding: subject.words, names: subject.names, in: ids)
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
            let text = summary?.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("#") }.joined(separator: "\n")
            if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                summaries[meeting.id] = text
            }
        }
        let rows = scope.meetings(holding: subject, lines: lines, best: best.mapValues(\.terms), summaries: summaries, newestFirst: newestFirst)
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
                sentences.append(MeetingAnswerResult.Sentence(text: text, outcome: .summary(meeting.id), start: .line))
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
                sentences.append(MeetingAnswerResult.Sentence(text: text, outcome: .cited(MeetingAnswer.Cite(cited), moved: false), start: .line))
            } else {
                sentences.append(line(text))
            }
        }
        return MeetingLibraryResult(result: MeetingAnswerResult(sentences: sentences, unreadableTimes: 0), numbered: meetings.map(\.id), lines: spoken)
    }
}
