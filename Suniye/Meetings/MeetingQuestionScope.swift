import Foundation
import NaturalLanguage

/// The meetings that a question of Ask your meetings is about, in the order
/// that the prompt reads them.
struct MeetingQuestionScope {
    let meetings: [MeetingLibraryMeeting]
    /// `meetings` before the filter by the people and companies that the
    /// question names, in the same order; nil when it names none.
    let unnamed: [MeetingLibraryMeeting]?

    /// `meetings`, only those with a start in the time of `dates` when the
    /// time limits them; then those with an attendee whose first or last
    /// name the question holds, or a company whose words it holds, when
    /// there is one.
    /// The meetings whose title terms are at least half in the question,
    /// without its date words, come first, then the meetings in the time of
    /// `dates`, then the others; newest first in each.
    init(question: String, meetings: [MeetingLibraryMeeting], dates: MeetingDateWords?, tagger: NLTagger) {
        var scope = meetings.sorted { $0.startedAt > $1.startedAt }
        if let dates, Self.limits(question, to: dates, tagger: tagger) {
            scope = scope.filter { dates.holds($0.startedAt) }
        }
        let words = Set(MeetingLibraryMeeting.nameWords(in: question)).subtracting(MeetingTerms.nonNameWords(in: question, tagger: tagger))
        let named = scope.filter { meeting in
            meeting.attendees.contains { name in
                let parts = MeetingLibraryMeeting.nameWords(in: name)
                return [parts.first, parts.last].compactMap { $0 }.contains(where: words.contains)
            } || meeting.companies.contains { company in
                let parts = MeetingLibraryMeeting.nameWords(in: company)
                return !parts.isEmpty && words.isSuperset(of: parts)
            }
        }
        let asked = MeetingTerms.terms(in: MeetingDateWords.removed(from: question), tagger: tagger)
        let order = { (scope: [MeetingLibraryMeeting]) -> [MeetingLibraryMeeting] in
            let titled = scope.filter { meeting in
                let title = MeetingTerms.terms(in: meeting.title, tagger: tagger)
                return !title.isEmpty && title.intersection(asked).count * 2 >= title.count
            }
            let titledIDs = Set(titled.map(\.id))
            let inTime = { (meeting: MeetingLibraryMeeting) in dates?.holds(meeting.startedAt) ?? false }
            let rest = scope.filter { !titledIDs.contains($0.id) }
            return titled.filter(inTime) + titled.filter { !inTime($0) } + rest.filter(inTime) + rest.filter { !inTime($0) }
        }
        self.meetings = order(named.isEmpty ? scope : named)
        unnamed = named.isEmpty ? nil : order(scope)
    }

    /// The time words keep only the meetings of their time when the question
    /// names no subject, as "What did we decide last week?" and "Give me a
    /// summary of last week." do. "What was the churn last month?" can have
    /// its answer in a meeting of this month. A time that holds now limits
    /// only a question about the past, a report, or the tasks "from" it.
    static func limits(_ question: String, to dates: MeetingDateWords, tagger: NLTagger) -> Bool {
        let rest = MeetingDateWords.removed(from: question)
        guard namesNoSubject(rest, tagger: tagger), !asksForWork(question, by: dates), !asksForState(question, of: dates),
              !question.holds("\\b(?:on\\s+leave|who\\s+left)\\b") else { return false }
        if !dates.holdsNow || question.holds("\\bfrom\\s+" + dates.pattern) { return true }
        let words = Set(MeetingLibraryMeeting.nameWords(in: rest))
        // "Key decisions this week", but not "Which decisions are open today?".
        let listsPoints = !words.isDisjoint(with: ["decisions", "topics", "points"]) && words.isDisjoint(with: ["is", "are"])
        return listsPoints || !words.isDisjoint(with: pastWords)
    }

    /// The question asks for work that is due in a time that holds now, which
    /// a meeting of another day can have set: "What do I have to do today?"
    private static func asksForWork(_ question: String, by dates: MeetingDateWords) -> Bool {
        // "To finish", but not "to us" or "to this week"; "would", but not
        // "would you"; "for today", but not "a summary for today".
        dates.holdsNow && question.holds(
            "\\bto\\s+(?!(?:me|us|you|him|her|them)\\b|\(dates.pattern))|\\b(?:must|should|(?:will|would|can|could)(?!\\s+you)|do\\s+(?:i|we|they))\\b|['’](?:ll|d)\\b"
                + "|(?<!\\b(?:summary|recap|overview|highlights|takeaways|tl;?dr))\\s+for\\s+\(dates.pattern)"
        )
    }

    /// The question asks what became of the work of a time, which a later
    /// meeting can tell: "Is anything still open from last week?", "Which
    /// tasks from last week are open?", or more words around "last week's
    /// tasks" or "the questions from yesterday" than a request to list them
    /// has.
    private static func asksForState(_ question: String, of dates: MeetingDateWords) -> Bool {
        let work = "(?:\\w+\\s+){0,4}(?:items?|tasks?|todos?|questions?|blockers?|risks?|ideas?|decisions?)"
        let named = "(?:\(dates.pattern)['’]s\\s+\(work)|the\\s+\(work)\\s+from\\s+\(dates.pattern)(?:['’]s\\s+(?:meetings?|calls?))?)\\b"
        let list = "^\\W*(?:(?:please|can|could|you|what|which|are|were|was|is|what['’]?s|list|show|give|tell|write|down|about|me|us|the|a|all|of|summary|summari[sz]e|recap)\\s+)*\(named)\\W*(?:please\\W*)?$"
        let isNow = "(?:\\b(?:is|are)(?:n['’]t)?|\\bwhat['’]?s)\\s+(?:open|unresolved|left|[^.?!]{0,80}\\bdone)"
        return question.holds("\\b(?:still|yet|\(isNow))\\b") || (question.holds(named) && !question.holds(list))
    }

    /// `question`, with no time words, holds only words that frame it or ask
    /// for a report of the meetings. English only.
    static func namesNoSubject(_ question: String, tagger: NLTagger) -> Bool {
        MeetingTerms.terms(in: question, tagger: tagger, keepsAuxiliaries: false)
            .subtracting(MeetingAnswerRelevance.frameWords)
            .subtracting(reportWords)
            .isSubset(of: ["meeting", "call"])
    }

    /// Words that ask about the past or for a report.
    private static let pastWords: Set<String> = [
        "did", "was", "were", "happened", "decided", "agreed", "discussed", "talked", "said", "covered", "came", "met", "missed", "made", "got", "raised", "changed",
        "summary", "summarize", "summarise", "recap", "overview", "highlights", "takeaways", "tldr", "tl", "brief",
    ]

    /// Words that ask for a report of the meetings, not about a subject.
    private static let reportWords: Set<String> = [
        "summary", "summarize", "summarise", "recap", "update", "happen", "give", "tell", "overview", "highlight", "cover",
        "miss", "catch", "tldr", "tl", "dr", "brief", "fill", "show", "list", "write", "get", "take", "make", "come", "leave", "change", "raise", "learn",
        "meet", "promise", "commit", "assign", "settle", "action", "item", "task", "todo", "question", "open", "still", "unresolved", "blocker", "risk", "idea",
        "point", "topic", "takeaway", "key", "main", "big", "important", "new", "anything", "everything", "many", "short", "please", "go", "over",
    ]
}

/// The time that the date words of a question name: "today", "yesterday",
/// "this week", "last week", "this month", "last month". English only.
struct MeetingDateWords {
    let interval: DateInterval
    /// The date words of the question, as in `phrases`.
    let phrase: String
    /// "today", "this week" or "this month".
    let holdsNow: Bool

    /// Nil when the question names two times, "yesterday and today", and for
    /// "since last week", "changed from yesterday", "as of today" and "the
    /// last week", which are other times.
    init?(in question: String, now: Date, calendar: Calendar) {
        let named = Self.phrases.filter { question.holds(Self.pattern($0.words)) }
        guard let time = named.first, named.count == 1,
              !question.holds("\\b(?:since|before|until|till|than|versus|vs\\.?|by|after|changed?\\s+from|up\\s+(?:to|through)|as\\s+of|the)\\s+" + Self.pattern(time.words)),
              let date = calendar.date(byAdding: time.component, value: -time.back, to: now),
              let interval = calendar.dateInterval(of: time.component, for: date)
        else { return nil }
        self.interval = interval
        phrase = time.words
        holdsNow = time.back == 0
    }

    /// Finds `phrase` in a question.
    var pattern: String { Self.pattern(phrase) }

    /// The time holds `date`: it starts in the time, not at its end.
    func holds(_ date: Date) -> Bool {
        interval.start <= date && date < interval.end
    }

    /// `text` without any date words: they set the time, and a line that
    /// only shares them is no match.
    static func removed(from text: String) -> String {
        phrases.reduce(text) { $0.replacingOccurrences(of: pattern($1.words), with: " ", options: [.regularExpression, .caseInsensitive]) }
    }

    private static func pattern(_ words: String) -> String {
        "\\b\(words.replacing(" ", with: "\\s+"))\\b"
    }

    private static let phrases: [(words: String, component: Calendar.Component, back: Int)] = [
        ("today", .day, 0),
        ("yesterday", .day, 1),
        ("this week", .weekOfYear, 0),
        ("last week", .weekOfYear, 1),
        ("this month", .month, 0),
        ("last month", .month, 1),
    ]
}

private extension String {
    /// `pattern` matches a part, in any case.
    func holds(_ pattern: String) -> Bool {
        range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
