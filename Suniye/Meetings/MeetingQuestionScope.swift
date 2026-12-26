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
    /// without its date words, come first, then the meetings in the time of `dates`, then the others;
    /// newest first in each.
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
        let asked = MeetingTerms.terms(in: dates?.removed(from: question) ?? question, tagger: tagger)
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
    /// only a question about the past or a report: "What do I have to do
    /// this week?" can ask for work that a meeting of last week set.
    static func limits(_ question: String, to dates: MeetingDateWords, tagger: NLTagger) -> Bool {
        let rest = dates.removed(from: question)
        guard namesNoSubject(rest, tagger: tagger) else { return false }
        return !dates.holdsNow || !Set(MeetingLibraryMeeting.nameWords(in: rest)).isDisjoint(with: pastWords)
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
        "did", "was", "were", "happened", "decided", "agreed", "discussed", "talked", "said", "covered", "came", "met", "missed",
        "summary", "summarize", "recap", "overview", "highlights",
    ]

    /// Words that ask for a report of the meetings, not about a subject.
    private static let reportWords: Set<String> = ["summary", "summarize", "recap", "update", "happen", "give", "tell", "overview", "highlight", "cover"]
}

/// The time that the date words of a question name: "today", "yesterday",
/// "this week", "last week", "this month", "last month". English only.
struct MeetingDateWords {
    let interval: DateInterval
    /// The date words of the question, lowercased.
    let phrase: String
    /// "today", "this week" or "this month".
    let holdsNow: Bool

    /// The time of the first date words of the list that the question holds.
    init?(in question: String, now: Date, calendar: Calendar) {
        guard let (range, component, back) = Self.phrases.lazy.compactMap({ phrase in
            question.range(of: Self.pattern(phrase.words), options: [.regularExpression, .caseInsensitive]).map { ($0, phrase.component, phrase.back) }
        }).first,
            let date = calendar.date(byAdding: component, value: -back, to: now),
            let interval = calendar.dateInterval(of: component, for: date)
        else { return nil }
        self.interval = interval
        phrase = question[range].lowercased()
        holdsNow = back == 0
    }

    /// The time holds `date`: it starts in the time, not at its end.
    func holds(_ date: Date) -> Bool {
        interval.start <= date && date < interval.end
    }

    /// `text` without any date words: they set the time, and a line that
    /// only shares them is no match.
    func removed(from text: String) -> String {
        Self.phrases.reduce(text) { $0.replacingOccurrences(of: Self.pattern($1.words), with: " ", options: [.regularExpression, .caseInsensitive]) }
    }

    private static func pattern(_ words: String) -> String {
        "\\b\(words)\\b"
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
