import Foundation
import NaturalLanguage

/// The meetings that a question of Ask your meetings is about, in the order
/// that the prompt reads them.
struct MeetingQuestionScope {
    let meetings: [MeetingLibraryMeeting]
    /// `meetings` before the filter by the people and companies that the
    /// question names, in the same order; nil when it names none, and when
    /// it asks for the newest meeting.
    let unnamed: [MeetingLibraryMeeting]?
    /// The question for the page of the one meeting in `meetings`: "What did
    /// we decide in this meeting?" for "What did we decide in the last
    /// meeting?".
    let pageQuestion: String
    /// If the question has words that can name a subject, beside people and
    /// companies.
    let namesSubject: Bool
    /// The people and companies of the meetings that the question names.
    private let asksFor: Set<String>
    /// The words of the question that are no name there: "price" in "the new
    /// price".
    private let phraseWords: Set<String>
    private let titles: [UUID: Set<String>]
    /// The meetings in the time that the question names.
    private let inTime: Set<UUID>

    /// Of `meetings`, those with an attendee whose first or last name the
    /// question holds, or a company whose words it holds, when there is one.
    /// The meetings whose title terms are at least half in the question,
    /// without its date words, come first, then the meetings in the time of
    /// `dates`, then the others; newest first in each. A question about "the
    /// last meeting" keeps only the newest one of them.
    init(question: String, meetings: [MeetingLibraryMeeting], dates: MeetingDateWords?, tagger: NLTagger) {
        let scope = meetings.sorted { $0.startedAt > $1.startedAt }
        let words = Set(MeetingLibraryMeeting.nameWords(in: question)).subtracting(MeetingTerms.nonNameWords(in: question, tagger: tagger))
        let named = scope.filter { !$0.names(in: words).isEmpty }
        // A person who is not in the newest meeting can mean another one.
        if let newest = Self.newest(of: scope, in: question), newest.meeting.names(in: words).isSuperset(of: named.flatMap { $0.names(in: words) }) {
            self.meetings = [newest.meeting]
            unnamed = nil
            pageQuestion = question.replacingCharacters(in: newest.words, with: "this meeting")
            namesSubject = false
            asksFor = []
            phraseWords = []
            self.titles = [:]
            inTime = []
            return
        }
        pageQuestion = question
        let asked = MeetingTerms.terms(in: MeetingDateWords.removed(from: question), tagger: tagger)
        let titles = Dictionary(uniqueKeysWithValues: scope.map { ($0.id, MeetingTerms.terms(in: $0.title, tagger: tagger)) })
        let inTime = Set(scope.filter { dates?.holds($0.startedAt) ?? false }.map(\.id))
        let order = { (scope: [MeetingLibraryMeeting]) -> [MeetingLibraryMeeting] in
            let titled = scope.filter { meeting in
                let title = titles[meeting.id] ?? []
                return !title.isEmpty && title.intersection(asked).count * 2 >= title.count
            }
            let titledIDs = Set(titled.map(\.id))
            let rest = scope.filter { !titledIDs.contains($0.id) }
            return [titled, rest].flatMap { part in part.filter { inTime.contains($0.id) } + part.filter { !inTime.contains($0.id) } }
        }
        self.meetings = order(named.isEmpty ? scope : named)
        unnamed = named.isEmpty ? nil : order(scope)
        let asksFor = Set(named.flatMap { $0.names(in: words) })
        self.asksFor = asksFor
        phraseWords = MeetingTerms.phraseWords(in: question, tagger: tagger)
        namesSubject = !Self.subjectWords(of: question, tagger: tagger).isSubset(of: asksFor)
        self.titles = titles
        self.inTime = inTime
    }

    /// The meetings before the filter by people and companies.
    var all: [MeetingLibraryMeeting] {
        unnamed ?? meetings
    }

    /// The words that choose the meetings of a question.
    struct Subject {
        let words: Set<String>
        /// The ones of `words` that name a person or a company.
        let names: Set<String>
    }

    /// The words of `topic` that can name a subject, with the people and
    /// companies of `topic` and of the question. Nil when there is no word
    /// beside the people and companies of the question: then they choose. A
    /// word of `topic` also has the base form that it has in `question`: with
    /// no sentence around it, the tagger takes "remote" for Italian.
    func subject(of topic: String, in question: String, tagger: NLTagger) -> Subject? {
        let words = Self.subjectWords(of: topic, tagger: tagger)
            .union(Self.subjectWords(of: question, only: Set(MeetingTerms.words(in: topic)), tagger: tagger))
        let subject = words.subtracting(asksFor)
        guard !subject.isEmpty, !MeetingDateWords.areTime(subject) else { return nil }
        let named = Set(MeetingLibraryMeeting.nameWords(in: topic)).subtracting(phraseWords)
        let names = asksFor.union(all.flatMap { $0.names(in: named) })
        return Subject(words: words.union(names), names: names)
    }

    /// The meetings that hold the subject of a question.
    struct Holders {
        /// Each with at least `MeetingLineSearch.cutoff` of the best score.
        let meetings: [MeetingLibraryMeeting]
        /// All that hold a word of the subject that names no person and no
        /// company.
        let telling: [MeetingLibraryMeeting]
    }

    /// The ones of `all` that hold `subject`. Nil when none holds a word. A
    /// word weighs more the fewer meetings hold it. A meeting gets the
    /// whole weight for a word of its title, its people or its companies, else
    /// a share that grows with the lines that hold the word: 1/2, 2/3, 3/4.
    /// The saved summary counts as one line: a call in another language can
    /// hold the word only there. The time that the question names counts as a
    /// word, at most as much as the word that the most meetings hold: a
    /// meeting after "last month" can tell what happened in it. `lines`: how
    /// many lines of each meeting hold a word.
    func holding(_ subject: Subject, lines: [String: [UUID: Int]], summaries: [UUID: String]) -> Holders? {
        let named = names(in: subject)
        var telling: Set<UUID> = []
        var scores: [UUID: Double] = [:]
        var time = weight(inTime.count)
        for word in subject.words.sorted() {
            let pattern = Self.pattern(of: word)
            let shares = shares(of: word, named: named, lines: lines) { id in
                summaries[id].flatMap { pattern?.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) } != nil
            }
            guard !shares.isEmpty else { continue }
            time = min(time, weight(shares.count))
            if !subject.names.contains(word) {
                telling.formUnion(shares.keys)
            }
            for (id, share) in shares {
                scores[id, default: 0] += share * weight(shares.count)
            }
        }
        guard !scores.isEmpty else { return nil }
        if inTime.count < all.count {
            for id in inTime {
                scores[id, default: 0] += time
            }
        }
        let best = scores.values.max() ?? 0
        return Holders(
            meetings: all.filter { scores[$0.id, default: 0] >= MeetingLineSearch.cutoff * best },
            telling: all.filter { telling.contains($0.id) }
        )
    }

    private func weight(_ holders: Int) -> Double {
        log(1 + Double(all.count) / Double(holders))
    }

    /// The names of `subject` that each meeting of `all` holds.
    private func names(in subject: Subject) -> [UUID: Set<String>] {
        Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0.names(in: subject.names)) })
    }

    /// The share of `word` of each meeting of `all` that holds it, as
    /// `holding` weighs it. `named`: the names that each meeting holds.
    /// `isTold`: the saved summary of the meeting holds the word.
    private func shares(of word: String, named: [UUID: Set<String>], lines: [String: [UUID: Int]], isTold: (UUID) -> Bool) -> [UUID: Double] {
        all.reduce(into: [UUID: Double]()) { shares, meeting in
            if named[meeting.id]?.contains(word) == true || titles[meeting.id]?.contains(word) == true {
                shares[meeting.id] = 1
                return
            }
            let count = Double(lines[word]?[meeting.id] ?? 0) + (isTold(meeting.id) ? 1 : 0)
            if count > 0 {
                shares[meeting.id] = count / (count + 1)
            }
        }
    }

    /// The words of `topic`, the subject that a question names in its own
    /// words, as the tagger reads them in `question`, with the people and
    /// companies of `topic`. Unlike `subject(of:in:tagger:)`, no report or
    /// frame word goes: the question's frame is not in `topic`, so "risk" in
    /// "the security risk" is subject. Nil when it has no word beside them.
    func subject(named topic: String, in question: String, tagger: NLTagger) -> Subject? {
        let words = MeetingTerms.terms(in: question, tagger: tagger, keepsAuxiliaries: false, only: Set(MeetingTerms.words(in: topic)))
        let named = Set(MeetingLibraryMeeting.nameWords(in: topic)).subtracting(phraseWords)
        let names = asksFor.union(all.flatMap { $0.names(in: named) })
        guard !words.subtracting(names).isEmpty, !MeetingDateWords.areTime(words) else { return nil }
        return Subject(words: words.union(names), names: names)
    }

    /// The meetings of `all` that hold all words of `subject` together, in
    /// the title, in the best line or in one line of the summary, best
    /// first: "kitchen cabinets" and "bathroom leak" in two lines are no
    /// "kitchen leak", and an invited Priya with a line on a wedding is no
    /// "Priya's wedding". The title matches first, then the
    /// score of `holding`, then the newest. With `newestFirst`: the newest
    /// first.
    /// `best`: the line of each meeting with the most of the words.
    /// `summaries` have no heading lines: "## Dates and numbers" holds no
    /// subject. A summary line holds a word when `tagger` reads it there, as
    /// in a title, also for the order: "planes" is no form of "plan".
    func meetings(
        holding subject: Subject,
        lines: [String: [UUID: Int]],
        best: [UUID: Set<String>],
        summaries: [UUID: String],
        newestFirst: Bool,
        tagger: NLTagger
    ) -> [MeetingLibraryMeeting] {
        let named = names(in: subject)
        let patterns = subject.words.compactMap(Self.pattern)
        // The subject words of each summary line that holds one.
        let told = summaries.mapValues { summary in
            summary.split(whereSeparator: \.isNewline).compactMap { line -> Set<String>? in
                let line = String(line)
                guard patterns.contains(where: { $0.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil }) else { return nil }
                let words = MeetingTerms.terms(in: line, tagger: tagger).intersection(subject.words)
                return words.isEmpty ? nil : words
            }
        }
        var scores: [UUID: Double] = [:]
        for word in subject.words.sorted() {
            let shares = shares(of: word, named: named, lines: lines) { id in told[id]?.contains { $0.contains(word) } == true }
            for (id, share) in shares {
                scores[id, default: 0] += share * weight(shares.count)
            }
        }
        let rows = all.compactMap { meeting -> (meeting: MeetingLibraryMeeting, inTitle: Bool, score: Double)? in
            let inTitle = subject.words.isSubset(of: titles[meeting.id] ?? [])
            guard inTitle || best[meeting.id].map(subject.words.isSubset) == true || told[meeting.id]?.contains(where: subject.words.isSubset) == true else { return nil }
            return (meeting: meeting, inTitle: inTitle, score: scores[meeting.id] ?? 0)
        }
        return rows.sorted { a, b in
            if !newestFirst {
                if a.inTitle != b.inTitle { return a.inTitle }
                if a.score != b.score { return a.score > b.score }
            }
            return a.meeting.startedAt > b.meeting.startedAt
        }.map(\.meeting)
    }

    /// Finds `word`, a base form, with its English endings: "ship" in
    /// "shipping", "hire" in "hiring", "policy" in "policies". A short word
    /// such as "car" doubles its last letter, so "caring" is no form of it,
    /// and "added" is none of "ad".
    private static func pattern(of word: String) -> NSRegularExpression? {
        let start = NSRegularExpression.escapedPattern(for: String(word.dropLast()))
        let last = NSRegularExpression.escapedPattern(for: String(word.suffix(1)))
        let doubled = word.wholeMatch(of: /[^aeiou]*[aeiou][^aeiouwxy]/) == nil ? "\(last)?" : last
        let end = switch last {
        case _ where word.count < 3: "\(last)(?:['’]?s)?"
        case "e": "(?:e(?:['’]?s|d|ing)?|ing)"
        case "y": "(?:y(?:['’]?s|ed|ing)?|ies|ied)"
        default: "\(last)(?:['’]?s|es|\(doubled)(?:ed|ing))?"
        }
        return try? NSRegularExpression(pattern: "\\b\(start)\(end)\\b", options: .caseInsensitive)
    }

    /// The newest of `meetings` for "the last meeting", "my latest call with
    /// Dana" or "the previous standup" (a title), and the words of the
    /// question that name it. Nil when the question can mean another meeting:
    /// it names a time or a second meeting, or goes on with other words, as
    /// "the last meeting about pricing" does. English only.
    private static func newest(of meetings: [MeetingLibraryMeeting], in question: String) -> (meeting: MeetingLibraryMeeting, words: Range<String.Index>)? {
        guard MeetingDateWords.removed(from: question) == question,
              let last = question.firstMatch(of: /\b(?:(since|before|prior\s+to|after|until|than|versus|vs\.?|second|(?:to|\w+['’]s)(?!\s+(?:the|my|our)\b))[\s-]+)?(?:(?:the|my|our)\s+)?(?:last|latest|previous|most recent)\s+/.ignoresCase()),
              last.1 == nil else { return nil }
        let rest = question[last.range.upperBound...]
        let noun = rest.prefixMatch(of: /(?:meeting|mtg|call|recording|conversation|convo|chat|discussion|session|transcript)\b/.ignoresCase().wordBoundaryKind(.simple))?.range.upperBound
        let title = { (meeting: MeetingLibraryMeeting) in rest.range(of: meeting.title, options: [.caseInsensitive, .anchored])?.upperBound }
        // "The last meeting with Sam" can be a title too. All readings must
        // give the same meeting.
        let readings = Set((meetings.map(title) + [noun]).compactMap { $0 }).sorted().compactMap { end -> (meeting: MeetingLibraryMeeting, words: Range<String.Index>)? in
            var named = end == noun ? meetings : meetings.filter { title($0) == end }
            var after = question[end...]
            if let with = after.prefixMatch(of: /\s+with\s+([^.?!,;:]+)/.ignoresCase()) {
                // Each name is one person or one company of the meeting.
                let names = with.1.split(separator: /\s+and\s+/).map { Set(MeetingLibraryMeeting.nameWords(in: String($0))) }
                named = named.filter { meeting in
                    let others = (meeting.attendees + meeting.companies).map(MeetingLibraryMeeting.nameWords)
                    return names.allSatisfy { name in others.contains(where: name.isSubset) }
                }
                after = after[with.range.upperBound...]
            }
            guard after.prefixMatch(of: ending) != nil,
                  !namesMeeting(question[..<last.range.lowerBound] + " " + after, of: meetings) else { return nil }
            return named.first.map { (meeting: $0, words: last.range.lowerBound ..< end) }
        }
        guard let newest = readings.first, readings.allSatisfy({ $0.meeting.id == newest.meeting.id }) else { return nil }
        return newest
    }

    /// What stands after "the last meeting" when these words alone name it.
    private static let ending = #/
        (?:\s(?:notes|summary|recap|transcript|about|last))?\W*$
        | (?:\s(?:notes|summary|recap|transcript))?(?:[.?!;] | ,?\s(?:please|pls|plz)\b)
        | ['’]s\b
        | \s(?:into|go|start|run|take|end|have|cover|decide)\b
        | (?:[,:]|\s[-–—]|\sand)\s(?:who|what|which|when|where|why|how|did|do|does|was|were|is|are|list|tell|give|show|write)\b
        | ,?\sin\s(?:(?:\d+|one|two|three|a\sfew)\s(?:short\s)?(?:bullet|point|word|sentence|line|paragraph)|short\b|brief\b|detail\b|bullet|plain\b|simple\b|english\b|hindi\b)
        /#.ignoresCase().wordBoundaryKind(.simple)

    /// The words around "the last meeting" name a second meeting or compare
    /// two.
    private static func namesMeeting(_ text: String, of meetings: [MeetingLibraryMeeting]) -> Bool {
        let words = Set(MeetingLibraryMeeting.nameWords(in: text))
        return text.contains(/\b(?:meetings?|calls?|recordings?|last\b(?!\W*$)|latest|previous|most recent|first|between|the (?:\w+ )?one|before that|earlier|previously|ago|compar\w*|differ\w*)\b|\bbefore\W*$/.ignoresCase().wordBoundaryKind(.simple))
            || meetings.contains { meeting in
                let title = MeetingLibraryMeeting.nameWords(in: meeting.title)
                return !title.isEmpty && words.isSuperset(of: title)
            }
    }

    /// The time that limits `question`, such as "last week" or "3 December
    /// 2025", when no meeting is from it. Then no model needs to read them.
    static func emptyTime(of question: String, meetings: [MeetingLibraryMeeting], now: Date, calendar: Calendar) -> String? {
        if let report = MeetingReportTime(in: question, now: now, calendar: calendar) {
            return meetings.contains { report.holds($0.startedAt) } ? nil : report.phrase
        }
        guard let dates = MeetingDateWords(in: question, now: now, calendar: calendar),
              namesNoSubject(question, tagger: MeetingTerms.tagger()),
              limited(meetings, by: dates, of: question).isEmpty else { return nil }
        return dates.phrase
    }

    /// `meetings`, or only the ones of `dates` when they limit `question`.
    static func limited(_ meetings: [MeetingLibraryMeeting], by dates: MeetingDateWords?, of question: String, isRecap: Bool = false) -> [MeetingLibraryMeeting] {
        guard let dates, limits(question, to: dates, isRecap: isRecap) else { return meetings }
        return meetings.filter { dates.holds($0.startedAt) }
    }

    /// The time words of a question that names no subject keep only the
    /// meetings of their time, as in "What did we decide last week?" and "Give
    /// me a summary of last week." "What was the churn last month?" can have
    /// its answer in a meeting of this month. A time that holds now limits
    /// only a question about the past, a report, or the tasks "from" it.
    /// `isRecap`: the question asks for everything, as in "a rundown of today".
    static func limits(_ question: String, to dates: MeetingDateWords, isRecap: Bool = false) -> Bool {
        let rest = MeetingDateWords.removed(from: question)
        guard !asksForWork(question, by: dates), !asksForState(question, of: dates),
              !question.holds("\\b(?:on\\s+leave|who\\s+left)\\b") else { return false }
        if isRecap || !dates.holdsNow || question.holds("\\bfrom\\s+" + dates.pattern) { return true }
        let words = Set(MeetingLibraryMeeting.nameWords(in: rest))
        // "Key decisions this week", but not "Which decisions are open today?".
        let listsPoints = !words.isDisjoint(with: ["decisions", "topics", "points"]) && words.isDisjoint(with: ["is", "are"])
        return listsPoints || !words.isDisjoint(with: pastWords)
    }

    /// The question asks for work of a time, which a meeting of another day
    /// can have set: "What was due last week?", "What do I have to do today?"
    private static func asksForWork(_ question: String, by dates: MeetingDateWords) -> Bool {
        // Not "In yesterday's call, what was due yesterday?"
        let isOnlyDue = !question.holds("(?<!\\bdue\\s)" + dates.pattern)
        // "To finish", but not "to us" or "to this week"; "would", but not
        // "would you"; "for today", but not "a summary for today".
        return isOnlyDue || dates.holdsNow && question.holds(
            "\\bto\\s+(?!(?:me|us|you|him|her|them)\\b|\(dates.pattern))|\\b(?:must|should|(?:will|would|can|could)(?!\\s+you)|do\\s+(?:i|we|they))\\b|['’](?:ll|d)\\b"
                + "|(?<!\\b(?:summary|recap|overview|highlights|takeaways|rundown|minutes|notes|tl;?dr))\\s+for\\s+\(dates.pattern)"
        )
    }

    /// The question asks what became of the work of a time, which a later
    /// meeting can tell: "Is anything still open from last week?", "Which
    /// tasks from last week are open?", or more words around "last week's
    /// tasks" or "the questions from yesterday" than a request to list them
    /// has.
    private static func asksForState(_ question: String, of dates: MeetingDateWords) -> Bool {
        let work = "(?:\\w+\\s+){0,4}(?:items?|tasks?|todos?|questions?|blockers?|risks?|ideas?|decisions?)"
        let named = "(?:\(dates.possessive)\\s+\(work)|the\\s+\(work)\\s+from\\s+(?:\(dates.possessive)\\s+(?:meetings?|calls?)|\(dates.pattern)))\\b"
        let list = "^\\W*(?:(?:please|can|could|you|what|which|are|were|was|is|what['’]?s|list|show|give|tell|write|down|about|me|us|the|a|all|of|summary|summari[sz]e|recap)\\s+)*\(named)\\W*(?:please\\W*)?$"
        let isNow = "(?:\\b(?:is|are)(?:n['’]t)?|\\bwhat['’]?s)\\s+(?:open|unresolved|left|[^.?!]{0,80}\\bdone)"
        return question.holds("\\b(?:still|yet|\(isNow))\\b") || (question.holds(named) && !question.holds(list))
    }

    /// `question` holds only time words and words that frame it or ask for a
    /// report of the meetings: "What did we decide so far this week?"
    /// English only.
    static func namesNoSubject(_ question: String, tagger: NLTagger) -> Bool {
        subjectWords(of: question, tagger: tagger).isEmpty
    }

    /// The words of `text` that can name a subject.
    private static func subjectWords(of text: String, only: Set<String>? = nil, tagger: NLTagger) -> Set<String> {
        let rest = MeetingDateWords.removed(from: text).replacing(/\bso\s+far\b/.ignoresCase(), with: " ")
        return MeetingTerms.terms(in: rest, tagger: tagger, keepsAuxiliaries: false, only: only)
            .subtracting(MeetingAnswerRelevance.frameWords)
            .subtracting(reportWords)
            .subtracting(["meeting", "call"])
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
    /// "today", "this week" or "this month", also with the time before it.
    let holdsNow: Bool
    /// One of `phrases`, or two for "yesterday or today", the older one first.
    private let words: [String]

    /// Nil when the question names two times that do not make one, "from
    /// yesterday to today" and "today or last week", and for "since last week",
    /// "changed from yesterday", "as of today" and "the last week", which are
    /// other times.
    init?(in question: String, now: Date, calendar: Calendar) {
        let named = Array(Self.phrases.filter { question.holds(Self.pattern($0.words)) }.reversed())
        words = named.map(\.words)
        let intervals = named.compactMap { time in
            calendar.date(byAdding: time.component, value: -time.back, to: now).flatMap { calendar.dateInterval(of: time.component, for: $0) }
        }
        guard named.count <= 2, Set(named.map(\.component)).count == 1, let first = intervals.first, let last = intervals.last,
              question.holds(Self.pattern(words)),
              !question.holds("\\b(?:since|before|until|till|than|versus|vs\\.?|by|after|changed?\\s+from|up\\s+(?:to|through)|as\\s+of|the)\\s+" + Self.pattern(words))
        else { return nil }
        interval = DateInterval(start: first.start, end: last.end)
        holdsNow = named.last?.back == 0
    }

    /// "yesterday", or "yesterday or today".
    var phrase: String { words.joined(separator: " or ") }

    /// Two times make this one: "yesterday or today".
    var isJoined: Bool { words.count > 1 }

    /// Finds `phrase` in a question.
    var pattern: String { Self.pattern(words) }

    /// Finds "last week's" in a question.
    var possessive: String { Self.pattern(words, ending: "['’]?s") }

    /// The time holds `date`: it starts in the time, not at its end.
    func holds(_ date: Date) -> Bool {
        interval.start <= date && date < interval.end
    }

    /// The date words of `text`, as in `phrases`, and where they stand.
    static func found(in text: String) -> [(range: Range<String.Index>, words: String)] {
        phrases.compactMap { phrase in
            text.range(of: pattern(phrase.words), options: [.regularExpression, .caseInsensitive]).map { ($0, phrase.words) }
        }
    }

    /// `text` without any date words: they set the time, and a line that
    /// only shares them is no match.
    static func removed(from text: String) -> String {
        phrases.reduce(text) { $0.replacingOccurrences(of: pattern($1.words), with: " ", options: [.regularExpression, .caseInsensitive]) }
    }

    /// `text`, a question without the time that this type knows, names a time
    /// that can lie before the last weeks: "in October", "three weeks ago",
    /// "on 3 December", "since last month". English only.
    static func namesOlderTime(_ text: String) -> Bool {
        text.holds(olderTimes)
    }

    private static let olderTimes = "\\b(?:" + (timesOfYear + [
        "(?:in|of|for|from|since|before|after|by|until|till|during|throughout|last|early|mid|late)[\\s-]+may", "may\\s+\\d+", "\\d+\\s+may", "(?:last|the)\\s+fall",
        "\\d{2,3}\\s+days", "weeks", "week\\s+\\d+", "before\\s+(?:this|last)\\s+week", "months?", "quarters?", "years?", "q[1-4]", "h[12]", "(?:19|20)\\d\\d",
        "\\d{1,2}(?:st|nd|rd|th)", "\\d{1,2}/\\d{1,2}",
    ]).joined(separator: "|") + ")\\b"

    /// `words`, base forms, name only a time, such as "26 december" and
    /// "friday": a line that says them does not tell the day of its meeting.
    /// "2.4" can be a version. English only.
    static func areTime(_ words: Set<String>) -> Bool {
        let times = words.filter { timeWords.contains($0) || $0.wholeMatch(of: /[qh][1-4]|(?:19|20)\d\d/) != nil }
        return !times.isEmpty && words.subtracting(times).allSatisfy { $0.contains(where: \.isNumber) }
    }

    private static let timesOfYear = [
        "january", "february", "march", "april", "june", "july", "august", "september", "october", "november", "december",
        "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
        "spring", "summer", "autumn", "winter", "christmas", "easter", "thanksgiving", "halloween",
    ]

    private static let timeWords = Set(timesOfYear + [
        "may", "fall", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "day", "week", "weekend", "month", "quarter", "year", "morning", "afternoon", "evening", "today", "tomorrow", "yesterday",
        "early", "mid", "late", "first", "second", "half", "begin", "beginning", "start", "end", "last", "past", "few", "ago", "since", "recently",
    ])

    /// Many people write "todays tasks" for "today's tasks". "Recap last
    /// months" asks for more than one.
    private static let plural = "(?:s(?=\\s+\\w))?"

    private static func pattern(_ words: String, ending: String = plural) -> String {
        "\\b\(words.replacing(" ", with: "\\s+"))\(ending)\\b"
    }

    /// Two times stand in both orders: "today or yesterday".
    private static func pattern(_ words: [String], ending: String = plural) -> String {
        guard words.count == 2 else { return pattern(words.first ?? "", ending: ending) }
        return "(?:" + [words, words.reversed()].map { "\(pattern($0[0]))\(joint)\(pattern($0[1], ending: ending))" }.joined(separator: "|") + ")"
    }

    private static let joint = "(?:['’]s)?\\s*(?:\\bor\\b|\\band\\b|/)\\s*"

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
