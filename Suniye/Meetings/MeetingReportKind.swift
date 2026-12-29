import Foundation

/// A question of Ask your meetings that asks for all items of one kind, of
/// one time or of the newest meetings: "What did we decide last week?",
/// "action items from January", "What is still open?". The sections of that
/// kind in the saved summaries answer it, and no model runs. A question for a
/// part of a kind, as "money amounts" or "the deadlines", is not one: only a
/// model can choose those items. English only.
struct MeetingReportKind: Equatable {
    enum Kind: Equatable {
        case decisions, tasks, openQuestions, datesAndNumbers

        /// The headings of the sections of this kind in the built-in templates.
        var sections: Set<String> {
            switch self {
            case .decisions: ["decisions"]
            case .tasks: MeetingActionItems.sectionNames
            case .openQuestions: ["open questions"]
            case .datesAndNumbers: ["dates and numbers"]
            }
        }
    }

    enum Owners: Equatable { case everyone, user, others }

    let kinds: [Kind]
    /// Of the tasks.
    let owners: Owners
    /// Only the tasks that are not checked as done: "What is still open?"
    let openOnly: Bool
    /// Nil for a question with no time: the newest meetings answer it.
    let interval: DateInterval?
    /// "last week", "1 – 31 December 2025".
    let phrase: String?
    /// "What changed?": the model answers when no summary lists a decision,
    /// because a stand-up has "Done" and a 1:1 has "Updates".
    var asksForChanges = false

    init?(in question: String, now: Date, calendar: Calendar) {
        guard question.count <= 200 else { return nil }
        let text = question.replacing(/\s+/, with: " ").replacing("’", with: "'").trimmingCharacters(in: .whitespaces)
        guard let (core, relation, time) = Self.time(in: text, now: now, calendar: calendar),
              let (kinds, owners, openOnly) = Self.kinds(of: core.lowercased()) else { return nil }
        let asksForChanges = core.lowercased().contains(/^what(?: has| have)? changed\b/)
        guard let time else {
            self.init(kinds: kinds, owners: owners, openOnly: openOnly, interval: nil, phrase: nil)
            self.asksForChanges = asksForChanges
            return
        }
        let today = calendar.startOfDay(for: now)
        guard time.days.lowerBound <= today else { return nil }
        // "Tasks this week" can be the work that is due this week.
        // "Tasks on Friday" can be the work of next Friday.
        let mayBeDue = today <= time.days.upperBound || time.isWeekday
        // "What did I promise to do today?" asks for the work of today, not
        // "agree to do in the last two weeks".
        let isDue = core.lowercased().contains(/\bto do\W*$/) && !["in", "during", "over", "from", "since"].contains(relation ?? "")
        guard !kinds.contains(.tasks) || !mayBeDue || !isDue && (relation == "from" || relation == "since" || core.lowercased().contains(Self.pastWords)) else { return nil }
        let last = relation == "since" ? today : min(time.days.upperBound, today)
        let end = calendar.date(byAdding: .day, value: 1, to: last) ?? last
        let style = Date.IntervalFormatStyle(date: .long, time: .omitted, calendar: calendar, timeZone: calendar.timeZone)
        self.init(kinds: kinds, owners: owners, openOnly: openOnly, interval: DateInterval(start: time.days.lowerBound, end: end), phrase: time.phrase ?? (time.days.lowerBound ..< last).formatted(style))
        self.asksForChanges = asksForChanges
    }

    private init(kinds: [Kind], owners: Owners, openOnly: Bool, interval: DateInterval?, phrase: String?) {
        self.kinds = kinds
        self.owners = owners
        self.openOnly = openOnly
        self.interval = interval
        self.phrase = phrase
    }

    /// The action items for a question to which the short request `wanted`
    /// replies "tasks". A word of openness keeps only the open items.
    init?(wanted reply: String, question: String, interval: DateInterval?, phrase: String?) {
        guard reply.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).wholeMatch(of: /(?:wants:\s*)?tasks/) != nil else { return nil }
        self.init(kinds: [.tasks], owners: .everyone, openOnly: question.contains(Self.openness), interval: interval, phrase: phrase)
    }

    private static let openness = /(?i)\b(?:still|open|pending|unresolved|outstanding|unfinished|waiting|yet|not|left)\b|n['’]t\b/

    /// The time holds `date`: it starts in the time.
    func holds(_ date: Date) -> Bool {
        interval.map { $0.start <= date && date < $0.end } ?? true
    }

    /// Of `meetings`, those of the time, newest first. With no time, those
    /// that a question with no subject reads.
    func meetings(of meetings: [MeetingLibraryMeeting], now: Date) -> [MeetingLibraryMeeting] {
        let newest = meetings.sorted { $0.startedAt > $1.startedAt }
        guard interval == nil else { return newest.filter { holds($0.startedAt) } }
        let recent = now.addingTimeInterval(-MeetingLibraryWriter.recentDays * 86_400)
        return newest.enumerated().filter { $0.offset < MeetingLibraryWriter.newestReads || $0.element.startedAt >= recent }.map(\.element)
    }

    /// The items of this kind in the saved summaries of `picked`, the
    /// meetings newest first, under the title and the day of each: no model
    /// runs. Nil for "What changed?" when no summary lists a decision.
    @concurrent
    func list(of picked: [MeetingLibraryMeeting], selfNames: Set<String>, calendar: Calendar, store: MeetingStore) async throws -> MeetingLibraryResult? {
        try Task.checkCancellation()
        guard !picked.isEmpty else {
            return MeetingLibraryResult(result: MeetingAnswerResult(sentences: [], unreadableTimes: 0), numbered: [], noMeetingsFrom: phrase, listsSummaryItems: true)
        }
        var listed: [MeetingAnswerResult.Sentence] = []
        var read: [UUID] = []
        var withNone = 0, unowned = 0
        for meeting in picked {
            let summary: String?
            do {
                summary = try await store.savedSummary(of: meeting.id)
            } catch {
                AppLogger.shared.log(.error, "meeting library list skips an unreadable summary: \(error.localizedDescription)")
                summary = nil
            }
            try Task.checkCancellation()
            guard let summary else { continue }
            read.append(meeting.id)
            let found = items(in: summary, selfNames: selfNames)
            unowned += found.unowned
            if found.all == 0 { withNone += 1 }
            let items = found.kinds.flatMap(\.items)
            guard !items.isEmpty else { continue }
            listed.append(MeetingAnswerResult.Sentence(text: "\(meeting.title), \(MeetingLibraryPrompt.day(meeting.startedAt, calendar: calendar)):", outcome: .summary(meeting.id), start: .line))
            listed += items.map { MeetingAnswerResult.Sentence(text: $0, outcome: .noLine, start: .item) }
        }
        guard !listed.isEmpty || !asksForChanges else { return nil }
        let text = Text(kind: self, meetings: picked.count, summaries: read.count, withNone: withNone, unowned: unowned)
        let line = { (text: String) in MeetingAnswerResult.Sentence(text: text, outcome: .noLine, start: .line) }
        let sentences = listed.isEmpty ? text.none.map(line) : [line(text.heading)] + listed + text.notes.map(line)
        return MeetingLibraryResult(result: MeetingAnswerResult(sentences: sentences, unreadableTimes: 0), numbered: read, listsSummaryItems: true)
    }

    /// The items of these kinds in `summary`.
    struct Found {
        /// Kind by kind.
        var kinds: [(kind: Kind, items: [String])]
        /// The items of the kinds before the owner filter.
        var all: Int
        /// The action items whose owner the filter cannot read.
        var unowned: Int
    }

    /// A summary calls the user "You" or by a name of `selfNames`, and other
    /// people by their names or "They".
    func items(in summary: String, selfNames: Set<String>) -> Found {
        var found = Found(kinds: [], all: 0, unowned: 0)
        for kind in kinds {
            let items = Self.items(of: kind, in: summary).filter { item in
                switch kind {
                case .openQuestions: !item.isDone
                case .tasks: !openOnly || !item.isDone
                case .decisions, .datesAndNumbers: true
                }
            }
            found.all += items.count
            let kept = items.filter { item in
                guard kind == .tasks, owners != .everyone else { return true }
                // "They" of a group call is not the user.
                let named = item.text.prefixMatch(of: Self.they) == nil ? MeetingOpenWork.owners(of: item.text, selfNames: selfNames) : [.person("they")]
                if named.isEmpty { found.unowned += 1 }
                return owners == .user ? named.contains(.user) : named.contains { $0 != .user }
            }
            // A summary of an older version can start an item with "Them will".
            found.kinds.append((kind, kept.map { $0.text.replacing(/^Them(?= \p{Ll})/, with: "They") }))
        }
        return found
    }

    /// The items of `kind` in `summary`. Action items are also the task lines
    /// of other sections, as in Open action items.
    private static func items(of kind: Kind, in summary: String) -> [MeetingSectionItem] {
        let listed = MeetingActionItems.sectionItems(named: kind.sections, in: summary)
        guard kind == .tasks else { return listed }
        let tasks = MeetingActionItems.uniqueItems(in: summary)
        let keys = Set(tasks.map(\.key))
        return tasks.map { MeetingSectionItem(text: $0.text, isDone: $0.isDone) } + listed.filter { !keys.contains(MeetingActionItems.key(of: $0.text)) }
    }

    private static let they = /(?i)(?:they|them)\b/

    // MARK: - The time

    private struct Time {
        let days: ClosedRange<Date>
        /// The words of a time that `MeetingDateWords` knows.
        let phrase: String?
        var isWeekday = false
    }

    /// The question without its one time and the words that tie the time to
    /// it, and "since" when that word does. The question itself when it names
    /// no time.
    private static func time(in question: String, now: Date, calendar: Calendar) -> (String, String?, Time?)? {
        // `MeetingDateWords` takes no "since": "since last week" runs to today.
        let isSince = question.contains(sinceWords)
        let text = question.replacing(sinceWords, with: "in ")
        let times = MeetingTime.all(in: text, now: now, calendar: calendar)
        let words = MeetingDateWords(in: text, now: now, calendar: calendar)
        if times.isEmpty, words == nil {
            // The newest meetings answer a question with no time.
            return (text.replacing(recently, with: "").replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespaces), nil, nil)
        }
        let found: (Range<String.Index>, Time)
        if let words, times.isEmpty, let range = text.range(of: words.pattern, options: [.regularExpression, .caseInsensitive]) {
            let last = calendar.date(byAdding: .second, value: -1, to: words.interval.end) ?? words.interval.end
            found = (range, Time(days: calendar.startOfDay(for: words.interval.start) ... calendar.startOfDay(for: last), phrase: isSince ? nil : words.phrase))
        } else if words == nil, times.count == 1, let days = times[0].days, times[0].isNearest {
            found = (times[0].range, Time(days: days, phrase: nil, isWeekday: times[0].kind == .weekday))
        } else {
            return nil
        }
        let masked = text.replacingCharacters(in: found.0, with: "<time>")
        guard let match = masked.firstMatch(of: timePhrase) else { return nil }
        let relation = isSince ? "since" : match.output.relation.map { $0.lowercased() }
        // "Jan's decisions" names a person.
        if times.first?.kind == .name, !["in", "during", "from", "since"].contains(relation ?? "") || match.output.0.contains("'") { return nil }
        let core = masked.replacingCharacters(in: match.range, with: " ").replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespaces)
        return (core, relation, found.1)
    }

    private static let sinceWords = #/(?i)\bsince (?=(?:yesterday|last week|last month)\b)/#
    private static let recently = #/(?i),? *\b(?:recently|lately|so far|in (?:the|our) (?:last|past) few (?:meetings|calls)|in (?:our )?recent (?:meetings|calls))\b/#

    /// The time with the words that tie it to the question: "from last
    /// week's calls", "in the meetings of January", "Since Monday,". Not
    /// "by", "before", "after", "until" or "for": the question then asks
    /// for work that is due or for another time.
    private static let timePhrase = #/(?i)(?:,\s*)?(?:\b(?:in|from|during|at|of) (?:the |our |my )?(?:meetings?|calls?) )?(?:\b(?<relation>from|in|during|of|on|at|over|since) )?(?:the )?<time>(?:'s?)?(?: (?:meetings?|calls?))?\s*,?/#

    // MARK: - The kinds

    /// The kinds, the owners and `openOnly` when `core` asks only for one or
    /// two kinds of items.
    private static func kinds(of core: String) -> ([Kind], Owners, Bool)? {
        let core = core.replacing(/[?!.\s]+$/, with: "").replacing(/^(?:(?:hey|hi|ok|okay|so|please|pls)[, ]+)+/, with: "")
        for (result, pattern) in verbs where core.wholeMatch(of: pattern) != nil {
            return result
        }
        guard let body = core.wholeMatch(of: form).map({ String($0.output.body) }) else { return nil }
        for (kind, pattern) in nouns where body.wholeMatch(of: pattern) != nil {
            guard !body.contains(/\b(?:you|your)\b/) else { return nil }
            let owners: Owners = if body.contains(/\b(?:my|i|me)\b/) { .user } else if body.contains(/\b(?:they|their)\b/) { .others } else { .everyone }
            return kind == .tasks || owners == .everyone ? ([kind], owners, false) : nil
        }
        return nil
    }

    /// The words that frame a request, around `body`.
    private static let form = #/(?:(?:hey|hi|ok|okay|so|please|pls|can you|could you|would you|can i|could i|can we|could we)(?: please)?[, ]+)*(?:(?:please )?(?:give|show|get|tell|send|list|bring|pull up)(?: me| us)?(?: a list of)? |(?:what|which) (?:are|were|was|is) |(?:were|was|are|is) there |(?:do|did) we have |i (?:need|want) |(?:a )?list of )?(?<body>.+?)(?:,? (?:please|pls|thanks|thank you))?/#

    private static let modifiers = "(?:(?:what|which) )?(?:(?:a|an|the|all|any|every|some|our|my|of|main|key|big|biggest|major|important|most important|new|final) )*"
    private static let tail = "(?: (?:that )?(?:came up|were (?:made|taken|reached|raised|asked|mentioned|given|set|agreed|agreed on|discussed|assigned|handed out)|was (?:made|taken|reached|raised|asked|mentioned|given|set|agreed|discussed|assigned)|did (?:we|i) (?:make|take|reach|have|get|agree on|raise|set)|(?:we|i|they) (?:made|took|reached|had|got|agreed on|raised|set)|got (?:made|assigned|raised|mentioned|asked|given|set)|(?:were|was) brought up|happened|(?:were|was) there))?"

    private static let nouns: [(Kind, Regex<AnyRegexOutput>)] = [
        (.decisions, "decisions?|agreements?|conclusions?"),
        (.tasks, "action (?:items?|points?)|tasks?|to[- ]?dos?|todos|follow[- ]?ups?|commitments?|promises|next steps|assignments?"),
        (.openQuestions, "(?:open|unanswered|unresolved|outstanding) questions?|open points"),
        (.datesAndNumbers, "numbers|figures|dates and numbers|numbers and dates"),
    ].map { kind, noun in (kind, try! Regex("\(modifiers)(?:\(noun))\(tail)")) }

    private static let pastWords = #/\b(?:did|was|were|got|came|promised|agreed|took|assigned|made|had|said|raised|mentioned|given|decided|committed)\b/#

    /// Who decides for the meeting: a decision has no owner in a summary.
    private static let group = "(?:we|people|everyone|everybody|the team|anyone)"
    private static let verbs: [(([Kind], Owners, Bool), Regex<AnyRegexOutput>)] = [
        (([.openQuestions], .everyone, true), "(?:what|which) questions (?:are|were|is) (?:still )?(?:open|unresolved|unanswered)"),
        (([.decisions], .everyone, false), "(?:what|which things) (?:did|have|had) \(group) (?:decided?|agreed? (?:on|upon)|agreed?|settled? on|concluded?)|what (?:was|were|got|has been|have been) (?:decided|agreed(?: on)?|settled(?: on)?)|did \(group) (?:decide|agree on|settle on|agree) (?:on )?anything(?: (?:important|new|big|major|else))?|what(?: has| have)? changed|(?:was|has) anything (?:been )?(?:decided|agreed)"),
        (([.tasks], .everyone, false), "who (?:promised|committed to|agreed to do|took on|is doing|was doing|got) what(?: to whom)?|what (?:was|were|got) (?:assigned|promised|handed out)"),
        (([.tasks], .others, false), "what (?:did|have) (?:other people|others|the others|everyone else|they|people) (?:promised?(?: to do)?|agreed? to do|commit(?:ted)? to|say they(?:'d| would) do|take on|took on)"),
        (([.tasks], .user, false), "what (?:did|have) i (?:promised?(?: to do)?|agreed? to do|commit(?:ted)? to|say i(?:'d| would) do|take on|took on)(?: people)?"),
        (([.openQuestions], .everyone, true), "(?:what(?:'s| is| was)|whats) (?:still )?unanswered"),
        (([.openQuestions, .tasks], .everyone, true), "(?:what(?:'s| is| was)|whats) (?:still )?(?:open|unresolved)|(?:is|was) (?:anything|something) (?:still )?(?:open|unresolved)|anything (?:still )?(?:open|unresolved)"),
    ].map { result, pattern in (result, try! Regex(pattern)) }

    /// The words of a list of one kind.
    struct Text {
        let kind: MeetingReportKind
        /// The meetings of the time, those with a saved summary, those whose
        /// summary has no item of the kind, and the action items whose owner
        /// the filter cannot read.
        let meetings: Int, summaries: Int, withNone: Int, unowned: Int

        /// "Decisions in the summaries of 5 meetings from last week:"
        var heading: String {
            "\(label) in the \(scope):"
        }

        /// "summaries of 5 meetings from last week", "summaries of your 10 newest meetings".
        private var scope: String {
            guard let phrase = kind.phrase else {
                let newest = meetings == 1 ? "your newest meeting" : "your \(meetings) newest meetings"
                guard summaries < meetings else { return (meetings == 1 ? "summary of " : "summaries of ") + newest }
                return (summaries == 1 ? "summary of 1 of " : "summaries of \(summaries) of ") + newest
            }
            return "\(summaryWords(summaries)) from \(phrase)"
        }

        /// The lines when no summary has an item of the kind.
        var none: [String] {
            let summaryLine = summaries == 0 ? [] : ["Found no listed \(noun) in the \(scope)."]
            return summaryLine + ownerless + unread
        }

        var notes: [String] {
            (withNone == 0 ? [] : ["Found none listed in \(withNone) other \(withNone == 1 ? "summary" : "summaries")."]) + ownerless + unread
        }

        /// "2 action items do not say who does them. They can be yours."
        private var ownerless: [String] {
            guard unowned > 0 else { return [] }
            let whose = kind.owners == .user ? "yours" : "work of other people"
            return [unowned == 1 ? "1 action item does not say who does it. It can be \(whose)." : "\(unowned) action items do not say who does them. They can be \(whose)."]
        }

        private var unread: [String] {
            let count = meetings - summaries
            return count == 0 ? [] : ["No summary was read for \(count) \(count == 1 ? "meeting" : "meetings")."]
        }

        /// "Your action items", "Open questions and open action items".
        private var label: String {
            guard kind.owners != .user else { return "Your " + names }
            return names.prefix(1).uppercased() + names.dropFirst() + (kind.owners == .others ? " of other people" : "")
        }

        /// "action items of yours", "decisions".
        private var noun: String {
            names + (kind.owners == .user ? " of yours" : kind.owners == .others ? " of other people" : "")
        }

        private var names: String {
            kind.kinds.map { kind -> String in
                switch kind {
                case .decisions: "decisions"
                case .tasks: self.kind.openOnly ? "open action items" : "action items"
                case .openQuestions: "open questions"
                case .datesAndNumbers: "dates and numbers"
                }
            }.joined(separator: " and ")
        }

        private func summaryWords(_ count: Int) -> String {
            count == 1 ? "summary of 1 meeting" : "summaries of \(count) meetings"
        }
    }
}
