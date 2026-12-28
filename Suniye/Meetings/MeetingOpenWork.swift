import Foundation
import NaturalLanguage
import os

/// A question of Ask your meetings that asks for a list of the work that is
/// still to do: "What do I still have to do?", "what's due today", "Tom's
/// action items from the standup". The open action items of the summaries
/// answer it, and no model runs. English only. A person is a lowercased
/// first name.
struct MeetingOpenWork: Hashable, Sendable {
    enum Owner: Hashable, Sendable { case user, person(String) }
    enum Kind: Sendable { case day, week, weekday }

    /// `offset`: days or weeks from today; for a weekday, its `Calendar`
    /// number (1 is Sunday).
    struct Time: Hashable, Sendable { let kind: Kind, offset: Int }

    /// Due in the time, or on or before its end when `onOrBefore`.
    enum Due: Hashable, Sendable { case within(Time, onOrBefore: Bool), overdue }

    /// Empty: the items of everyone.
    let owners: Set<Owner>
    let due: Due?
    let meetings: Time?
    let titles: [String]?

    /// Nil when the question does not ask for a list of open work, or names
    /// something that the list cannot filter by. `names`: the lowercased first
    /// names of the people of the meetings; `selfNames`: those of the user.
    init?(question: String, names: Set<String>, titles: [String], selfNames: Set<String> = []) {
        guard Self.mayAsk(question) else { return nil }
        let q = Self.normalized(question)
        let words = q.split(separator: " ").map(String.init)
        let isPast = zip(words, words.dropFirst() + [""]).contains { word, following in
            Self.pastWords.contains(word) || ["was", "were"].contains(word) && following != "supposed"
        }
        let titleWords = titles.reduce(into: Set<String>()) { $0.formUnion(Self.titleWords(of: $1)) }.subtracting(Self.frame).subtracting(Self.groupWords).subtracting(Self.userWords)
        var s = " \(q) "
        var due: Due?
        var meetings: Time?
        for (phrase, kind, offset) in Self.times {
            guard let match = s.firstMatch(of: phrase) else { continue }
            let before = match.output.1.map(String.init)
            let previous = s[..<match.range.lowerBound].split(separator: " ").last.map(String.init)
            let isMeetingPhrase = match.output.2 != nil || s[match.range.upperBound...].prefixMatch(of: Self.meetingAfter) != nil
            // "since Monday", "after today", "yesterday and today": no one time.
            let joined = previous.map { ["and", "or", "since"].contains($0) || ($0 == "after" && !isMeetingPhrase) } == true
            guard before != "since", !joined else { return nil }
            let forDue = before.map(["due", "by", "before", "until", "till", "for"].contains) == true
            let picksMeetings = (before.map(["from", "in", "during", "at", "of"].contains) == true || isMeetingPhrase)
                || !forDue && (isPast || offset < 0 && kind != .weekday || previous.map { Self.meetingWords.contains($0) || titleWords.contains($0) } == true)
            if picksMeetings {
                guard meetings == nil, offset <= 0 || kind == .weekday else { return nil }
                meetings = Time(kind: kind, offset: offset)
            } else {
                guard due == nil else { return nil }
                due = .within(Time(kind: kind, offset: offset), onOrBefore: before.map(["by", "before", "until", "till"].contains) == true)
            }
            s.replaceSubrange(match.range, with: " ")
        }
        if s.contains(Self.late) {
            guard due == nil else { return nil }
            due = .overdue
            s = s.replacing(Self.late, with: " ")
        }
        s = s.replacing(Self.workNoun, with: " ")
        // A name next to other words can be the receiver of the work: "What
        // did I promise Tom?" has no owner Tom.
        for (index, word) in words.enumerated() where names.contains(word) {
            let previous = index > 0 ? words[index - 1] : ""
            let following = index + 1 < words.count ? words[index + 1] : ""
            let assignedTo = previous == "to" && index > 1 && words[index - 2] == "assigned"
            guard assignedTo || !Self.receivers.contains(previous) else { return nil }
            guard index == 0 || assignedTo || Self.ownerBefore.contains(previous) || ["and", "has", "supposed"].contains(following) else { return nil }
        }
        var owners: Set<Owner> = []
        var rest: [String] = []
        for token in s.split(separator: " ").map({ String($0).replacing(/'s$/, with: "") }) {
            if Self.userWords.contains(token) {
                owners.insert(.user)
            } else if names.contains(token) {
                owners.insert(selfNames.contains(token) ? .user : .person(token))
            } else if Self.pronouns.contains(token) {
                return nil
            } else if !Self.frame.contains(token), !Self.groupWords.contains(token) {
                rest.append(token)
            }
        }
        // "my meetings" names no owner: "What is still open across all my meetings?"
        let myMeetings = q.matches(of: Self.myMeetings).count
        if myMeetings > 0, myMeetings == words.filter(Self.userWords.contains).count {
            owners.remove(.user)
        }
        let named = rest.isEmpty ? [] : titles.filter { title in
            let words = Self.titleWords(of: title)
            return rest.allSatisfy { words.contains($0) || $0.hasSuffix("s") && words.contains(String($0.dropLast())) }
        }
        guard rest.isEmpty || !named.isEmpty else { return nil }
        self.owners = owners
        self.due = due
        self.meetings = meetings
        self.titles = rest.isEmpty ? nil : Set(named).sorted()
    }

    /// The reading of `question`, off the main actor: the owners of all the
    /// items of a library are names too.
    @concurrent
    static func read(_ question: String, items: [String], names: Set<String>, titles: [String], selfNames: Set<String>) async -> MeetingOpenWork? {
        var names = names.union(selfNames)
        for item in items {
            for case let .person(name) in owners(of: item, selfNames: selfNames) {
                names.insert(name)
            }
        }
        return MeetingOpenWork(question: question, names: names, titles: titles, selfNames: selfNames)
    }

    private static func titleWords(of title: String) -> Set<String> {
        Set(title.lowercased().split(separator: /[^\w'-]+/).flatMap { part in
            let word = String(part).replacing(/'s$/, with: "")
            return [word, word.replacing("-", with: "")]
        })
    }

    private static func normalized(_ question: String) -> String {
        question.lowercased().replacing("\u{2019}", with: "'").replacing(/[?!.,;:"()]/, with: " ").replacing(/\s+/, with: " ")
            .trimmingCharacters(in: .whitespaces).replacing(opening, with: "", maxReplacements: 1)
    }

    /// The form test alone, before the names and titles are read.
    static func mayAsk(_ question: String) -> Bool {
        let q = normalized(question)
        guard q.prefixMatch(of: oneFact) == nil, q.prefixMatch(of: yesNo) == nil || q.prefixMatch(of: yesNoList) != nil, q.contains(workNoun) || q.contains(duty),
              !q.contains(owesSomeone), !q.contains(doneWork) || q.contains(notDone), !q.contains(otherTime)
        else { return false }
        let tokens = q.split(separator: " ").map(String.init)
        let past = tokens.contains { ["did", "was", "were", "had"].contains($0) || $0.hasSuffix("ed") && !["need", "needed", "owed"].contains($0) }
        return !past || !takenOn.isDisjoint(with: tokens) || q.contains(stillOpen)
    }

    private static let opening = /^(?:(?:ok(?:ay)?|so|um+|uh+|hey|hi|right|well|and|quick question|quick one|summarize|summarise|sum up|recap|can you|could you|would you|please|tell me|remind me|i need to know|i want to know|i'd like to know|let me know|show me|give me|list|i wonder)\b[ ,]*)+/.wordBoundaryKind(.simple)
    private static let oneFact = /^(?:who|whom|whose|why|how|when|where)\b(?! (?:has|have|still has|still have) (?:open|any|unfinished))/.wordBoundaryKind(.simple)
    private static let yesNo = /^(?:did|does|do|is|are|was|were|has|have|had|will|can|could|should|would|am)\b/.wordBoundaryKind(.simple)
    private static let yesNoList = /^(?:is there|are there|do (?:i|we|you) have)\b/.wordBoundaryKind(.simple)
    private static let workNoun = /\b(?:tasks?|to-?dos?|to dos|to do list|action i\w+|action points?|follow-?ups?|follow ups?|next steps?|open items?|homework|assignments?|deliverables?|checklist|unchecked(?: boxes| items)?)\b/.wordBoundaryKind(.simple)
    private static let duty = /\b(?:have to|has to|need to|needs to|must|should|supposed to|owes?|promised?|committed to|commit to|agree to|assigned to|pending|outstanding|overdue|due|left|on \w+(?:'s)? plate|behind on|(?:i|he|she|they|we)'d do|on the hook|isn't done|haven't done|picked up|look into|late)\b/.wordBoundaryKind(.simple)
    private static let stillOpen = /\b(?:unfinished|unchecked|yet)\b/.wordBoundaryKind(.simple)
    private static let doneWork = /\b(?:done|finished|closed|completed|checked off|ticked off)\b/.wordBoundaryKind(.simple)
    private static let notDone = /\b(?:not|isn't|aren't|haven't|hasn't|never|yet)\b|\bget(?:ting)? (?:\w+ )?done\b/.wordBoundaryKind(.simple)
    private static let owesSomeone = /\bowe[sd]? (?:him|her|them|the|my|our|his|their|you|us|me)\b|\bneeds? from\b|\bwants? from\b|\bwaiting (?:on|for)\b|\bget back to\b/.wordBoundaryKind(.simple)
    private static let meetingAfter = #/ (?:(?!from |in |of |at |during |on |for |by )\w+ )?(?:meetings?|calls?|sessions?|standups?|syncs?|reviews?|check-ins?|one-to-ones?|1:1s?)\b/#.wordBoundaryKind(.simple)
    private static let myMeetings = /\bmy (?:\w+ )?(?:meetings?|calls?|calendar|notes|summar(?:y|ies)|day|week)\b/.wordBoundaryKind(.simple)
    /// Times that the list does not read: "tonight", "this morning", "end of the month", "the last 3 calls".
    private static let otherTime = /\b(?:tonight|(?:this|last|next|yesterday|today|tonight)(?:'s)? (?:morning|afternoon|evening|night|month|quarter|year|weekend)|end of (?:the )?(?:month|quarter|year)|(?:last|latest|previous|most recent)(?: \w+)? (?:meetings?|calls?|sessions?|conversations?|chats?))\b/.wordBoundaryKind(.simple)
    private static let late = /\b(?:overdue|past due|late|behind)\b/.wordBoundaryKind(.simple)
    private static let takenOn: Set<String> = ["promised", "committed", "assigned", "supposed", "promise", "agree", "commit"]
    private static let pastWords: Set<String> = ["did", "had", "promised", "committed", "agreed", "assigned", "said", "asked", "told", "came", "mentioned", "decided", "signed",
        "discussed", "volunteered", "offered", "handed", "gave", "took"]
    /// Words before a name that make it the receiver of the work: "promise Tom", "send to Tom".
    private static let receivers: Set<String> = ["with", "from", "about", "by", "to", "at", "cc", "promise", "promised", "owe", "owes", "owed", "tell", "told", "give", "gave", "send", "sent", "email", "ask", "asked", "remind", "ping", "message", "show", "pay", "update", "reply", "call", "meet", "help", "thank", "get", "invite", "brief"]
    private static let ownerBefore: Set<String> = ["and", "anything", "did", "do", "does", "everything", "for", "has", "is", "must", "should", "things", "what's", "whats", "what"]
    private static let userWords: Set<String> = ["i", "me", "my", "mine", "myself", "i'm", "i've", "i'd", "i'll"]
    private static let groupWords: Set<String> = ["we", "us", "our", "ours", "we're", "ourselves", "everyone", "everybody", "anyone", "anybody", "someone", "somebody", "team", "people", "each", "person", "who", "you", "your", "all"]
    /// "What does he have to do?": the list cannot tell who that is.
    private static let pronouns: Set<String> = ["he", "she", "him", "her", "his", "hers", "they", "them", "their", "he's", "she's", "they're", "he'd", "she'd", "they'd"]
    private static let meetingWords: Set<String> = ["meeting", "meetings", "call", "calls", "session", "sessions", "conversation", "conversations", "chat", "chats", "notes", "summary", "summaries"]
    /// The words of a question for open work besides owners, times and titles.
    private static let frame: Set<String> = meetingWords.union([
        "a", "about", "across", "action", "after", "again", "agree", "agreed", "already", "also", "am", "an", "and", "any", "anything", "are",
        "aren't", "as", "assign", "assigned", "at", "based", "be", "been", "being", "box", "boxes", "by", "came", "can", "care", "close", "closed",
        "come", "commit", "committed", "complete", "completed", "completing", "could", "currently", "deal", "deliver", "delivering", "did", "do",
        "does", "doing", "done", "due", "else", "every", "everything", "far", "finish", "finished", "finishing", "focus", "follow", "for", "forgot",
        "from", "get", "getting", "go", "goes", "got", "gotta", "had", "handle", "handling", "happen", "has", "hasn't", "have", "haven't", "here",
        "hook", "if", "in", "into", "is", "isn't", "it", "item", "items", "jobs", "just", "kind", "know", "left", "like", "list", "look", "lot",
        "make", "must", "need", "needs", "nobody", "not", "now", "of", "off", "on", "open", "or", "ought", "out", "outstanding", "owe", "owed",
        "owes", "pending", "picked", "plate", "please", "prepare", "preparing", "promise", "promised", "pull", "r", "ready", "remaining", "remind",
        "right", "s", "said", "send", "sending", "ship", "shipping", "should", "show", "side", "sign", "signed", "so", "sort", "still", "stuff",
        "supposed", "sure", "take", "tell", "that", "the", "then", "there", "there's", "these", "thing", "things", "this", "those", "to", "together",
        "too", "unchecked", "unfinished", "up", "was", "wat", "we'd", "were", "what", "what's", "whats", "which", "whta", "will", "with", "work",
        "working", "would", "wrap", "yet",
    ])

    /// A time, the word before it ("from", "by") and the "'s" after it.
    private static let times = ([
        ("end of (?:the )?day|eod|today", Kind.day, 0), ("(?:tomorrow|tommorow|tomorow|tmrw)(?: morning| afternoon| evening| night)?", .day, 1), ("yesterday", .day, -1),
        ("end of (?:the )?week|this week", .week, 0), ("next week", .week, 1), ("last week", .week, -1),
    ] + weekdayNames.enumerated().map { ($1, Kind.weekday, $0 + 1) }).map { phrase, kind, offset in
        (try! Regex(" (?:(due|by|before|until|till|for|on|from|in|during|at|since|of) )?(?:the )?(?:\(phrase))('s)?(?= )", as: (Substring, Substring?, Substring?).self), kind, offset)
    }
}

extension MeetingOpenWork {
    /// The days in which the question wants the work due: "by Friday" from
    /// the start of time, "overdue" up to the start of today.
    static func dueWindow(of due: Due, now: Date, calendar: Calendar) -> DateInterval? {
        switch due {
        case .overdue: calendar.dateInterval(of: .day, for: now).map { DateInterval(start: .distantPast, end: $0.start) }
        case let .within(time, onOrBefore): days(of: time, now: now, calendar: calendar).map { onOrBefore ? DateInterval(start: .distantPast, end: $0.end) : $0 }
        }
    }

    /// A weekday is the first such day from today on, or `back` from today:
    /// the meetings of "Monday" are those of the last Monday.
    static func days(of time: Time, now: Date, calendar: Calendar, back: Bool = false) -> DateInterval? {
        switch time.kind {
        case .day: calendar.date(byAdding: .day, value: time.offset, to: now).flatMap { calendar.dateInterval(of: .day, for: $0) }
        case .week: calendar.date(byAdding: .weekOfYear, value: time.offset, to: now).flatMap { calendar.dateInterval(of: .weekOfYear, for: $0) }
        case .weekday:
            calendar.dateInterval(of: .day, for: now)
                .flatMap { calendar.nextDate(after: back ? $0.end : $0.start.addingTimeInterval(-1), matching: DateComponents(weekday: time.offset), matchingPolicy: .nextTime, direction: back ? .backward : .forward) }
                .flatMap { calendar.dateInterval(of: .day, for: $0) }
        }
    }
}

extension MeetingOpenWork {
    /// The names first ("Tom will", "Arjun and Tom to", "Lena:") or after the
    /// last comma ("Write the note, Tom by Wednesday"). "They" and "Them" are
    /// `other`. Empty for "We", "Everyone" and an item with no name.
    static func owners(of item: String, selfNames: Set<String>, other: String? = nil) -> Set<Owner> {
        guard item.prefixMatch(of: theUser) == nil else { return [.user] }
        let first = item.prefixMatch(of: itemOwner).flatMap { startsWithName($0.output.1, beforeTo: item[$0.range.upperBound...].hasPrefix(" to ")) ? $0.output.1 : nil }
        guard let names = first ?? item.firstMatch(of: lastOwner)?.output.1 else { return [] }
        let owners = names.split(separator: nameSeparator).compactMap { $0.split(separator: " ").first?.lowercased() }
        if owners == ["they"] || owners == ["them"], let other {
            return [.person(other)]
        }
        guard !owners.isEmpty, !owners.contains(where: notOwners.contains) else { return [] }
        return Set(owners.map { ["you", "i", "me"].contains($0) || selfNames.contains($0) ? .user : .person($0) })
    }

    /// False for an item that starts with a verb or a label: "Need to renew
    /// the certificate", "Action: send it, Tom". Before "to" a word that the
    /// dictionary knows only as a common word is no name: "Mark to send" has
    /// no owner, but "Mark will send" has.
    private static func startsWithName(_ names: Substring, beforeTo: Bool) -> Bool {
        let word = names.prefix { $0.isLetter }.lowercased()
        guard word != "you" else { return true }
        guard !frame.contains(word), !itemLabels.contains(word) else { return false }
        guard beforeTo else { return true }
        let sentence = "We want to \(word) it."
        let lemma = lemmaTagger.withLockUnchecked { tagger in
            tagger.string = sentence
            return tagger.tag(at: sentence.index(sentence.startIndex, offsetBy: 11), unit: .word, scheme: .lemma).0?.rawValue
        }
        return lemma?.first?.isUppercase ?? true
    }

    /// An NLTagger is not safe to use from two threads at once.
    private static let lemmaTagger = OSAllocatedUnfairLock(uncheckedState: NLTagger(tagSchemes: [.lemma]))
    private static let theUser = /\s*the user\b/.ignoresCase().wordBoundaryKind(.simple)
    private static let nameSeparator = /\s*(?:,|&|\band\b)\s*/

    /// The day or the week that the item text names, from its meeting start.
    static func due(of item: String, said: Date, calendar: Calendar) -> DateInterval? {
        let text = item.lowercased()
        guard let meetingDay = calendar.dateInterval(of: .day, for: said) else { return nil }
        // "February 30th, or tomorrow" is due tomorrow.
        if let date = dayOfMonth(in: text), let day = calendar.nextDate(after: meetingDay.start.addingTimeInterval(-1), matching: date, matchingPolicy: .strict) {
            return calendar.dateInterval(of: .day, for: day)
        }
        // "by Monday" said on a Monday is the next Monday.
        if let match = text.firstMatch(of: /\b(sunday|monday|tuesday|wednesday|thursday|friday|saturday)\b/.wordBoundaryKind(.simple)), let weekday = weekdayNames.firstIndex(of: String(match.output.1)) {
            let from = text.contains(/\bnext week\b/.wordBoundaryKind(.simple)) ? calendar.dateInterval(of: .weekOfYear, for: said)?.end : meetingDay.end
            return from.flatMap { days(of: Time(kind: .weekday, offset: weekday + 1), now: $0, calendar: calendar) }
        }
        return itemTimes.first { text.contains($0.0) }.flatMap { days(of: Time(kind: $0.1, offset: $0.2), now: said, calendar: calendar) }
    }

    /// "January 9th", "Friday the nineteenth", "the 9th of January", and "the 17th" at the end of a
    /// clause. "the second draft" is no day, and the next candidate is read.
    private static func dayOfMonth(in text: String) -> DateComponents? {
        for match in text.matches(of: datePattern) {
            let (whole, monthBefore, weekday, the, number, monthName) = match.output
            // "the 9th March" names March; "the first May newsletter" and "the 20th may slip" name no month.
            let monthAfter = whole.contains(" of ") || Int(number) != nil && monthName != "may" ? monthName : nil
            guard let day = Int(number) ?? ordinalWords.firstIndex(of: String(number).replacing("-", with: " ")).map({ $0 + 1 }), (1...31).contains(day) else { continue }
            let leads = the != nil || text[..<match.range.lowerBound].split(separator: " ").last.map { ["on", "by", "due", "before", "until", "till"].contains($0) } == true
            let clauseEnds = text[match.range.upperBound...].contains(/^ ?(?:[^\w\s-]|$)|^ (?:of|at|by|and|or|so|to|when|then|for|in|before|after|next|this)\b/)
            // "Arjun may first check" is no day in May.
            guard monthBefore != "may" || Int(number) != nil || leads else { continue }
            guard monthBefore != nil || weekday != nil || monthAfter != nil || leads && Int(number) != nil && clauseEnds else { continue }
            return DateComponents(month: (monthBefore ?? monthAfter).flatMap { monthNames.firstIndex(of: String($0)) }.map { $0 + 1 }, day: day)
        }
        return nil
    }

    private static let itemOwner = /\s*([A-Z][\p{L}'’-]*(?: [A-Z][\p{L}'’-]*)?(?:\s*(?:,|&|\band\b)\s*[A-Z][\p{L}'’-]*(?: [A-Z][\p{L}'’-]*)?)*)(?:\s*:|(?=\s+(?:will|to|should|must|needs? to|ha(?:s|ve) to|(?:is|are) (?:going )?to|can|shall)\b)|(?=['’]ll\b))/.wordBoundaryKind(.simple)
    private static let lastOwner = /,\s*([A-Z][\p{L}'’-]*(?:\s*(?:&|\band\b)\s*[A-Z][\p{L}'’-]*)*)(?=\s+(?:to|by|will|should|must|decides?|on)\b|\s*\.?\s*$)/.wordBoundaryKind(.simple)
    private static let itemLabels: Set<String> = ["action", "actions", "todo", "task", "tasks", "next", "note", "owner"]
    private static let notOwners = Set(["they", "them", "we", "us", "the", "everyone", "everybody", "someone", "somebody", "anyone", "nobody", "both", "all", "each",
        "team", "people", "today", "tomorrow", "tonight", "eod"] + weekdayNames + monthNames)
    static let weekdayNames = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    private static let itemTimes: [(Regex<Substring>, Kind, Int)] = [
        (/\btomorrow\b/.wordBoundaryKind(.simple), .day, 1), (/\b(?:today|tonight|this (?:morning|afternoon|evening)|end of (?:the )?day|eod)\b/.wordBoundaryKind(.simple), .day, 0),
        (/\bnext week\b/.wordBoundaryKind(.simple), .week, 1), (/\b(?:this |end of (?:the )?)week\b/.wordBoundaryKind(.simple), .week, 0), (clockTime, .day, 0),
    ]
    /// A clock time with no day: the day of the meeting.
    private static let clockTime = /\b(?:by|at|before|until|till) (?:\d{1,2}(?::\d{2})?(?: ?[ap]\.?m\b\.?)?(?![\d.,]*\s*(?:%|percent\b))|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|noon|lunch(?:time)?|half (?:one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve))(?![\s-]+(?:of|ms|x|times|percent|points?|seconds?|minutes?|mins?|hours?|days?|weeks?|months?|years?)\b)\b|\b(?:after this|in a minute)\b/.wordBoundaryKind(.simple)
    private static let monthNames = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    private static let ordinalWords = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth", "sixteenth", "seventeenth", "eighteenth", "nineteenth", "twentieth"]
        + ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth"].map { "twenty \($0)" } + ["thirtieth", "thirty first"]
    private static let datePattern = /\b(?:(january|february|march|april|may|june|july|august|september|october|november|december) (?:the )?|(?:(sunday|monday|tuesday|wednesday|thursday|friday|saturday),? )?(the )?)(\d{1,2}(?=st|nd|rd|th)|(?:twenty[ -]|thirty[ -])?(?:first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|eleventh|twelfth|thirteenth|fourteenth|fifteenth|sixteenth|seventeenth|eighteenth|nineteenth|twentieth|thirtieth))(?:st|nd|rd|th)?\b(?: (?:of )?(january|february|march|april|may|june|july|august|september|october|november|december))?/.wordBoundaryKind(.simple)
}
