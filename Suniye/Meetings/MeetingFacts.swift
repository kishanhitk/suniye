import Foundation

/// A question of Ask your meetings about the meetings themselves: "How many
/// meetings did I have last week?", "how much time did i spend in meetings in
/// the last 30 days", "Which meetings did I have yesterday?", "Who did I meet
/// in January?". The titles, starts, lengths and invitations of the meetings
/// answer it, and no model runs. A question that names a person, a company,
/// a title or a kind of meeting, as "1:1s", is not one. English only.
struct MeetingFacts {
    enum Kind: Hashable {
        case count, list, time, longest, shortest, people
    }

    let kind: Kind
    /// Nil for a question with no time: all meetings answer it.
    let interval: DateInterval?
    /// "from last week", "since Monday", "from January"; nil with no time.
    let time: String?

    init?(in question: String, now: Date, calendar: Calendar) {
        guard question.count <= 200 else { return nil }
        let text = question.replacing(/\s+/, with: " ").replacing("’", with: "'").trimmingCharacters(in: .whitespaces)
            .correctingTypingErrors(toward: Self.longWords)
            .replacing(Self.short) { match in Self.long[match.output.lowercased()] ?? String(match.output) }
        let core: String
        switch MeetingQuestionTime.find(in: text, now: now, calendar: calendar) {
        case .unclear:
            return nil
        case let .none(text):
            core = text
            interval = nil
            time = nil
        case let .one(masked, found):
            guard !found.isJoined, let match = masked.firstMatch(of: Self.timePhrase) else { return nil }
            let relation = found.isSince ? "since" : match.output.relation.map { $0.lowercased() }
            let toNow = match.output.toNow.map { " " + $0.lowercased() } ?? ""
            let runsToToday = relation == "since" || !toNow.isEmpty
            // "since 1 until 7 January": two ends.
            // "the Monday call" can be a weekly call, as "the Monday calls".
            guard !(runsToToday && found.hasEnd), !found.isUnclear(in: masked, relation: relation),
                  found.kind != .weekday || masked.firstMatch(of: /(?i)<time> (?:meeting|call)\b/) == nil,
                  let interval = found.interval(relation: runsToToday ? "since" : relation, now: now, calendar: calendar) else { return nil }
            core = masked.replacingCharacters(in: match.range, with: " ")
            self.interval = interval
            time = (relation == "since" ? "since " : "from ") + found.words + toNow
        }
        guard let kind = Self.kind(of: core, hasTime: interval != nil) else { return nil }
        self.kind = kind
    }

    /// A meeting of the question started in its time.
    func holds(_ date: Date) -> Bool {
        interval.map { $0.start <= date && date < $0.end } ?? true
    }

    /// The kind when `core`, the question with no time, is all one form.
    private static func kind(of core: String, hasTime: Bool) -> Kind? {
        let core = core.lowercased()
            .replacing(/\s+/, with: " ")
            .trimmingCharacters(in: .whitespaces)
            .replacing(/[?!.\s]+$/, with: "")
            .replacing(/^(?:(?:hey|hi|ok|okay|so|please|pls|can you|could you)[, ]+)+/, with: "")
            .replacing(#/ (?:in total|in all|altogether|combined|overall)$/#, with: "")
        for (kind, form) in forms where core.wholeMatch(of: form) != nil {
            return kind
        }
        guard hasTime else { return nil }
        // "meetings yesterday" and "any calls on Friday" need their time.
        return core.wholeMatch(of: listWithTime) == nil ? nil : .list
    }

    /// "mtgs", "wk" and "howmany", as many people write them.
    private static let short = #/(?i)\b(?:mtgs?|wk|howmany)\b/#
    private static let long = ["mtg": "meeting", "mtgs": "meetings", "wk": "week", "howmany": "how many"]

    /// The typing errors that the reader corrects: "meetigns", "poeple".
    private static let longWords = (["meetings", "meeting", "people", "longest", "shortest"] + MeetingTime.months + MeetingTime.weekdays).filter { $0.count >= 6 }

    /// The time with the word that ties it to the question: "in the last 30
    /// days", "since Monday", "last week's", "this month so far". "so far",
    /// "until now" and "to date" run the time up to today. Not "by",
    /// "before", "after" or "until": the question then asks for another time.
    private static let timePhrase = #/(?i)(?:,\s*)?(?:\b(?<relation>in|from|during|on|at|over|since|for|of) )?(?:the )?<time>(?:'s?)?(?: (?<toNow>so far|till now|until now|to date)\b)?\s*,?/#

    // MARK: - The forms

    // A core is lowercased, with single spaces and no end mark.

    private static let noun = "(?:meetings?|calls?)"
    /// A time of one meeting or call can be the one that records now: "How
    /// long have I been on the call?"
    private static let nouns = "(?:meetings|calls)"
    private static let mine = "(?:(?:(?:all (?:of )?)?(?:my|our|the)|all|every) )?"
    /// Past and perfect forms only: "What meetings do I have today?" asks for the calendar.
    private static let had = "(?: (?:did (?:i|we) (?:have|attend|join|take)|have (?:i|we) (?:had|attended|joined|taken)|(?:i|we) (?:had|attended|joined|took)|(?:were|was)(?: there)?|did i go to|have i been in|was i in))?"
    private static let how = "(?:how|hwo)"
    private static let which = "(?:which|what|wich)"
    private static let show = "(?:(?:show|give|get|tell)(?: me| us)? |list |find )(?:a list of )?"

    private static let forms: [(Kind, Regex<AnyRegexOutput>)] = [
        (.count, "\(how) many \(noun)\(had)"),
        (.count, "(?:the )?(?:total )?(?:number|no\\.?|count) of \(mine)\(noun)\(had)"),
        (.count, "count \(mine)\(noun)"),
        (.count, "\(mine)\(noun) count"),
        (.count, "(?:the |my )?total \(noun)"),
        (.count, "(?:did (?:i|we) have|have (?:i|we) had|were there) (?:more|fewer|less) than \\d+ \(noun)"),
        (.list, "\(which) \(noun)\(had)"),
        (.list, "(?:what|which) were \(mine)\(noun)"),
        (.list, "\(show)\(mine)\(noun)\(had)"),
        (.time, "\(how) (?:much time|many hours|many minutes|long)(?: (?:(?:did|have) (?:i|we) (?:spend|spent|been|sit|sat)|(?:i|we) spent))? (?:in|on) \(mine)\(nouns)"),
        (.time, "\(how) long (?:were|was) (?:(?:all )?(?:my|our) |all )(?:meetings|calls)"),
        (.time, "\(how) many hours of \(nouns)\(had)"),
        (.time, "\(how) much (?:meeting|call) time(?: did (?:i|we) have| have (?:i|we) had)?"),
        (.time, "(?:the |my |our )?total (?:(?:meeting|call) time|(?:time|hours|length) (?:in|of|on) \(mine)\(nouns))"),
        (.time, "(?:time|hours) (?:spent )?(?:in|on) \(mine)\(nouns)"),
        // "meeting time" alone can ask when a meeting starts.
        (.time, "(?:(?:my|our|the) )?(?:meeting|call) hours|(?:my|our) (?:meeting|call) time"),
        (.longest, "(?:(?:what|which|wich) (?:was|were) )?(?:(?:my|the|our) )?longest \(noun)(?: (?:i|we) had)?"),
        (.longest, "\(which) \(noun) (?:was|were) (?:the )?longest"),
        (.shortest, "(?:(?:what|which|wich) (?:was|were) )?(?:(?:my|the|our) )?shortest \(noun)(?: (?:i|we) had)?"),
        (.shortest, "\(which) \(noun) (?:was|were) (?:the )?shortest"),
        (.people, "(?:who|whom|which people|what people) (?:did|have) (?:i|we) (?:meet|met|see|seen|talk|talked|speak|spoken)(?: (?:to|with))?(?: (?:the )?most(?: often)?)?"),
        (.people, "(?:who|whom|which people|what people) (?:did (?:i|we) have|have (?:i|we) had|have (?:i|we) been in) (?:meetings|calls) with"),
        (.people, "with whom (?:did (?:i|we) have|have (?:i|we) had|(?:i|we) had) (?:meetings|calls)"),
        (.people, "(?:the )?(?:names of (?:the )?)?people (?:i|we) (?:met|saw|talked|spoke|had (?:meetings|calls))(?: (?:to|with))?"),
        (.people, "(?:who|which people) (?:was|were) (?:in|at|invited to) \(mine)(?:meetings|calls)"),
    ].map { kind, pattern in (kind, try! Regex(pattern)) }

    private static let listWithTime = try! Regex("\(mine)\(noun)\(had)|(?:(?:did (?:i|we) have|were there|have (?:i|we) had) )?any \(noun)")
}
