import Foundation

/// The one time of a question of Ask your meetings: "last week", "since
/// Monday", "in January", "the last 30 days". Each reader of a question
/// removes the words that tie the time to it in its own way. English only.
struct MeetingQuestionTime {
    /// What stands for the time in `masked` of `found`.
    static let mark = "<time>"

    enum Found {
        /// The question names no time. `text`: the question.
        case none(text: String)
        /// `masked`: the question with `mark` in place of the time.
        case one(masked: String, time: MeetingQuestionTime)
        /// The question names more than one time, or a time that is not clear.
        case unclear
    }

    /// The first moments of the first and of the last day.
    let days: ClosedRange<Date>
    /// The words of the time: "last week", "January", "the last 30 days".
    let words: String
    /// The words of a time that `MeetingDateWords` knows, with no "since".
    let dateWords: String?
    /// "since" ties the time to the question: "since last week" runs to today.
    let isSince: Bool
    /// Two times that make one, as "last week and this week".
    let isJoined: Bool
    /// The words name the last day too: "1 to 7 January".
    let hasEnd: Bool
    let kind: MeetingTime.Kind?

    static func find(in question: String, now: Date, calendar: Calendar) -> Found {
        // `MeetingDateWords` takes no "since".
        let isSince = question.contains(sinceWords)
        let text = question.replacing(sinceWords, with: "in ")
        let times = MeetingTime.all(in: text, now: now, calendar: calendar)
        let words = MeetingDateWords(in: text, now: now, calendar: calendar)
        if times.isEmpty, words == nil {
            return .none(text: text)
        }
        if let words, times.isEmpty, let range = text.range(of: words.pattern, options: [.regularExpression, .caseInsensitive]) {
            let last = calendar.date(byAdding: .second, value: -1, to: words.interval.end) ?? words.interval.end
            let time = MeetingQuestionTime(
                days: calendar.startOfDay(for: words.interval.start) ... calendar.startOfDay(for: last),
                words: words.phrase,
                dateWords: isSince ? nil : words.phrase,
                isSince: isSince,
                isJoined: words.isJoined,
                hasEnd: false,
                kind: nil
            )
            return .one(masked: text.replacingCharacters(in: range, with: mark), time: time)
        }
        guard words == nil, times.count == 1, let days = times[0].days, times[0].isNearest else { return .unclear }
        let time = MeetingQuestionTime(days: days, words: String(text[times[0].range]), dateWords: nil, isSince: false, isJoined: false, hasEnd: times[0].hasEnd, kind: times[0].kind)
        return .one(masked: text.replacingCharacters(in: times[0].range, with: mark), time: time)
    }

    /// The time can be another thing in `masked`: "the Monday meetings" can
    /// be a weekly meeting, and "Jan's decisions" and "Action items from Jan"
    /// can name a person. `relation`: the word before the time.
    func isUnclear(in masked: String, relation: String?) -> Bool {
        if kind == .weekday, masked.contains(/(?i)<time> (?:meetings|calls)\b/) { return true }
        return kind == .name && (!["in", "during", "since"].contains(relation ?? "") || masked.contains("\(Self.mark)'"))
    }

    /// The days from the first day of the time to its last day or today,
    /// the one that comes first; to today after "since". Nil when the time
    /// has not begun.
    func interval(relation: String?, now: Date, calendar: Calendar) -> DateInterval? {
        let today = calendar.startOfDay(for: now)
        guard days.lowerBound <= today else { return nil }
        let last = relation == "since" ? today : min(days.upperBound, today)
        guard let end = calendar.dateInterval(of: .day, for: last)?.end else { return nil }
        return DateInterval(start: days.lowerBound, end: end)
    }

    private static let sinceWords = #/(?i)\bsince (?=(?:yesterday|last week|last month)\b)/#
}
