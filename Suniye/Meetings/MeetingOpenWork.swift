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

    /// "today": in the time; "by Friday": up to its end; "before Friday": up
    /// to its start; "overdue": before today; "upcoming": from today on, in
    /// the time if there is one; "was due last week": in a time that ended
    /// before today, done items too unless `openOnly`.
    enum Due: Hashable, Sendable {
        case within(Time), by(Time), before(Time), overdue, upcoming(Time?)
        case passed(Time, openOnly: Bool)

        var isPassed: Bool {
            if case .passed = self { true } else { false }
        }

        /// The list holds the done items of the time too.
        var includesDone: Bool {
            if case .passed(_, openOnly: false) = self { true } else { false }
        }
    }

    /// Whose open items the question asks for.
    enum Whose: Hashable, Sendable {
        case everyone
        /// The items that name one of these owners.
        case owners(Set<Owner>)
        /// The items of people who are not the user.
        case others

        init(_ owners: Set<Owner>) {
            self = owners.isEmpty ? .everyone : .owners(owners)
        }

        /// True when an item of `owners` is one that the question asks for;
        /// nil when the item does not say. `other`: the one other person of
        /// a call, whom "They" names. "They" is never the user.
        func holds(_ owners: ItemOwners, other: String?) -> Bool? {
            switch (self, owners) {
            case (.everyone, _), (.others, .they): true
            case let (.owners(wanted), .they):
                if let other {
                    wanted.contains(.person(other))
                } else {
                    wanted.contains { $0 != .user } ? nil : false
                }
            case (_, .unnamed): nil
            case let (.owners(wanted), .named(named)): !named.isDisjoint(with: wanted)
            case let (.others, .named(named)): named.contains { $0 != .user }
            }
        }
    }

    /// Who does an action item, as its summary says it.
    enum ItemOwners: Equatable, Sendable {
        case named(Set<Owner>)
        /// "They will review the draft": the other people of the meeting.
        case they
        case unnamed
    }

    let whose: Whose
    let due: Due?
    let meetings: Time?
    let titles: [String]?
    /// "List all action items": "all" or "every" with no word such as
    /// "open" and no due time.
    let asksEveryItem: Bool

    /// Nil when the question does not ask for a list of open work, or names
    /// something that the list cannot filter by. `names`: the lowercased first
    /// names of the people of the meetings; `selfNames`: those of the user.
    init?(question: String, names: Set<String>, titles: [String], selfNames: Set<String> = []) {
        guard Self.mayAsk(question) else { return nil }
        let q = Self.normalized(question)
        if let whose = Self.askedWork(q) {
            self.whose = whose
            self.due = nil
            self.meetings = nil
            self.titles = nil
            asksEveryItem = false
            return
        }
        if let deadlines = Self.deadlines(q) {
            let words = deadlines.owners.filter { $0 != "the" }
            // "my deadlines for Tom" and "our deadlines for Tom" name two parties.
            guard words.count < 2, let owners = Self.owners(words.first, names: names, selfNames: selfNames) else { return nil }
            self.whose = Whose(owners)
            self.due = deadlines.due
            self.meetings = nil
            self.titles = nil
            asksEveryItem = false
            return
        }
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
            // "the Monday meetings" can be a weekly meeting, not one Monday.
            guard kind != .weekday || match.output.2 != nil || s[match.range.upperBound...].prefixMatch(of: Self.pluralMeetings) == nil else { return nil }
            // "since Monday", "after today", "yesterday and today": no one time.
            let joined = previous.map { ["and", "or", "since"].contains($0) || ($0 == "after" && !isMeetingPhrase) } == true
            // "before Friday's meeting": the list does not know when that meeting starts.
            guard before != "since", !joined, !isMeetingPhrase || !["due", "by", "before", "until", "till"].contains(before ?? "") else { return nil }
            // "due at the end of the week" and "due on Friday" name the due day.
            let dueAt = ["on", "at"].contains(before) && previous == "due"
            // "my tasks today" with a meeting named "Weekly Tasks": the work noun, not the title.
            let head = s[..<match.range.lowerBound]
            let afterWork = head.matches(of: Self.workNoun).last.map { head[$0.range.upperBound...].allSatisfy(\.isWhitespace) } == true
            let forDue = before.map(["due", "by", "before", "until", "till", "for"].contains) == true || dueAt
            let picksMeetings = !dueAt && (before.map(["from", "in", "during", "at", "of"].contains) == true || isMeetingPhrase)
                || !forDue && (isPast || offset < 0 && kind != .weekday || previous.map { Self.meetingWords.contains($0) || titleWords.contains($0) && !afterWork } == true)
            if picksMeetings {
                guard meetings == nil, offset <= 0 || kind == .weekday else { return nil }
                meetings = Time(kind: kind, offset: offset)
            } else {
                guard due == nil else { return nil }
                let time = Time(kind: kind, offset: offset)
                due = switch before {
                case "by", "until", "till": .by(time)
                // "before end of day" is by its end.
                case "before": s[match.range].contains(Self.endOf) ? .by(time) : .before(time)
                default: .within(time)
                }
            }
            let tag = picksMeetings ? "P" : kind == .week && s[match.range].contains("end of") ? "E" : "D"
            s.replaceSubrange(match.range, with: " \(before.map { "\($0) " } ?? "")\(tag) ")
        }
        if s.contains(Self.late) {
            guard due == nil else { return nil }
            due = .overdue
            s = s.replacing(Self.late, with: " L ")
        }
        // "What was due last week?", "tasks due yesterday": a due time that ended.
        let wasDue = q.contains(Self.wasDue)
        if case let .within(time) = due, time.kind == .weekday ? wasDue : time.offset < 0 {
            due = .passed(time, openOnly: q.contains(Self.openStatus) || q.contains(Self.notDoneWork))
        } else if wasDue {
            return nil
        }
        guard !s.contains(Self.deadlineWord) else { return nil }
        // "this meeting" and "about shipping" name what the list cannot pick.
        guard !q.contains(Self.oneMeeting), !q.contains(Self.subject) else { return nil }
        // Only "not done" and its forms may deny: "not assigned to me", "not
        // due today" and "except Tom" ask for what the list leaves out.
        let denies = q.replacing(Self.notDoneWork, with: " ").split(separator: " ").contains { Self.negations.contains(String($0)) || $0.hasSuffix("n't") }
        guard !denies else { return nil }
        s = s.replacing(Self.workNoun, with: " W ")
        // "all action items from last week" asks for the done ones too.
        let asksEveryItem = due == nil && s.contains(Self.everyItem) && !q.contains(Self.duty) && !q.contains(Self.stillOpen) && !q.contains(Self.openWord) && !q.contains(Self.notDoneWork)
        guard meetings == nil || !asksEveryItem else { return nil }
        // "haven't I done" keeps its owner.
        s = s.replacing(Self.notDoneWork) { match in " N " + match.output.split(separator: " ").filter { Self.userWords.contains(String($0)) || Self.groupWords.contains(String($0)) }.joined(separator: " ") + " " }
        // A name next to other words can be the receiver of the work: "What
        // did I promise Tom?" has no owner Tom.
        for (index, word) in words.enumerated() where names.contains(word) {
            let previous = index > 0 ? words[index - 1] : ""
            let following = index + 1 < words.count ? words[index + 1] : ""
            let assignedTo = previous == "to" && index > 1 && words[index - 2] == "assigned"
            guard assignedTo || !Self.receivers.contains(previous) else { return nil }
            guard index == 0 || assignedTo || Self.ownerBefore.contains(previous) || ["and", "has", "supposed"].contains(following) else { return nil }
        }
        // "my team", "Tom's people": the list cannot tell who is in a group.
        for (word, following) in zip(words, words.dropFirst()) where Self.groupNouns.contains(following) {
            guard !Self.userWords.contains(word), !names.contains(word.replacing(Self.possessive, with: "")) else { return nil }
        }
        var owners: Set<Owner> = []
        var rest: [String] = []
        // "Tom's standup", "my standup": the list cannot pick the meetings of a person.
        for index in words.indices.dropLast() where titleWords.contains(words[index + 1]) && words[(index + 1)...].joined(separator: " ").prefixMatch(of: Self.workNoun) == nil {
            let word = words[index]
            guard !["my", "our"].contains(word), !word.contains(Self.possessive) || !names.contains(word.replacing(Self.possessive, with: "")) else { return nil }
        }
        // "What do I need to do for Tom?", "What does Tom need me to handle?":
        // one owner does the work, the other gets it or asks for it.
        let isOwner = { (word: String) in Self.userWords.contains(word) || names.contains(word.replacing(Self.possessive, with: "")) }
        if let receiver = words.indices.dropLast().first(where: { Self.asksOwner.contains(words[$0]) && isOwner(words[$0 + 1]) }), words[..<receiver].contains(where: isOwner) {
            return nil
        }
        // The question with its parts marked: O an owner, G a group, D a due
        // time, E the end of a week, P a time of meetings, L "overdue", W a work noun, N a "not
        // done" phrase, M a title word. A time keeps its word: "by D", "from P".
        var shape: [String] = []
        for word in s.split(separator: " ").map(String.init) {
            let token = word.replacing(Self.possessive, with: "")
            let owns = word != token ? "'s" : ""
            if Self.userWords.contains(token) {
                owners.insert(.user)
                shape.append(Self.userPossessives.contains(token) ? "O's" : "O")
            } else if names.contains(token) {
                // No item names May: "May: book the room" has no owner.
                guard !Self.notOwners.contains(token) else { return nil }
                owners.insert(selfNames.contains(token) ? .user : .person(token))
                shape.append("O" + owns)
            } else if Self.pronouns.contains(token) {
                return nil
            } else if Self.shapeTags.contains(token) {
                shape.append(token)
            } else if Self.groupWords.contains(token) {
                shape.append("G" + owns)
            } else if Self.frame.contains(token) {
                shape.append(word)
            } else {
                rest.append(token)
                shape.append("M")
            }
        }
        // "What do Tom and I have to do together?": the list cannot pick shared work.
        guard owners.count < 2 || !q.contains(Self.together) else { return nil }
        // "What have I assigned to Tom?": the list cannot tell who gave the work.
        guard !q.contains(Self.handedOver) || q.contains(Self.assignedTo) && owners.count == 1 else { return nil }
        // "my meetings" names no owner: "What is still open across all my meetings?"
        let myMeetings = q.matches(of: Self.myMeetings).count
        if myMeetings > 0, myMeetings == words.filter(Self.userWords.contains).count {
            owners.remove(.user)
        }
        // "from the shipping meeting": the word before a meeting word names it.
        for (index, word) in words.enumerated().dropFirst() where Self.meetingWords.contains(word) {
            let qualifier = words[index - 1].replacing(Self.possessive, with: "")
            // "Tom's meeting": the list cannot pick the meetings of a person.
            guard !names.contains(qualifier) else { return nil }
            if !Self.qualifiesNoMeeting.contains(qualifier), !Self.meetingWords.contains(qualifier), !Self.userWords.contains(qualifier) {
                rest.append(qualifier)
            }
        }
        let named = rest.isEmpty ? [] : titles.filter { title in
            let words = Self.titleWords(of: title)
            return rest.allSatisfy { words.contains($0) || $0.hasSuffix("s") && words.contains(String($0.dropLast())) }
        }
        // "the planning call" with "Release planning" and "2.4 planning": no one title.
        guard rest.isEmpty || Set(named).count == 1 && Self.picksMeeting(before: rest, in: words) else { return nil }
        let joined = shape.joined(separator: " ").replacing(/M(?: M)*/, with: "M")
        guard Self.forms.contains(where: { joined.wholeMatch(of: $0) != nil }) else { return nil }
        self.whose = Whose(owners)
        self.due = due
        self.meetings = meetings
        self.titles = rest.isEmpty ? nil : Set(named).sorted()
        self.asksEveryItem = asksEveryItem
    }

    /// The reading of `question`, off the main actor: the owners of all the
    /// items of a library are names too.
    @concurrent
    static func read(_ question: String, items: [String], names: Set<String>, titles: [String], selfNames: Set<String>) async -> MeetingOpenWork? {
        var names = names.union(selfNames)
        for item in items {
            if case let .named(owners) = itemOwners(of: item, selfNames: selfNames) {
                for case let .person(name) in owners {
                    names.insert(name)
                }
            }
        }
        return MeetingOpenWork(question: question, names: names, titles: titles, selfNames: selfNames)
    }

    /// The title follows a word that picks meetings: "from the standup",
    /// "in release planning", "after the design review". "for the release"
    /// and "pending reviews" name a subject.
    private static func picksMeeting(before rest: [String], in words: [String]) -> Bool {
        guard var index = words.firstIndex(where: { word in
            let word = word.replacing(possessive, with: "")
            return rest.contains(word) || rest.contains(word + "s")
        }) else { return false }
        index -= 1
        while index >= 0, titleLead.contains(words[index]) || words[index].contains(possessive) {
            index -= 1
        }
        return index >= 0 && titlePicks.contains(words[index])
    }

    private static func titleWords(of title: String) -> Set<String> {
        Set(title.lowercased().split(separator: /[^\w'-]+/).flatMap { part in
            let word = String(part).replacing(possessive, with: "")
            return [word, word.replacing("-", with: "")]
        })
    }

    private static func normalized(_ question: String) -> String {
        question.lowercased().replacing("\u{2019}", with: "'").replacing(/[?!.,;:"()]/, with: " ").replacing(/\s+/, with: " ")
            .trimmingCharacters(in: .whitespaces).replacing(opening, with: "", maxReplacements: 1)
    }

    /// The question names more than one meeting: "across all my meetings",
    /// "from my calls". The page of one meeting does not answer it.
    static func namesMeetings(_ question: String) -> Bool {
        let q = normalized(question)
        return q.contains(meetingsWord) || q.contains(myMeetings)
    }

    /// A first check of the words, before the names and titles are read.
    static func mayAsk(_ question: String) -> Bool {
        let q = normalized(question)
        if askedWork(q) != nil || deadlines(q) != nil {
            return true
        }
        guard q.prefixMatch(of: oneFact) == nil, q.prefixMatch(of: yesNo) == nil || q.prefixMatch(of: yesNoList) != nil, q.contains(workNoun) || q.contains(duty),
              !q.contains(owesSomeone), !q.contains(doneWork) || q.contains(notDone), !q.contains(otherTime)
        else { return false }
        let tokens = q.split(separator: " ").map(String.init)
        let past = tokens.contains { ["did", "was", "were", "had"].contains($0) || $0.hasSuffix("ed") && !["need", "needed", "owed"].contains($0) }
        return !past || !takenOn.isDisjoint(with: tokens) || q.contains(stillOpen) || q.contains(wasDue)
    }

    /// A question for the coming deadlines, in one of its whole forms: "any
    /// deadlines coming up", "When is the next deadline?", "What is due
    /// soon?", "Tom's deadlines this week"; or for the missed ones: "Which
    /// deadlines did we miss?". It names no meeting, title or past time.
    /// `owners`: the words that name whose deadlines they are.
    private static func deadlines(_ q: String) -> (owners: [String], due: Due)? {
        if let match = q.wholeMatch(of: missedDeadlines) {
            return (match.output.1.map { [String($0)] } ?? [], .overdue)
        }
        for form in deadlineForms {
            guard let match = q.wholeMatch(of: form) else { continue }
            let owners = ["owner", "for"].compactMap { match.output[$0]?.substring.map(String.init) }
            guard let time = match.output["time"]?.substring else { return (owners, .upcoming(nil)) }
            let words = time.split(separator: " ").filter { $0 != "on" }.joined(separator: " ")
            let found: Time? = switch words {
            case "today": Time(kind: .day, offset: 0)
            case "tomorrow": Time(kind: .day, offset: 1)
            case "this week": Time(kind: .week, offset: 0)
            case "next week": Time(kind: .week, offset: 1)
            default: weekdayNames.firstIndex(of: words).map { Time(kind: .weekday, offset: $0 + 1) }
            }
            return found.map { (owners, .upcoming($0)) }
        }
        return nil
    }

    /// A question for the open work of the user or of other people in one of
    /// its whole forms, with no work noun: "did i forget anything", "What did
    /// they ask me to do?", "Who owes me something?". It names no time,
    /// person, title or subject. The list tells who does an item, not to whom
    /// it is owed.
    private static func askedWork(_ q: String) -> Whose? {
        if q.wholeMatch(of: askedOfUser) != nil {
            return .owners([.user])
        }
        if q.wholeMatch(of: owedToUser) != nil {
            return .others
        }
        return q.wholeMatch(of: toFollowUp) != nil ? .everyone : nil
    }

    /// Not "what did i forget": it can ask what the user forgot to say.
    private static let askedOfUser = /what (?:did|have|has) (?:they|people|others|everyone|the team|anyone) (?:ask|asked) me to do|what (?:was|have) i (?:been )?asked to do|what (?:do|does) (?:they|people|others|everyone|the team) (?:want|need|expect) me to do|(?:did|have) i (?:forget|forgot|forgotten) (?:anything|something)(?: to do)?|(?:did|have) i (?:forget|forgot|forgotten) to follow up(?: on (?:anything|something))?|anything i (?:forgot|forgot to do|forgot to follow up on)|what did i forget to do|what do i (?:still )?(?:need|have) to follow up on|what (?:still )?needs my follow-?up|(?:what|anything) (?:do )?i (?:still )?owe (?:people|anyone|everyone|others|the team)/
    /// Not "what am i waiting for": it can ask for a blocker, such as an
    /// approval. Not "us": the list cannot tell who is in it.
    private static let owedToUser = /who am i (?:still )?waiting (?:on|for)(?: to get back to me)?|who (?:still )?owes me(?: anything| something)?|what (?:do|does) (?:people|others|the others|they|everyone) (?:still )?owe me|what(?: is|'s) (?:still )?owed to me|who (?:still )?(?:has|needs) to get back to me/
    private static let toFollowUp = /(?:things|stuff|anything|everything) (?:still )?to follow up(?: on)?/

    /// Nil when `word` names someone whose items the list cannot pick.
    private static func owners(_ word: String?, names: Set<String>, selfNames: Set<String>) -> Set<Owner>? {
        guard let word, !["our", "we", "us", "everyone", "the team"].contains(word) else { return [] }
        if ["my", "i", "me"].contains(word) {
            return [.user]
        }
        let name = word.replacing(possessive, with: "")
        guard names.contains(name), !notOwners.contains(name) else { return nil }
        return [selfNames.contains(name) ? .user : .person(name)]
    }

    /// "Which deadlines did we miss?", "What deadlines have passed?": the
    /// open items that are overdue. A done item missed no due day that the
    /// list can see.
    private static let missedDeadlines = /(?:which|what) (?:deadlines?|due dates?) (?:(?:did|have|has) (the team|\w+) (?:miss|missed)|(?:have |has |are |is )?passed)/

    private static let deadlineForms: [Regex<AnyRegexOutput>] = {
        let deadline = "(?:deadlines?|due dates?)"
        let whose = #"(?:all )?(?:(?<owner>the|my|our|\w+'s) )?"#
        // "for me", "for Arjun", "please"
        let tail = #"(?: for (?<for>me|us|everyone|the team|\w+))?(?: please| pls| plz)?"#
        let has = #"(?:do|does) (?<owner>\w+) have"#
        let what = "(?:what are|what're|what's|whats|what is) "
        let time = #"(?<time>today|tomorrow|this week|next week|(?:on )?(?:sunday|monday|tuesday|wednesday|thursday|friday|saturday))"#
        let forms = [
            // "deadlines this week", "what deadlines do I have tomorrow"
            "(?:\(what)|any |are there any )?\(whose)(?:upcoming )?\(deadline) (?:due |for )?\(time)",
            "(?:what|which) \(deadline) \(has) (?:due )?\(time)",
            // "any deadlines coming up", "are there any upcoming deadlines"
            "(?:are there |is there )?any (?:upcoming \(deadline)|\(deadline) (?:coming up|ahead))\(tail)",
            "\(has) any (?:upcoming \(deadline)|\(deadline) coming up)",
            "(?:\(what))?\(whose)(?:upcoming \(deadline)|\(deadline) (?:coming up|ahead))\(tail)",
            "(?:what|which) \(deadline) (?:\(has)|are) coming up\(tail)",
            // "When is the next deadline?", "my next deadline"
            "(?:\(what)|when is |when's |whens |when are )?\(whose)next \(deadline)\(tail)",
            // "What is due soon?", "what's due next"
            "(?:what's|whats|what is|what are|anything|is anything|is there anything|which tasks are|which action items are) (?:coming )?due (?:soon|next)",
            // "What are the deadlines?", "are there any deadlines"
            "(?:\(what))?\(whose)\(deadline)\(tail)",
            "(?:are there |is there )?any \(deadline)\(tail)",
            "\(has) any \(deadline)",
        ]
        return forms.map { try! Regex($0) }
    }()

    private static let opening = /^(?:(?:ok(?:ay)?|so|um+|uh+|hey|hi|right|well|and|quick question|quick one|summarize|summarise|sum up|recap|can you|could you|would you|please|tell me|remind me|i need to know|i want to know|i'd like to know|let me know|show me|give me|list|i wonder)\b[ ,]*)+/.wordBoundaryKind(.simple)
    private static let oneFact = /^(?:who|whom|whose|why|how|when|where)\b(?! (?:has|have|still has|still have) (?:open|any|unfinished))/.wordBoundaryKind(.simple)
    private static let yesNo = /^(?:did|does|do|is|are|was|were|has|have|had|will|can|could|should|would|am)\b/.wordBoundaryKind(.simple)
    private static let yesNoList = /^(?:is there|are there|do (?:i|we|you) have)\b/.wordBoundaryKind(.simple)
    private static let workNoun = /\b(?:tasks?|to-?dos?|to dos|to do list|action i\w+|action points?|follow-?ups?|follow ups?|next steps?|open items?|homework|assignments?|deliverables?|checklist|unchecked(?: boxes| items)?)\b/.wordBoundaryKind(.simple)
    private static let duty = /\b(?:have to|has to|need to|needs to|must|should|supposed to|owes?|promised?|committed to|commit to|agree to|assigned to|pending|outstanding|overdue|due|left|on \w+(?:'s)? plate|behind on|(?:i|he|she|they|we)'d do|on the hook|isn't done|haven't done|picked up|look into|late)\b/.wordBoundaryKind(.simple)
    private static let stillOpen = /\b(?:unfinished|unchecked|yet)\b/.wordBoundaryKind(.simple)
    private static let doneWork = /\b(?:done|finished|closed|completed|checked off|ticked off|resolved|(?:is|are|was|were|be|been|already|now|marked|all) complete)\b/.wordBoundaryKind(.simple)
    private static let notDone = /\b(?:not|isn't|aren't|haven't|hasn't|never|yet)\b|\bget(?:ting)? (?:\w+ )?done\b/.wordBoundaryKind(.simple)
    private static let owesSomeone = /\bowe[sd]? (?:him|her|them|the|my|our|his|their|you|us|me)\b|\bneeds? from\b|\bwants? from\b|\bwaiting (?:on|for)\b|\bget back to\b/.wordBoundaryKind(.simple)
    private static let meetingAfter = #/ (?:(?!from |in |of |at |during |on |for |by )\w+ )?(?:meetings?|calls?|sessions?|standups?|syncs?|reviews?|check-ins?|one-to-ones?|1:1s?)\b/#.wordBoundaryKind(.simple)
    private static let meetingsWord = /\b(?:meetings|calls|sessions|standups|syncs|conversations|chats|summaries)\b/.wordBoundaryKind(.simple)
    private static let pluralMeetings = #/ (?:meetings|calls)\b/#.wordBoundaryKind(.simple)
    /// "all action items", "every one of Tom's tasks", after the work nouns are W.
    private static let everyItem = /\b(?:all|every)(?:\s+(?:of|the|my|our|your|one|\S+'s))*\s+W\b/.wordBoundaryKind(.simple)
    private static let openWord = /\b(?:open|still|remaining)\b/.wordBoundaryKind(.simple)
    private static let myMeetings = /\bmy (?:\w+ )?(?:meetings?|calls?|calendar|notes|summar(?:y|ies)|day|week)\b/.wordBoundaryKind(.simple)
    /// Times that the list does not read: "tonight", "this morning", "end of the month", "the last 3 calls".
    private static let otherTime = /\b(?:tonight|(?:this|last|next|yesterday|today|tonight|tomorrow|tommorow|tomorow|tmrw)(?:'s)? (?:morning|afternoon|evening|night|month|quarter|year|weekend)|end of (?:the )?(?:month|quarter|year)|(?:last|latest|previous|most recent)(?: \w+)? (?:meetings?|calls?|sessions?|conversations?|chats?))\b/.wordBoundaryKind(.simple)
    private static let oneMeeting = /\b(?:this|that|the|our) (?:meeting|call|session|conversation|chat|sync)\b/.wordBoundaryKind(.simple)
    private static let subject = /\b(?:about|regarding|concerning|related to|with respect to)\b/.wordBoundaryKind(.simple)
    /// The owner gets the work: "assigned to Tom", "what have I been assigned".
    private static let assignedTo = /\b(?:assigned|given|handed) to\b|\b(?:been|get|got|getting) (?:assigned|given|handed)\b/.wordBoundaryKind(.simple)
    private static let handedOver = /\b(?:assign(?:s|ed)?|gave|give[ns]?|handed|delegated?)\b/.wordBoundaryKind(.simple)
    private static let negations: Set<String> = ["not", "no", "never", "except", "besides", "excluding", "than", "apart", "but", "without", "cannot", "nobody", "noone", "none"]
    /// "haven't done", "isn't finished yet", "not yet done". The list cannot
    /// tell work that started from work that did not.
    private static let notDoneWork = /\b(?:not|never|\w+n't)(?: (?:yet|i|we|you|they|he|she|it|been|being|got|really|even))* (?:done|finished|complete|completed|closed(?: out)?|checked off|ticked off)\b/.wordBoundaryKind(.simple)
    private static let endOf = /\b(?:end of|eod)\b/.wordBoundaryKind(.simple)
    /// Words before "meeting" that name no meeting: "all my meetings", "yesterday's call".
    private static let qualifiesNoMeeting: Set<String> = titleLead.union(["all", "every", "any", "these", "those", "some", "both", "each", "other", "your", "their", "today", "yesterday", "tomorrow", "week", "weeks", "across", "for", "to", "with", "by"]).union(titlePicks).union(weekdayNames)
    private static let titlePicks: Set<String> = ["from", "in", "of", "after", "during", "at", "on"]
    /// Words between a pick word and a title: "from the", "from last week's".
    private static let titleLead: Set<String> = ["the", "our", "my", "this", "that", "last", "next"]
    private static let possessive = /['’]s$/
    private static let shapeTags: Set<String> = ["D", "E", "P", "L", "W", "N"]
    private static let userPossessives: Set<String> = ["my", "mine"]
    /// The complete forms of a question that the list answers, over the
    /// marked question. Each form fixes who does the work and what each time
    /// belongs to. Any other question goes to the model.
    private static let forms: [Regex<AnyRegexOutput>] = {
        let subject = #"(?:the )?(?:O(?: and O)*|G)"#
        let aux = #"(?:do|does|did|am|is|are|was|were|have|has|will|would|can|could|should|must)"#
        let need = #"(?:have to|has to|have got to|need to|needs to|must|should|ought to|got to|gotta|supposed to)"#
        let doing = #"(?:do|finish|get done|handle|complete|wrap up|work on|be working on)"#
        // E: "the end of the week", which is no whole week.
        let due = #"(?:(?:due |due on |due at |due by |due before |by |before |until |till |on |for )D|(?:due by |due before |by |before |until |till )E|L)"#
        let dueTime = #"(?:(?:due |due on |due at |due by |due before |by |before |until |till |on |for )?D|(?:due by |due before |by |before |until |till )E|L)"#
        let meetings = #"(?: meetings?)"#
        // "at", "in" and "during" before a time pick meetings only before a meeting word.
        let meetingTime = #"(?:(?:from |of )?P(?: M)?"# + meetings + #"?|(?:in |at |during )P(?: M)?"# + meetings + ")"
        let title = #"(?:from|in|of|during|at) (?:the |O's |G's |G )?M(?: meetings?| calls?| summary| notes)?(?! (?:on )?D\b)"#
        let tailWords = title + #"|(?:from|across) (?:G |O's |G's )?meetings|still|right now|please|now|yet"#
        let tail = #"(?: (?:"# + dueTime + "|" + meetingTime + "|" + tailWords + "))*"
        // A time after "promise to do" can belong to either verb.
        let plainTail = "(?: (?:(?:by |before |until |till )[DE]|(?:from |of )P(?: M)?" + meetings + "?|(?:in |at |during )P(?: M)?" + meetings + "|" + tailWords + "))*"
        let work = #"(?:(?:the|any|every|O's|G's)\s|"# + subject + #" (?:any )?)?(?:(?:open|remaining|outstanding|pending|unfinished|unchecked|L) )?(?:W(?: (?:list|items))?|items)"#
        let show = #"(?:(?:show|list|what are|what's|whats|wat r|which are|pull up|pull together)(?: G)? )"#
        let forms = [
            // "what does Tom have to do this week", "what must I finish today"
            #"(?:what|which W) (?:"# + aux + " )?" + subject + #" (?:still )?(?:"# + need + #" )?(?:still )?"# + doing + tail,
            // "what's left for me to do today"
            #"(?:what's|whats|what is) (?:still )?left for "# + subject + " to " + doing + tail,
            // "Tom's tasks", "my open action items from the standup"
            show + "?" + work + tail,
            // "which tasks are due today", "which tasks are still open"
            // "which tasks from last week are still open"
            #"(?:which|what) (?:of O's |of P )?W(?: (?:from |of )P(?: M)?"# + meetings + #"?)? (?:are|is) (?:still )?(?:open|remaining|outstanding|pending|unfinished|unchecked|still W|N yet|N|"# + due + ")" + tail,
            // "which tasks were due yesterday", "what was due last week": a passed due time only.
            #"(?:which W|what W|what|anything) (?:was|were) "# + due + tail,
            // "which tasks haven't I done yet"
            #"(?:which|what) W N "# + subject + tail,
            // "what tasks does Tom have"
            #"(?:which|what) W (?:do|does) "# + subject + #" (?:still )?have(?: open)?"# + tail,
            // "what's due today", "anything overdue"
            #"(?:what's|whats|what is|what are|anything|everything|things|is there anything|are there any W) (?:still )?"# + due + tail,
            // "what should be ready today"
            #"what (?:should|must|has to|needs to|is supposed to) be (?:ready|done|finished) (?:(?:by |before |until |till |on |for )?D)"# + tail,
            // "what's on my plate this week"
            #"(?:what's|whats|what is|anything) (?:still |left )?on O's (?:plate|W(?: list)?)"# + tail,
            // "what's pending"
            #"(?:what's|whats|what is|anything|everything) (?:still )?(?:open|outstanding|pending|left|left to do)(?: on O's side)?"# + tail,
            // "what did I promise this week", "what did I promise to do"
            #"what (?:did|have|has) "# + subject + #" (?:promise|promised|commit to|committed to|agree to)(?: to)?"# + tail,
            #"what (?:did|have|has) "# + subject + #" (?:promise|promised|commit to|committed to|agree to)(?: to)? (?:do|doing)"# + plainTail,
            // "what am I on the hook for", "what am I behind on"
            #"(?:what (?:am|is|are) |what's |whats |anything )"# + subject + #" (?:L on|on the hook(?: for)?)"# + tail,
            // "what does Tom still owe from the standup"
            #"what (?:does|do) "# + subject + #" (?:still )?owe"# + tail,
            // "which tasks are assigned to me", "the tasks assigned to Tom that are due today"
            #"(?:(?:what|which) (?:W )?(?:are|is|got|were|was) |(?:the )?W(?: items)? )assigned to "# + subject + #"(?: that (?:are|is) (?:still )?(?:"# + due + "|open))?" + tail,
            // "what tasks came out of the standup"
            #"what W came out of (?:(?:the |G |O's )?M"# + meetings + #"?|P(?: M)?"# + meetings + #"?)(?: that are still open)?"# + tail,
            // "everything I committed to", "what Tom has to do"
            #"(?:everything|things|stuff|what) "# + subject + #" (?:committed to|promised)"# + tail,
            #"(?:everything|things|stuff|what) "# + subject + #" (?:committed to|promised)(?: to)? (?:do|doing)"# + plainTail,
            #"(?:everything|things|stuff|what) "# + subject + #" (?:has to do|have to do|still need to do|still needs to do|still has to do|still have to do)"# + tail,
            // "do I have any tasks"
            #"do "# + subject + #" (?:still )?have (?:any (?:open )?|(?:any )?L )W"# + tail,
            // "Tom still has open tasks"
            subject + #" (?:still )?(?:has|have) (?:any )?open W"# + tail,
        ]
        return forms.map { try! Regex($0) }
    }()
    private static let asksOwner: Set<String> = ["for", "need", "needs", "want", "wants", "asked", "asks", "expect", "expects"]
    /// A deadline word that no time took: "by this Friday".
    private static let deadlineWord = /\b(?:by|before|until|till)\b(?! [DEP]\b)|\bdue after\b/.wordBoundaryKind(.simple)
    private static let together = /\b(?:together|jointly|both of us|between us)\b/.wordBoundaryKind(.simple)
    private static let late = /\b(?:overdue|past due|late|behind)\b/.wordBoundaryKind(.simple)
    private static let wasDue = /\b(?:was|were) due\b/.wordBoundaryKind(.simple)
    /// Words that ask for the open items of a passed time only.
    private static let openStatus = /\b(?:open|still|remaining|left|unfinished|unchecked|pending|outstanding)\b/.wordBoundaryKind(.simple)
    private static let takenOn: Set<String> = ["promised", "committed", "assigned", "supposed", "promise", "agree", "commit"]
    private static let pastWords: Set<String> = ["did", "had", "promised", "committed", "agreed", "assigned", "said", "asked", "told", "came", "mentioned", "decided", "signed",
        "discussed", "volunteered", "offered", "handed", "gave", "took"]
    /// Words before a name that make it the receiver of the work: "promise Tom", "send to Tom".
    private static let receivers: Set<String> = ["with", "from", "about", "by", "to", "at", "cc", "promise", "promised", "owe", "owes", "owed", "tell", "told", "give", "gave", "send", "sent", "email", "ask", "asked", "remind", "ping", "message", "show", "pay", "update", "reply", "call", "meet", "help", "thank", "get", "invite", "brief"]
    private static let ownerBefore: Set<String> = ["and", "anything", "did", "do", "does", "everything", "for", "has", "is", "must", "should", "things", "what's", "whats", "what"]
    private static let userWords: Set<String> = ["i", "me", "my", "mine", "myself", "i'm", "i've", "i'd", "i'll"]
    private static let groupNouns: Set<String> = ["team", "teams", "people", "group", "squad", "folks", "department", "reports"]
    private static let groupWords: Set<String> = ["we", "us", "our", "ours", "we're", "ourselves", "everyone", "everybody", "anyone", "anybody", "someone", "somebody", "team", "people", "each", "person", "who", "you", "your", "all"]
    /// "What does he have to do?": the list cannot tell who that is.
    private static let pronouns: Set<String> = ["he", "she", "him", "her", "his", "hers", "they", "them", "their", "they're", "he'd", "she'd", "they'd"]
    private static let meetingWords: Set<String> = ["meeting", "meetings", "call", "calls", "session", "sessions", "conversation", "conversations", "chat", "chats", "notes", "summary", "summaries"]
    /// The words of a question for open work besides owners, times and titles.
    private static let frame: Set<String> = meetingWords.union([
        "before", "until", "till", "during",
        "a", "across", "action", "after", "again", "agree", "already", "also", "am", "an", "and", "any", "anything", "are",
        "aren't", "as", "assigned", "at", "be", "been", "being", "by", "came", "can", "care", 
        "commit", "committed", "complete", "completed", "completing", "could", "currently", "did", "do",
        "does", "doing", "done", "due", "every", "everything", "finish", "finished", "finishing", "follow", "for", "forgot",
        "from", "get", "getting", "got", "gotta", "had", "handle", "handling", "has", "hasn't", "have", "haven't", "here",
        "hook", "in", "into", "is", "isn't", "it", "item", "items", "jobs", "just", "left", "like", "list", "look", 
        "must", "need", "needs", "not", "now", "of", "on", "open", "ought", "out", "outstanding", "owe", 
        "pending", "picked", "plate", "please", "promise", "promised", "pull", "r", "ready", "remaining", "remind",
        "right", "s", "said", "should", "show", "side", "so", "still", "stuff",
        "supposed", "take", "tell", "that", "the", "there", "there's", "these", "things", "this", "those", "to", "together",
        "too", "unchecked", "unfinished", "up", "was", "wat", "we'd", "were", "what", "what's", "whats", "which", "whta", "will", "work",
        "working", "would", "wrap", "yet",
    ])

    /// A time, the word before it ("from", "by") and the "'s" after it.
    private static let times = ([
        ("end of (?:the )?day|eod|today", Kind.day, 0), ("tomorrow|tommorow|tomorow|tmrw", .day, 1), ("yesterday", .day, -1),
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
        // "was due on Friday" on a Friday: the Friday before today.
        case let .passed(time, _) where time.kind == .weekday:
            calendar.date(byAdding: .day, value: -1, to: now).flatMap { days(of: time, now: $0, calendar: calendar, back: true) }
        case let .passed(time, _): days(of: time, now: now, calendar: calendar)
        case let .upcoming(time):
            calendar.dateInterval(of: .day, for: now).flatMap { today in
                guard let time else { return DateInterval(start: today.start, end: .distantFuture) }
                return days(of: time, now: now, calendar: calendar).map { DateInterval(start: max($0.start, today.start), end: $0.end) }
            }
        case let .within(time): days(of: time, now: now, calendar: calendar)
        case let .by(time): days(of: time, now: now, calendar: calendar).map { DateInterval(start: .distantPast, end: $0.end) }
        case let .before(time): days(of: time, now: now, calendar: calendar).map { DateInterval(start: .distantPast, end: $0.start) }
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
    /// last comma ("Write the note, Tom by Wednesday"). A summary calls the
    /// user "You", so "They" and "Them" are other people. `unnamed` for "We",
    /// "Everyone" and an item with no name.
    static func itemOwners(of item: String, selfNames: Set<String>) -> ItemOwners {
        guard item.prefixMatch(of: theUser) == nil else { return .named([.user]) }
        let first = item.prefixMatch(of: itemOwner).flatMap { startsWithName($0.output.1, beforeTo: item[$0.range.upperBound...].hasPrefix(" to ")) ? $0.output.1 : nil }
        // "Send the minutes to Alice, Bob and Carol": the names get the minutes, so they own nothing.
        let last = item.firstMatch(of: lastOwner).flatMap { $0.output.1.contains(nameSeparator) && item[..<$0.range.lowerBound].contains(receiverList) ? nil : $0.output.1 }
        guard let names = first ?? last else { return .unnamed }
        let owners = names.split(separator: nameSeparator).compactMap { $0.split(separator: " ").first?.lowercased() }
        if owners == ["they"] || owners == ["them"] {
            return .they
        }
        guard !owners.isEmpty, !owners.contains(where: notOwners.contains) else { return .unnamed }
        return .named(Set(owners.map { ["you", "i", "me"].contains($0) || selfNames.contains($0) ? .user : .person($0) }))
    }

    /// False for an item that starts with a verb or a label: "Need to renew
    /// the certificate", "Action: send it, Tom". Before "to" a word that the
    /// dictionary knows only as a common word is no name: "Mark to send" has
    /// no owner, but "Mark will send" has.
    private static func startsWithName(_ names: Substring, beforeTo: Bool) -> Bool {
        let word = names.prefix { $0.isLetter }.lowercased()
        guard !["you", "they", "them"].contains(word) else { return true }
        // "Will: send the deck" and "Will will send it" name Will.
        guard !frame.contains(word) || word == "will" && !beforeTo, !itemLabels.contains(word) else { return false }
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

    /// The day or the week that the item text names, from its meeting start.
    /// A day with "'s" names a thing, not a due day ("review today's
    /// numbers"), except after a word such as "for" ("for Friday's review").
    static func due(of item: String, said: Date, calendar: Calendar) -> DateInterval? {
        var text = item.lowercased()
        guard let meetingDay = calendar.dateInterval(of: .day, for: said) else { return nil }
        // "after Friday" says when the work starts; "before Friday" ends at a
        // day start, which a due day cannot show; "the notes from Friday" names a past day;
        // "ask Nina about Tuesday at five" names a topic.
        if text.contains("after ") || text.contains("before ") || text.contains("from ") || text.contains("since "), text.contains(beforeOrAfterDay) {
            return nil
        }
        if text.contains(aboutDay) {
            return nil
        }
        // "the December 31st numbers", "due on March 3, 2026" and "on March
        // 3-5" name no due day; "on December 31" does.
        guard text.matches(of: monthDate).allSatisfy({ text[..<$0.range.lowerBound].contains(dateLead) && text[$0.range.upperBound...].prefixMatch(of: yearOrRange) == nil }) else { return nil }
        if text.contains(where: \.isNumber) {
            // "January 15" is "January 15th".
            text = text.replacing(monthNumber) { "\($0.output.1) \($0.output.2)th" }
        }
        // "today or next week", "Friday or next week": two due days.
        guard !text.contains(" or ") || !text.contains(alternativeTimes) else { return nil }
        if text.contains("'s") || text.contains("’s") {
            text = text.replacing(possessiveDay) { match in
                match.output.1.map { dueWords.contains(String($0)) } == true ? match.output.0 : "\(match.output.1.map { "\($0) " } ?? "")it"
            }
        }
        // "the report sent on Monday", "the feedback received today", "last Friday": a past day.
        guard !text.contains(pastDay) else { return nil }
        let matching = itemTimes.filter { $0.hints.contains(where: text.contains) && text.contains($0.pattern) }
        // "today, then next week" names two due days. A clock time names no day.
        guard Set(matching.filter { $0.namesDay || $0.kind == .week }.map { "\($0.kind) \($0.offset)" }).count < 2 else { return nil }
        let relative = matching.first
        let relativeDays = relative.flatMap { days(of: Time(kind: $0.kind, offset: $0.offset), now: said, calendar: calendar) }
        // "February 30th, or tomorrow" is due tomorrow.
        // "on Thursday or Friday", "the 7th or the 8th" name two due days.
        guard Set(text.matches(of: weekdayPattern).map(\.output.1)).count < 2, Set(text.matches(of: numberedDay).map(\.output)).count < 2 else { return nil }
        var named: DateInterval?
        if text.contains(where: \.isNumber) || ordinalStems.contains(where: text.contains), let date = dayOfMonth(in: text), let day = calendar.nextDate(after: meetingDay.start.addingTimeInterval(-1), matching: date, matchingPolicy: .strict) {
            // "on Tuesday or March 11" names two days; "Wednesday, March 11" one.
            if text.contains("day"), let weekday = text.firstMatch(of: weekdayPattern).flatMap({ weekdayNames.firstIndex(of: String($0.output.1)) }), calendar.component(.weekday, from: day) != weekday + 1 {
                return nil
            }
            named = calendar.dateInterval(of: .day, for: day)
        } else if text.contains("day"), let match = text.firstMatch(of: weekdayPattern), let weekday = weekdayNames.firstIndex(of: String(match.output.1)),
                  // "the Monday sales figures" names no due day.
                  text[match.range.upperBound...].contains(clauseEnd) {
            // "by Friday and follow up next week" names two times.
            guard text.contains(weekdayOfNextWeek) == text.contains(nextWeek) else { return nil }
            // "by Monday" said on a Monday is the next Monday.
            let from = text.contains(nextWeek) ? calendar.dateInterval(of: .weekOfYear, for: said)?.end : meetingDay.end
            named = from.flatMap { days(of: Time(kind: .weekday, offset: weekday + 1), now: $0, calendar: calendar) }
        }
        guard let named else { return relativeDays }
        // "today for Friday's review" names two due days.
        if let relative, relative.namesDay, relativeDays != named {
            return nil
        }
        return named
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
            let clauseEnds = text[match.range.upperBound...].contains(clauseEnd)
            // "Arjun may first check" is no day in May.
            guard monthBefore != "may" || Int(number) != nil || leads else { continue }
            guard monthBefore != nil || weekday != nil || monthAfter != nil || leads && Int(number) != nil && clauseEnds else { continue }
            return DateComponents(month: (monthBefore ?? monthAfter).flatMap { monthNames.firstIndex(of: String($0)) }.map { $0 + 1 }, day: day)
        }
        return nil
    }

    private static let itemOwner = /\s*([A-Z][\p{L}'’-]*(?: [A-Z][\p{L}'’-]*)?(?:\s*(?:,|&|\band\b)\s*[A-Z][\p{L}'’-]*(?: [A-Z][\p{L}'’-]*)?)*)(?:\s*:|(?=\s+(?:will|to|should|must|needs? to|ha(?:s|ve) to|(?:is|are) (?:going )?to|can|shall)\b)|(?=['’]ll\b))/.wordBoundaryKind(.simple)
    private static let lastOwner = /,\s*([A-Z][\p{L}'’-]*(?:\s*(?:&|\band\b)\s*[A-Z][\p{L}'’-]*)*)(?=\s+(?:to|by|will|should|must|decides?|on)\b|\s*\.?\s*$)/.wordBoundaryKind(.simple)
    private static let receiverList = /\b(?:to|with|for|from|between) [A-Z][\p{L}'’-]*(?: [A-Z][\p{L}'’-]*)?(?:\s*,\s*[A-Z][\p{L}'’-]*(?: [A-Z][\p{L}'’-]*)?)*$/.wordBoundaryKind(.simple)
    private static let itemLabels: Set<String> = ["action", "actions", "todo", "task", "tasks", "next", "note", "owner"]
    private static let notOwners = Set(["they", "them", "we", "us", "the", "everyone", "everybody", "someone", "somebody", "anyone", "nobody", "both", "all", "each",
        "team", "people", "today", "tomorrow", "tonight", "eod"] + weekdayNames + monthNames)
    static let weekdayNames = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    /// Each match holds one of `hints`: a fast test before the pattern.
    /// `namesDay`: a day word, which a named day contradicts.
    private static let itemTimes: [(hints: [String], pattern: Regex<Substring>, kind: Kind, offset: Int, namesDay: Bool)] = [
        (["tomorrow"], /\btomorrow\b/.wordBoundaryKind(.simple), .day, 1, true), (["today", "tonight", "this ", "end of", "eod"], /\b(?:today|tonight|this (?:morning|afternoon|evening)|end of (?:the )?day|eod)\b/.wordBoundaryKind(.simple), .day, 0, true),
        (["next week"], nextWeek, .week, 1, false), (["week"], /\b(?:this |end of (?:the )?)week\b/.wordBoundaryKind(.simple), .week, 0, false), (clockHints, clockTime, .day, 0, false),
    ]
    private static let monthNumber = /\b(january|february|march|april|may|june|july|august|september|october|november|december) (\d{1,2})\b(?![:.]?\d)/.wordBoundaryKind(.simple)
    /// "Tom may 3D print it" holds no date.
    private static let monthDate = /\b(?:(?:january|february|march|april|may|june|july|august|september|october|november|december) (?:the )?(?:\d{1,2}(?:st|nd|rd|th)?|(?:twenty[ -]|thirty[ -])?(?:first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|eleventh|twelfth|thirteenth|fourteenth|fifteenth|sixteenth|seventeenth|eighteenth|nineteenth|twentieth|thirtieth))|(?:the )?(?:\d{1,2}(?:st|nd|rd|th)?|(?:twenty[ -]|thirty[ -])?(?:first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|eleventh|twelfth|thirteenth|fourteenth|fifteenth|sixteenth|seventeenth|eighteenth|nineteenth|twentieth|thirtieth)) (?:of )?(?:january|february|march|april|may|june|july|august|september|october|november|december))\b(?![:.]?\d)/.wordBoundaryKind(.simple)
    private static let dateLead = /(?:\b(?:on|by|due|before|until|till),? |, )$/.wordBoundaryKind(.simple)
    private static let yearOrRange = /,? (?:19|20)\d{2}\b| ?(?:-|–|to |through |thru ) ?\d/.wordBoundaryKind(.simple)
    private static let pastDay = /\b(?:last|past|previous|[a-z]+ed|sent|held|met|said|told|done|written|given|taken|seen|shown|built|made|found|lost|ran|came|went|wrote|gave|took|saw|spoke|brought|bought|caught|thought|heard|had|broke) (?:on )?(?:today|yesterday|tonight|this (?:morning|afternoon|evening|week)|the \d{1,2}(?:st|nd|rd|th)|sunday|monday|tuesday|wednesday|thursday|friday|saturday|january|february|march|april|may|june|july|august|september|october|november|december)\b/.wordBoundaryKind(.simple)
    private static let weekdayOfNextWeek = /\b(?:sunday|monday|tuesday|wednesday|thursday|friday|saturday),? next week\b|\bnext week,? (?:on )?(?:sunday|monday|tuesday|wednesday|thursday|friday|saturday)\b/.wordBoundaryKind(.simple)
    private static let alternativeTimes = /\b(?:today|tonight|tomorrow|eod|end of (?:the )?(?:day|week)|(?:this|next) week|sunday|monday|tuesday|wednesday|thursday|friday|saturday|january|february|march|april|may|june|july|august|september|october|november|december|\d{1,2}(?:st|nd|rd|th)|(?:twenty[ -]|thirty[ -])?(?:first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|eleventh|twelfth|thirteenth|fourteenth|fifteenth|sixteenth|seventeenth|eighteenth|nineteenth|twentieth|thirtieth))\b,? or (?:(?:on|by|at|before|the|early|late|later|mid|sometime) )*(?:today|tonight|tomorrow|eod|end of (?:the )?(?:day|week)|(?:this|next) week|sunday|monday|tuesday|wednesday|thursday|friday|saturday|january|february|march|april|may|june|july|august|september|october|november|december|\d{1,2}(?:st|nd|rd|th)|(?:twenty[ -]|thirty[ -])?(?:first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|eleventh|twelfth|thirteenth|fourteenth|fifteenth|sixteenth|seventeenth|eighteenth|nineteenth|twentieth|thirtieth))\b/.wordBoundaryKind(.simple)
    private static let aboutDay = /\babout (?:this |next )?(?:sunday|monday|tuesday|wednesday|thursday|friday|saturday|today|tomorrow|tonight)\b(?!['’])/.wordBoundaryKind(.simple)
    private static let beforeOrAfterDay = /\b(?:after|before|from|since) (?:this |next |the )?(?:sunday|monday|tuesday|wednesday|thursday|friday|saturday|january|february|march|april|may|june|july|august|september|october|november|december|today|tomorrow|tonight|week|weekend|\d{1,2}(?:st|nd|rd|th)|first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|eleventh|twelfth|thirteenth|fourteenth|fifteenth|sixteenth|seventeenth|eighteenth|nineteenth|twentieth|twenty|thirtieth|thirty)\b/.wordBoundaryKind(.simple)
    /// A numbered day with its month: "march 5th" and "april 5th" are two days.
    private static let numberedDay = /\b(?:(?:january|february|march|april|may|june|july|august|september|october|november|december) )?\d{1,2}(?:st|nd|rd|th)\b/.wordBoundaryKind(.simple)
    private static let clockHints = ["by ", "at ", "before ", "until ", "till ", "after this", "in a minute"]
    private static let nextWeek = /\bnext week\b/.wordBoundaryKind(.simple)
    private static let theUser = /\s*the user\b/.ignoresCase().wordBoundaryKind(.simple)
    private static let nameSeparator = /\s*(?:,|&|\band\b)\s*/
    private static let weekdayPattern = /\b(sunday|monday|tuesday|wednesday|thursday|friday|saturday)\b/.wordBoundaryKind(.simple)
    private static let possessiveDay = /(?:\b(\w+) )?\b(?:today|tomorrow|tonight|this (?:morning|afternoon|evening|week)|next week|sunday|monday|tuesday|wednesday|thursday|friday|saturday)['’]s\b/.wordBoundaryKind(.simple)
    private static let dueWords: Set<String> = ["for", "before", "by", "until", "till", "on", "at", "in"]
    /// Also a part of the day, a clock time and a Hindi postposition: "Monday तक".
    private static let clauseEnd = /^ ?(?:[^\w\s-]|$)|^ (?:of|at|by|and|or|so|to|when|then|for|in|with|regarding|about|before|after|next|this|morning|afternoon|evening|night|noon|eod|tak|tk|ko|se|तक|को|से|\d)\b/
    /// Text that each spelled day of the month holds.
    private static let ordinalStems = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh", "twelfth", "teenth", "twentieth", "thirtieth"]
    /// A clock time with no day: the day of the meeting.
    /// A number needs a mark: "by 5pm", "at 10 o'clock"; "at 10" is no time.
    private static let clockTime = /\b(?:by|at|before|until|till) (?:(?:1[0-2]|0?[1-9])(?::[0-5]\d)? ?[ap]\.?m\b\.?|(?:[01]?\d|2[0-3]):[0-5]\d\b|(?:1[0-2]|0?[1-9]|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve) (?:o'clock|sharp)\b|noon\b|lunch(?:time)?\b|half (?:one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\b)|\b(?:after this|in a minute)\b/.wordBoundaryKind(.simple)
    private static let monthNames = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    private static let ordinalWords = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth", "sixteenth", "seventeenth", "eighteenth", "nineteenth", "twentieth"]
        + ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth"].map { "twenty \($0)" } + ["thirtieth", "thirty first"]
    private static let datePattern = /\b(?:(january|february|march|april|may|june|july|august|september|october|november|december) (?:the )?|(?:(sunday|monday|tuesday|wednesday|thursday|friday|saturday),? )?(the )?)(\d{1,2}(?=st|nd|rd|th)|(?:twenty[ -]|thirty[ -])?(?:first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|eleventh|twelfth|thirteenth|fourteenth|fifteenth|sixteenth|seventeenth|eighteenth|nineteenth|twentieth|thirtieth))(?:st|nd|rd|th)?\b(?: (?:of )?(january|february|march|april|may|june|july|august|september|october|november|december))?/.wordBoundaryKind(.simple)
}
