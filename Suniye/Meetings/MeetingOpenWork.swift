import Foundation
import NaturalLanguage
import RegexBuilder

/// A question of Ask your meetings that asks for a list of the work that is
/// still to do: "What do I still have to do?", "what's due today", "Tom's
/// action items from the standup". The open action items of the summaries
/// answer it, and no model runs. English only.
struct MeetingOpenWork: Hashable, Sendable {
    enum Owner: Hashable, Sendable {
        case user
        /// A first name, lowercased.
        case person(String)
    }

    enum Kind: Sendable {
        case morning, afternoon, evening, day, week, month, weekday
    }

    /// A time of the question. `offset`: days, weeks or months from today;
    /// for a weekday, the weekday number of `Calendar` (1 is Sunday).
    struct Time: Hashable, Sendable {
        let kind: Kind
        let offset: Int
    }

    enum Due: Hashable, Sendable {
        /// Due in the time, or on or before its end when `onOrBefore`.
        case within(Time, onOrBefore: Bool)
        /// Due before today.
        case overdue
    }

    enum Meetings: Hashable, Sendable {
        /// The meetings that started in the time.
        case within(Time)
        /// The newest meetings.
        case newest(Int)
    }

    /// Empty: the items of everyone.
    let owners: Set<Owner>
    let due: Due?
    let meetings: Meetings?
    /// The titles of the meetings that the question names, or nil.
    let titles: [String]?

    /// Nil when the question does not ask for a list of open work, or when it
    /// names something that the list cannot filter by: a subject, a receiver,
    /// "he" or "they". `names`: the lowercased first names of the people of
    /// the meetings; `titles`: the meeting titles; `selfNames`: the names of
    /// the user, which ask for the user's items.
    init?(question: String, names: Set<String>, titles: [String], selfNames: Set<String> = []) {
        let q = Self.normalized(question)
        guard Self.asksForWork(q) else { return nil }
        let words = q.split(separator: " ").map(String.init)
        let isPast = zip(words, words.dropFirst() + [""]).contains { word, following in
            Self.pastWords.contains(word) || (word == "was" || word == "were") && following != "supposed"
        }
        let titleWords = titles.reduce(into: Set<String>()) { $0.formUnion(Self.titleWords(of: $1)) }
            .subtracting(Self.frame).subtracting(Self.groupWords).subtracting(Self.verbs).subtracting(Self.userWords)
        var s = " \(q) "
        var due: Due?
        var meetings: Meetings?
        if let match = s.firstMatch(of: Self.newest) {
            let count = match.output.1.map(String.init)
            meetings = .newest(count.flatMap { Int($0) } ?? count.flatMap { Self.counts[$0] } ?? 1)
            s.replaceSubrange(match.range, with: " \(match.output.2) ")
        }
        for time in Self.times {
            guard let match = s.firstMatch(of: time.pattern) else { continue }
            let before = match.output.1.map(String.init)
            let after = s[match.range.upperBound...]
            let previous = s[..<match.range.lowerBound].split(separator: " ").last.map(String.init)
            let isMeetingPhrase = match.output.2 != nil || after.prefixMatch(of: Self.meetingAfter) != nil
            if before == "since" || previous.map({ ["and", "or", "since"].contains($0) || $0 == "after" && !isMeetingPhrase }) == true {
                return nil
            }
            let forDue = before.map(Self.duePrepositions.contains) == true
            let picksMeetings = before.map(Self.meetingPrepositions.contains) == true || isMeetingPhrase
                || previous.map { Self.meetingWords.contains($0) || titleWords.contains($0) } == true && !forDue
                || (time.isPast || isPast) && !forDue
            let value = Time(kind: time.kind, offset: time.offset)
            if picksMeetings {
                guard meetings == nil, time.offset != 1 || time.kind == .weekday else { return nil }
                meetings = .within(value)
            } else {
                guard due == nil else { return nil }
                due = .within(value, onOrBefore: before.map(Self.byPrepositions.contains) == true)
            }
            s.replaceSubrange(match.range, with: " ")
        }
        if s.contains(Self.late) {
            guard due == nil else { return nil }
            due = .overdue
            s = s.replacing(Self.late, with: " ")
        }
        s = s.replacing(Self.workNoun, with: " ")
        for (index, word) in words.enumerated() where !word.hasSuffix("'s") && names.contains(word) {
            let previous = index > 0 ? words[index - 1] : ""
            let following = index + 1 < words.count ? words[index + 1] : ""
            let assignedTo = previous == "to" && index > 1 && words[index - 2] == "assigned"
            guard !Self.receiverVerbs.contains(previous), !Self.notOwnerBefore.contains(previous) || assignedTo,
                  index == 0 || Self.ownerBefore.contains(previous) || assignedTo || Self.ownerAfter.contains(following)
            else { return nil }
        }
        var owners: Set<Owner> = []
        var rest: [String] = []
        for token in s.split(separator: " ").map({ Self.withoutPossessive(String($0)) }) {
            if Self.userWords.contains(token) {
                owners.insert(.user)
            } else if names.contains(token) {
                owners.insert(selfNames.contains(token) ? .user : .person(token))
            } else if Self.pronouns.contains(token) {
                return nil
            } else if !Self.groupWords.contains(token), !Self.frame.contains(token), !Self.verbs.contains(token), !Self.meetingWords.contains(token) {
                rest.append(token)
            }
        }
        let meetingMy = q.matches(of: Self.myMeetings).count
        if meetingMy > 0, q.matches(of: Self.my).count == meetingMy, !q.contains(Self.userWord) {
            owners.remove(.user)
        }
        var named: [String]?
        if !rest.isEmpty {
            let matching = titles.filter { title in
                let words = Self.titleWords(of: title)
                return rest.allSatisfy { words.contains($0) || $0.hasSuffix("s") && words.contains(String($0.dropLast())) }
            }
            guard !matching.isEmpty else { return nil }
            named = Set(matching).sorted()
        }
        self.owners = owners
        self.due = due
        self.meetings = meetings
        self.titles = named
    }

    /// The question has the form of a question for a list of open work. It
    /// needs no names: it decides whether to read the action items first.
    static func mayAsk(_ question: String) -> Bool {
        asksForWork(normalized(question))
    }

    /// The words of the title that a question can name it by: each word,
    /// and the joined form of a word with hyphens.
    private static func titleWords(of title: String) -> Set<String> {
        var words: Set<String> = []
        for part in title.lowercased().split(separator: /[^\w'-]+/) {
            let word = withoutPossessive(String(part))
            guard !word.isEmpty else { continue }
            words.insert(word)
            words.insert(word.replacing("-", with: ""))
        }
        return words
    }

    private static func normalized(_ question: String) -> String {
        let q = question.lowercased().replacing("\u{2019}", with: "'")
            .replacing(/[?!.,;:"()]/, with: " ")
            .replacing(/\s+/, with: " ")
            .trimmingCharacters(in: .whitespaces)
        return q.replacing(opening, with: "", maxReplacements: 1).trimmingCharacters(in: .whitespaces)
    }

    private static func asksForWork(_ q: String) -> Bool {
        guard q.prefixMatch(of: oneFact) == nil, q.prefixMatch(of: yesNo) == nil || q.prefixMatch(of: yesNoList) != nil,
              q.contains(workNoun) || q.contains(duty), !q.contains(receiver), !q.contains(doneWork) || q.contains(notDone)
        else { return false }
        let tokens = q.split(separator: " ").map(String.init)
        let past = tokens.contains { ["did", "was", "were", "had"].contains($0) || $0.hasSuffix("ed") && !["need", "needed", "owed"].contains($0) }
        return !past || !takenOn.isDisjoint(with: tokens) || q.contains(stillOpen)
    }

    private static func withoutPossessive(_ word: String) -> String {
        word.hasSuffix("'s") ? String(word.dropLast(2)) : word
    }

    // MARK: - Word lists

    private static let opening = /^(?:(?:ok(?:ay)?|so|um+|uh+|hey|hi|right|well|and|quick question|quick one|summarize|summarise|sum up|recap|can you|could you|would you|please|tell me|remind me|i need to know|i want to know|i'd like to know|let me know|show me|give me|list|i wonder)\b[ ,]*)+/.wordBoundaryKind(.simple)
    private static let oneFact = /^(?:who|whom|whose|why|how|when|where)\b(?! (?:has|have|still has|still have) (?:open|any|unfinished))/.wordBoundaryKind(.simple)
    private static let yesNo = /^(?:did|does|do|is|are|was|were|has|have|had|will|can|could|should|would|am)\b/.wordBoundaryKind(.simple)
    private static let yesNoList = /^(?:is there|are there|do (?:i|we|you) have|does \w+ have|have (?:i|we) got|do i owe|does \w+ owe)\b/.wordBoundaryKind(.simple)
    private static let workNoun = /\b(?:tasks?|to-?dos?|to dos|to do list|todo list|action i\w+|action points?|follow-?ups?|followups?|follow ups?|next steps?|open items?|homework|assignments?|deliverables?|checklist|unchecked(?: boxes| items)?)\b/.wordBoundaryKind(.simple)
    private static let duty = /\b(?:have to|has to|having to|need to|needs to|must|should|supposed to|owes?|owed|promised?|promise to|committed to|commit to|agreed to|agree to|signed up (?:to|for)|assigned to|pending|outstanding|overdue|past due|due|left|on \w+(?:'s)? plate|got to|gotta|ought to|behind on|said (?:i|he|she|they|we)(?:'d| would)|(?:i|he|she|they|we)'d do|forgot to|on the hook|unfinished|not done|isn't done|aren't done|haven't done|hasn't done|undone|picked up|look into|late)\b/.wordBoundaryKind(.simple)
    private static let stillOpen = /\b(?:still|open|left|pending|outstanding|overdue|remaining|unfinished|unchecked|not done|isn't done|aren't done|yet)\b/.wordBoundaryKind(.simple)
    private static let doneWork = /\b(?:done|finished|closed|completed|checked off|ticked off)\b/.wordBoundaryKind(.simple)
    private static let notDone = /\b(?:not|isn't|aren't|haven't|hasn't|never|yet)\b|\bget(?:ting)? (?:\w+ )?done\b|\bto be done\b/.wordBoundaryKind(.simple)
    /// Work for one receiver, or that someone waits for: the items do not
    /// say who gets the work.
    private static let receiver = /\bowe[sd]? (?:him|her|them|the|my|our|his|their|you|us|me)\b|\bneeds? from\b|\bwants? from\b|\bwaiting (?:on|for)\b|\bget back to\b/.wordBoundaryKind(.simple)
    private static let newest = /\b(?:my |the )?(?:last|latest|most recent|previous)(?: (\d|one|two|three|four|five))? ((?:\w+ )?)(?:meetings?|calls?|sessions?|conversations?|chats?)\b/.wordBoundaryKind(.simple)
    private static let meetingAfter = #/ (?:(?!from |in |of |at |during |on |for |by )\w+ )?(?:meetings?|calls?|sessions?|standups?|syncs?|reviews?|check-ins?|one-to-ones?|1:1s?)\b/#.wordBoundaryKind(.simple)
    private static let late = /\b(?:overdue|past due|late|behind)\b/.wordBoundaryKind(.simple)
    private static let myMeetings = /\bmy (?:\w+ )?(?:meetings?|calls?|calendar|notes|summar(?:y|ies)|day|week)\b/.wordBoundaryKind(.simple)
    private static let my = /\bmy\b/.wordBoundaryKind(.simple)
    private static let userWord = /\b(?:i|me|mine|myself|i'm|i've|i'd|i'll)\b/.wordBoundaryKind(.simple)

    private static let takenOn: Set<String> = ["promised", "committed", "agreed", "assigned", "came", "signed", "supposed", "needed", "promise", "agree", "commit", "assign"]
    private static let pastWords: Set<String> = ["did", "had", "promised", "committed", "agreed", "assigned", "said", "asked", "told", "came", "mentioned", "decided", "signed", "discussed", "volunteered", "offered", "handed", "gave", "took"]
    private static let receiverVerbs: Set<String> = ["promise", "promised", "owe", "owes", "owed", "tell", "told", "give", "gave", "send", "sent", "email", "ask", "asked", "remind", "ping", "message", "show", "pay", "update", "reply", "call", "meet", "help", "thank", "get", "invite", "brief"]
    /// The words next to a name that make the name the owner of the work.
    private static let ownerBefore: Set<String> = ["for", "does", "do", "did", "is", "has", "have", "are", "and", "&", "what's", "whats", "what", "everything", "anything", "things", "must", "should", "will", "can", "could", "would", "shall"]
    private static let notOwnerBefore: Set<String> = ["with", "from", "about", "by", "to", "at", "cc"]
    private static let ownerAfter: Set<String> = [
        "and", "still", "has", "have", "needs", "need", "must", "should", "will", "is", "owes", "promised", "committed", "agreed", "said",
        "signed", "todo", "to-do", "todos", "to-dos", "tasks", "task", "action", "open", "outstanding", "pending", "supposed", "volunteered",
        "offered", "took", "picked", "got", "was", "were", "did", "can", "could", "to", "on", "assigned", "follow-ups", "followups", "items",
    ]
    private static let userWords: Set<String> = ["i", "me", "my", "mine", "myself", "i'm", "i've", "i'd", "i'll"]
    private static let groupWords: Set<String> = ["we", "us", "our", "ours", "we're", "ourselves", "everyone", "everybody", "anyone", "anybody", "someone", "somebody", "team", "people", "each", "person", "who", "you", "your", "all"]
    private static let pronouns: Set<String> = ["he", "she", "him", "her", "his", "hers", "they", "them", "their", "he's", "she's", "they're", "he'd", "she'd", "they'd"]
    private static let frame: Set<String> = [
        "what", "which", "whats", "what's", "anything", "any", "list", "show", "is", "are", "there", "do", "does", "did", "be", "been",
        "being", "to", "for", "from", "in", "on", "at", "with", "and", "or", "of", "it", "that", "these", "those", "there's", "else",
        "got", "get", "please", "out", "up", "off", "still", "open", "left", "pending", "outstanding", "remaining", "things", "thing",
        "everything", "every", "across", "unchecked", "unfinished", "boxes", "box", "yet", "isn't", "aren't", "not", "haven't", "hasn't",
        "nobody", "picked", "said", "we'd", "forgot", "hook", "look", "into", "by", "r", "wat", "whta", "stuff", "items", "item", "work",
        "jobs", "s", "have", "has", "had", "need", "needs", "must", "should", "supposed", "promise", "agree", "commit", "assign", "owe",
        "owes", "owed", "promised", "committed", "agreed", "assigned", "due", "plate", "ought", "gotta", "came", "come", "were", "was",
        "will", "can", "could", "would", "am", "tell", "know", "remind", "about", "just", "now", "already", "currently", "right", "like",
        "kind", "sort", "lot", "the", "a", "an", "so", "far", "this", "signed", "sign", "also", "again", "here", "then", "too", "as",
        "make", "sure", "if", "side", "pull", "together", "based", "after",
    ]
    private static let verbs: Set<String> = [
        "do", "doing", "finish", "finishing", "complete", "completing", "deliver", "delivering", "ship", "shipping", "send", "sending",
        "handle", "handling", "working", "prepare", "preparing", "take", "care", "follow", "go", "goes", "ready", "done", "deal", "wrap",
        "close", "closed", "finished", "completed", "action", "focus", "happen", "getting",
    ]
    private static let meetingWords: Set<String> = ["meeting", "meetings", "call", "calls", "session", "sessions", "conversation", "conversations", "chat", "chats", "notes", "summary", "summaries"]
    private static let counts: [String: Int] = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5]
    private static let meetingPrepositions: Set<String> = ["from", "in", "during", "at", "since", "of"]
    private static let duePrepositions: Set<String> = ["due", "by", "before", "until", "till", "for"]
    private static let byPrepositions: Set<String> = ["by", "before", "until", "till"]

    private struct TimePhrase {
        let pattern: Regex<(Substring, Substring?, Substring?)>
        let kind: Kind
        let offset: Int
        let isPast: Bool

        init(_ phrase: Regex<Substring>, _ kind: Kind, _ offset: Int, isPast: Bool = false) {
            pattern = Regex {
                " "
                Optionally {
                    Capture {
                        ChoiceOf {
                            "due"; "by"; "before"; "until"; "till"; "for"; "on"; "from"; "in"; "during"; "at"; "since"; "of"
                        }
                    }
                    " "
                }
                Optionally { "the " }
                phrase
                Optionally {
                    Capture { "'s" }
                }
                Lookahead { " " }
            }
            self.kind = kind
            self.offset = offset
            self.isPast = isPast
        }
    }

    private static let times: [TimePhrase] = [
        TimePhrase(/this morning/, .morning, 0), TimePhrase(/this afternoon/, .afternoon, 0), TimePhrase(/this evening/, .evening, 0),
        TimePhrase(/tonight/, .evening, 0), TimePhrase(/end of (?:the )?day|eod/, .day, 0), TimePhrase(/today/, .day, 0),
        TimePhrase(/(?:tomorrow|tommorow|tomorow|tmrw)(?: morning| afternoon| evening| night)?/, .day, 1), TimePhrase(/yesterday/, .day, -1, isPast: true),
        TimePhrase(/end of (?:the )?week|eow|this week/, .week, 0), TimePhrase(/next week/, .week, 1), TimePhrase(/last week/, .week, -1, isPast: true),
        TimePhrase(/end of (?:the )?month|this month/, .month, 0), TimePhrase(/last month/, .month, -1, isPast: true),
        TimePhrase(/sunday/, .weekday, 1), TimePhrase(/monday/, .weekday, 2), TimePhrase(/tuesday/, .weekday, 3), TimePhrase(/wednesday/, .weekday, 4),
        TimePhrase(/thursday/, .weekday, 5), TimePhrase(/friday/, .weekday, 6), TimePhrase(/saturday/, .weekday, 7),
    ]
}

// MARK: - Times as days

extension MeetingOpenWork {
    /// The days in which the question wants the work due: "by Friday" from
    /// the start of time, "overdue" up to the start of today.
    static func dueWindow(of due: Due, now: Date, calendar: Calendar) -> DateInterval? {
        switch due {
        case .overdue:
            calendar.dateInterval(of: .day, for: now).map { DateInterval(start: .distantPast, end: $0.start) }
        case let .within(time, onOrBefore):
            days(of: time, now: now, calendar: calendar).map { onOrBefore ? DateInterval(start: .distantPast, end: $0.end) : $0 }
        }
    }

    /// The time in which the meetings of a question started: "this morning"
    /// is today up to noon on the clock, "Monday" is the last Monday up to
    /// today. A meeting that starts at the end is not in it.
    static func meetingWindow(of time: Time, now: Date, calendar: Calendar) -> DateInterval? {
        guard let today = calendar.dateInterval(of: .day, for: now) else { return nil }
        func clock(_ hour: Int) -> Date? {
            calendar.date(bySettingHour: hour, minute: 0, second: 0, of: today.start)
        }
        func between(_ start: Date?, _ end: Date?) -> DateInterval? {
            guard let start, let end, start < end else { return nil }
            return DateInterval(start: start, end: end)
        }
        switch time.kind {
        case .morning: return between(today.start, clock(12))
        case .afternoon: return between(clock(12), clock(17))
        case .evening: return between(clock(17), today.end)
        case .day, .week, .month: return days(of: time, now: now, calendar: calendar)
        case .weekday:
            return calendar.nextDate(after: today.end, matching: DateComponents(weekday: time.offset), matchingPolicy: .nextTime, direction: .backward)
                .flatMap { calendar.dateInterval(of: .day, for: $0) }
        }
    }

    /// The whole days of a time: "this afternoon" is today, "Friday" the
    /// first Friday from today on.
    private static func days(of time: Time, now: Date, calendar: Calendar) -> DateInterval? {
        switch time.kind {
        case .morning, .afternoon, .evening, .day:
            calendar.date(byAdding: .day, value: time.offset, to: now).flatMap { calendar.dateInterval(of: .day, for: $0) }
        case .week:
            calendar.date(byAdding: .weekOfYear, value: time.offset, to: now).flatMap { calendar.dateInterval(of: .weekOfYear, for: $0) }
        case .month:
            calendar.date(byAdding: .month, value: time.offset, to: now).flatMap { calendar.dateInterval(of: .month, for: $0) }
        case .weekday:
            calendar.dateInterval(of: .day, for: now)
                .flatMap { calendar.nextDate(after: $0.start.addingTimeInterval(-1), matching: DateComponents(weekday: time.offset), matchingPolicy: .nextTime) }
                .flatMap { calendar.dateInterval(of: .day, for: $0) }
        }
    }
}

// MARK: - An item's owner and due day

extension MeetingOpenWork {
    /// The owners that the item names: first ("Tom will", "Arjun and Tom
    /// to", "Lena:", "You will"), or after its last comma ("Write the
    /// release note, Tom by Wednesday"). The user for "You", "The user" and
    /// `selfNames`. "They" and "Them" are `other`, the one other person of a
    /// call, when the call has one. Empty for "We" and an item with no name.
    static func owners(of item: String, selfNames: Set<String>, other: String? = nil) -> Set<Owner> {
        if item.prefixMatch(of: theUser) != nil {
            return [.user]
        }
        let first = item.prefixMatch(of: itemOwner).flatMap { startsWithName($0.output.1, in: item, beforeTo: item[$0.range.upperBound...].hasPrefix(" to ")) ? $0.output.1 : nil }
        guard let names = first ?? item.firstMatch(of: lastOwner)?.output.1 else { return [] }
        let owners = names.split(separator: /\s*(?:,|&|\band\b)\s*/.wordBoundaryKind(.simple)).compactMap { $0.split(separator: " ").first?.lowercased() }
        if owners == ["they"] || owners == ["them"], let other {
            return [.person(other)]
        }
        guard !owners.isEmpty, !owners.contains(where: notOwners.contains) else { return [] }
        return Set(owners.map { selfWords.contains($0) || selfNames.contains($0) ? .user : .person($0) })
    }

    /// False for an item that starts with a verb: "Need to renew the
    /// certificate", "Ask Dana to send the contract". Before "to" a word
    /// that the dictionary knows only as a common word is no name, so "Mark
    /// to send" has no owner, but "Mark will send" has.
    private static func startsWithName(_ names: Substring, in item: String, beforeTo: Bool) -> Bool {
        let word = names.prefix { $0.isLetter }
        if word == "You" {
            return true
        }
        if frame.contains(word.lowercased()) || verbs.contains(word.lowercased()) {
            return false
        }
        guard beforeTo else { return true }
        let sentence = "We want to \(word.lowercased()) it."
        lemmaTagger.string = sentence
        let lemma = lemmaTagger.tag(at: sentence.index(sentence.startIndex, offsetBy: 11), unit: .word, scheme: .lemma).0?.rawValue
        return lemma?.first?.isUppercase ?? true
    }

    private static let lemmaTagger = NLTagger(tagSchemes: [.lemma])

    /// The day or the week in which the item is due, from its text and the
    /// start of its meeting. Nil when the text names no day that code reads.
    static func due(of item: String, said: Date, calendar: Calendar) -> DateInterval? {
        let text = item.lowercased().replacing("\u{2019}", with: "'")
        guard let meetingDay = calendar.dateInterval(of: .day, for: said) else { return nil }
        if let day = dayOfMonth(in: text, from: meetingDay.start, calendar: calendar) {
            return calendar.dateInterval(of: .day, for: day)
        }
        if let weekday = text.firstMatch(of: weekdayName).flatMap({ weekdayNames.firstIndex(of: String($0.output.1)) }) {
            // The first such day after the meeting day: "by Monday" said on a
            // Monday is the next Monday. "Friday next week" is the Friday of
            // the next week.
            var after = meetingDay.end.addingTimeInterval(-1)
            if text.contains(nextWeek), let nextWeek = calendar.date(byAdding: .weekOfYear, value: 1, to: said).flatMap({ calendar.dateInterval(of: .weekOfYear, for: $0) }) {
                after = nextWeek.start.addingTimeInterval(-1)
            }
            return calendar.nextDate(after: after, matching: DateComponents(weekday: weekday + 1), matchingPolicy: .nextTime)
                .flatMap { calendar.dateInterval(of: .day, for: $0) }
        }
        if text.contains(tomorrow) {
            return calendar.date(byAdding: .day, value: 1, to: meetingDay.start).flatMap { calendar.dateInterval(of: .day, for: $0) }
        }
        if text.contains(sameDay) {
            return meetingDay
        }
        if text.contains(nextWeek) {
            return calendar.date(byAdding: .weekOfYear, value: 1, to: said).flatMap { calendar.dateInterval(of: .weekOfYear, for: $0) }
        }
        if text.contains(sameWeek) {
            return calendar.dateInterval(of: .weekOfYear, for: said)
        }
        return text.contains(clockTime) ? meetingDay : nil
    }

    /// "the 17th", "Friday the nineteenth", "the ninth of January",
    /// "January 9th": the first such day on or after `start`. An ordinal in
    /// words counts only next to a weekday or a month: "the second build" is
    /// no day.
    private static func dayOfMonth(in text: String, from start: Date, calendar: Calendar) -> Date? {
        for match in text.matches(of: datePattern) {
            let (whole, monthBefore, weekday, digits, words, monthAfter) = match.output
            let monthName = monthBefore ?? monthAfter
            let named = weekday != nil || monthName != nil && !(monthName == "may" && digits == nil && !isDay(whole, in: text))
            guard let day = digits.flatMap({ Int($0) }) ?? words.flatMap({ ordinalWords[String($0).replacing("-", with: " ")] }),
                  (1...31).contains(day), named || digits != nil && isDay(whole, in: text)
            else { continue }
            let month = monthName.flatMap { monthNames.firstIndex(of: String($0)) }.map { $0 + 1 }
            return calendar.nextDate(after: start.addingTimeInterval(-1), matching: DateComponents(month: month, day: day), matchingPolicy: .strict)
        }
        return nil
    }

    /// A digit ordinal with no weekday or month is a day after "the", "on",
    /// "by" or "due", and before no noun: "by the 17th", not "the 2nd
    /// invoice" or "3rd-party".
    private static func isDay(_ ordinal: Substring, in text: String) -> Bool {
        let before = text[..<ordinal.startIndex].split(separator: " ").last.map(String.init)
        guard ordinal.hasPrefix("the ") || before.map(dayLeads.contains) == true else { return false }
        let after = text[ordinal.endIndex...]
        if after.first == "-" {
            return false
        }
        let next = after.drop { $0 == " " }.prefix { $0.isLetter }.lowercased()
        return next.isEmpty || dayFollowers.contains(next) || monthNames.contains(next)
    }

    private static let dayLeads: Set<String> = ["the", "on", "by", "due", "before", "until", "till"]
    private static let dayFollowers: Set<String> = ["of", "at", "by", "and", "or", "for", "so", "to", "in", "before", "after", "when", "then", "next", "this"]
    private static let itemOwner = /\s*([A-Z][\p{L}'’-]*(?: [A-Z][\p{L}'’-]*)?(?:\s*(?:,|&|\band\b)\s*[A-Z][\p{L}'’-]*(?: [A-Z][\p{L}'’-]*)?)*)(?:\s*:|(?=\s+(?:will|to|should|must|needs to|need to|has to|have to|is to|are to|is going to|are going to|can|shall)\b)|(?=['’]ll\b))/.wordBoundaryKind(.simple)
    private static let theUser = /\s*the user\b/.ignoresCase().wordBoundaryKind(.simple)
    private static let lastOwner = /,\s*([A-Z][\p{L}'’-]*(?:\s*(?:&|\band\b)\s*[A-Z][\p{L}'’-]*)*)(?=\s+(?:to|by|will|should|must|decides?|on)\b|\s*\.?\s*$)/.wordBoundaryKind(.simple)
    private static let notOwners: Set<String> = ["they", "them", "we", "us", "the", "everyone", "everybody", "someone", "somebody", "anyone", "nobody", "both", "all", "each", "team", "people",
        "today", "tomorrow", "tonight", "eod", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    private static let selfWords: Set<String> = ["you", "i", "me"]
    private static let weekdayNames = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    private static let weekdayName = /\b(sunday|monday|tuesday|wednesday|thursday|friday|saturday)\b/.wordBoundaryKind(.simple)
    private static let tomorrow = /\btomorrow\b/.wordBoundaryKind(.simple)
    private static let sameDay = /\b(?:today|tonight|this (?:morning|afternoon|evening)|end of (?:the )?day|eod)\b/.wordBoundaryKind(.simple)
    /// A clock time with no day: the day of the meeting.
    private static let clockTime = /\b(?:by|at|before|until|till) (?:\d{1,2}(?::\d{2})?(?: ?[ap]\.?m\b\.?)?(?![\d.,]*\s*(?:%|percent\b))|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|noon|lunch(?:time)?|half (?:one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve))(?![\s-]+(?:of|ms|x|times|percent|points?|seconds?|minutes?|mins?|hours?|days?|weeks?|months?|years?)\b)\b|\b(?:after this|in a minute|later today)\b/.wordBoundaryKind(.simple)
    private static let nextWeek = /\bnext week\b/.wordBoundaryKind(.simple)
    private static let sameWeek = /\b(?:this |end of (?:the )?)week\b/.wordBoundaryKind(.simple)
    private static let monthNames = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    private static let ordinalWords: [String: Int] = {
        let units = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth"]
        let teens = ["tenth", "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth", "sixteenth", "seventeenth", "eighteenth", "nineteenth", "twentieth"]
        var words: [String: Int] = [:]
        for (index, word) in (units + teens).enumerated() {
            words[word] = index + 1
        }
        for (index, unit) in units.enumerated() {
            words["twenty \(unit)"] = 21 + index
        }
        words["thirtieth"] = 30
        words["thirty first"] = 31
        return words
    }()
    private static let datePattern = /\b(?:(january|february|march|april|may|june|july|august|september|october|november|december) )?(?:(sunday|monday|tuesday|wednesday|thursday|friday|saturday),? )?(?:the )?(?:(\d{1,2})(?:st|nd|rd|th)|(twenty[ -](?:first|second|third|fourth|fifth|sixth|seventh|eighth|ninth)|thirty[ -]first|first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|eleventh|twelfth|thirteenth|fourteenth|fifteenth|sixteenth|seventeenth|eighteenth|nineteenth|twentieth|thirtieth))\b(?: of (january|february|march|april|may|june|july|august|september|october|november|december))?/.wordBoundaryKind(.simple)
}
