import Foundation

/// The time of which a question of Ask your meetings wants a report: "What did
/// we decide on 3 December?", "todos from two months ago". Suniye reads only
/// the meetings of this time, and the model gets the question without it.
///
/// Such a question has one of a few sentence forms, with one time in it. Any
/// other question can be about a subject ("the Q3 budget"), about work that is
/// due then ("tasks by Friday"), or about what came later ("Are the tasks from
/// December done?"): its answer can stand in a meeting of another time.
/// English only.
struct MeetingReportTime {
    let interval: DateInterval
    /// "3 December 2025", "1 – 31 December 2025", "before 1 January 2026".
    let phrase: String
    /// "What did we decide?" for "What did we decide on 3 December?".
    let question: String

    init?(in question: String, now: Date, calendar: Calendar) {
        // A longer text is more than such a request.
        guard question.count <= 200 else { return nil }
        let text = Self.corrected(question)
        let times = MeetingTime.all(in: text, now: now, calendar: calendar)
        guard let time = times.first, times.count == 1, let days = time.days else { return nil }
        let masked = text.replacingCharacters(in: time.range, with: "<\(time.kind)>")
        let whole = NSRange(masked.startIndex..., in: masked)
        guard let form = Self.forms.lazy.compactMap({ $0.firstMatch(in: masked, range: whole) }).first,
              let core = Range(form.range(withName: "core"), in: masked),
              let cut = Range(form.range(withName: "cut"), in: masked),
              let closing = Range(form.range(withName: "closing"), in: masked) else { return nil }

        let relation = ["before", "after", "since", "from"].first(where: masked[cut].lowercased().contains)
        let rest = String(masked[..<cut.lowerBound] + masked[cut.upperBound...])
        let today = calendar.startOfDay(for: now)
        // Work can be due today, but not in "the last 10 days".
        let isOver = time.kind == .adverb ? days.upperBound <= today : days.upperBound < today
        guard days.lowerBound <= today, Self.isPast(time, relation: relation, isOver: isOver, in: text) else { return nil }

        let endOfDay = { (day: Date) in calendar.dateInterval(of: .day, for: day)?.end ?? day }
        let first = relation == "after" ? endOfDay(days.upperBound) : days.lowerBound
        let last = relation == "after" || relation == "since" ? today : days.upperBound
        guard first <= last else { return nil }
        let style = Date.IntervalFormatStyle(date: .long, time: .omitted, calendar: calendar, timeZone: calendar.timeZone)
        if relation == "before" {
            interval = DateInterval(start: .distantPast, end: first)
            phrase = "before \((first ..< first).formatted(style))"
        } else {
            interval = DateInterval(start: first, end: endOfDay(last))
            phrase = (first ..< last).formatted(style)
        }
        // "Catch me up on December" is only a time.
        let manner = masked[closing].trimmingPrefix(/[,.?! ]+/)
        self.question = core == cut ? "What did we discuss\(manner.isEmpty ? "" : ", ")\(manner)?" : rest
    }

    /// The time holds `date`: it starts in the time, not at its end.
    func holds(_ date: Date) -> Bool {
        interval.start <= date && date < interval.end
    }

    /// False when the words can mean what is planned for then, "topics on
    /// Friday" and "tasks this quarter", what became of the work from then,
    /// "Did we do any tasks from December?", or another such time: in February
    /// "What did we decide on 1 April?", and on a Friday "What did we decide on
    /// Friday?".
    private static func isPast(_ time: MeetingTime, relation: String?, isOver: Bool, in text: String) -> Bool {
        let has = { (words: String) in text.range(of: "\\b\(words)\\b", options: [.regularExpression, .caseInsensitive]) != nil }
        if relation == "since" { return true }
        if time.kind == .weekday, !time.isNearest { return false }
        if relation == "from" { return !(has(open) && has(dealtWith)) }
        let looksBack = has("(?:did|was|were|had|went|came|happened|changed|\(done)|\(doneAbout)|\(recap))")
        // "Friday" can be the next one, but not "last Friday".
        let isPlan = time.kind == .weekday ? has(planned) && !has("last") : has(work) && !isOver
        if !looksBack, isPlan { return false }
        return time.isNearest || looksBack && time.kind != .day
    }

    /// `question` with single spaces and straight apostrophes, and with no
    /// typing errors in long words that a report needs.
    static func corrected(_ question: String) -> String {
        question
            .replacing(/\s+/, with: " ")
            .replacing("’", with: "'")
            .correctingTypingErrors(toward: (MeetingTime.months + MeetingTime.weekdays + ["summary", "decisions", "happened"]).filter { $0.count >= 7 })
    }

    // MARK: - Sentence forms

    // In these patterns, a gap is one space, and a time is its kind: "<day>".

    private static let modifiers = "(?:(?:a|an|the|all|any|every|each|some|our|my|your|their|of|main|key|big|biggest|major|important|most|new|short|quick|full|detailed|brief|overall|top|own|good|bad) )*"
    private static let recap = "(?:summary|summaries|recap|overview|notes|minutes|highlights|rundown|takeaways|report)"
    private static let work = "(?:action (?:items?|points?)|actions|items|(?:tasks?|to[- ]?dos?)(?: (?:list|items))?|follow[- ]?ups?|commitments?|promises?)"
    private static let result = "(?:decisions?|agreements?|outcomes?|conclusions?|updates?|news|topics?|discussions?|points?|ideas?|issues?|problems?|questions?|concerns?|risks?|blockers?|things)"
    private static let noun = "(?:\(recap)|\(work)|\(result))"
    /// What a later meeting can settle.
    private static let open = "(?:\(work)|issues?|problems?|questions?|concerns?|risks?|blockers?|anything)"
    /// "Topics on Friday", "Is there anything important on Friday?".
    private static let planned = "(?:\(work)|topics?|discussions?|(?:is|are) there)"
    /// "Two sentences", "5 bullet points", "max 50 words", "a one-paragraph recap".
    static let length = "(?:(?:max\\.?|at most|no more than|under) )?(?:a few|a couple of|\(MeetingTime.count))[ -](?:(?:short|brief|single|bullet) )?(?:lines?|words?|points?|bullets?|sentences?|paragraphs?)"
    /// These can also belong to a time: "the December numbers".
    private static let figure = "(?:(?:money )?amounts?|numbers?|figures?|prices?|costs?|dates?|deadlines?)"
    private static let meeting = "(?:meeting|call|chat|conversation|session|recording)"
    private static let people = "(?:i|we|they|you|(?:the )?other(?:s| people)|people|everyone|everybody|anyone|anybody|(?:the|our|my) team)"
    private static let what = "(?:what|whats|what's|waht|wat|wht)(?: all)?"

    private static let verb = "(?:decide|agree|discuss|cover|say|settle|commit|conclude|promise|do|make|miss|get|take|raise)"
    private static let done = "(?:decided|agreed|discussed|covered|said|settled|committed|concluded|promised|done|made|assigned|given(?: out)?|handed out|held|taken|raised|mentioned|reached|brought up)"
    // These end with a preposition: a time directly after them is their object.
    private static let verbAbout = "(?:agree (?:on|to|upon)|talk about|settle on|commit to|go over)"
    private static let doneAbout = "(?:agreed (?:on|to|upon)|talked about|settled on|committed to|gone over)"
    private static let dealtWith = "(?:did \(people) (?:do|miss|settle|cover|discuss)|done|settled|covered|discussed)"
    /// "What changed from December?" compares two times.
    private static let changed = "changed?(?! from)"
    private static let toPeople = "(?: (?:to )?(?:me|us|people|everyone|the team))?"
    /// "Our calls", "the meeting". "The meeting before Christmas" is only one.
    private static let meetings = "\(modifiers)(?:\(meeting)s|\(meeting)(?! (?:before|after)\\b))"
    private static let inMeeting = "(?: (?:in|during|at|from) \(meetings))?"

    /// "did we decide", "have we decided", "was decided".
    private static func clause(_ infinitive: String, _ participle: String) -> String {
        "(?:did \(people) (?:\(verb) and )?\(infinitive)|(?:have|has|had|were) \(people) \(participle)|(?:was|were|got|(?:has|have|had) been) \(participle))\(toPeople)"
    }

    /// "that we decided", "decided", "I was given".
    private static func that(_ participle: String) -> String {
        " (?:that )?(?:\(people) (?:(?:have|had|was|were) )?|(?:(?:was|were|got) )?)\(participle)\(toPeople)\(inMeeting)"
    }

    private static let happened = "(?:\(clause(verb, done))|(?:has )?(?:goes|go|gone|went) wrong|were \(people) doing|(?:(?:has|have) come|came) up|came out of \(meetings)|went on|(?:(?:has|have) )?happened)\(inMeeting)"
    private static let tell = "(?:(?:walk|run|take|catch|fill) (?:me|us) (?:through |up (?:on )?|in (?:on )?)|remind (?:me|us) (?:of )?|summari[sz]e |recap |sum up )"
    private static let give = "(?:\(tell)|(?:give|show|get|tell|bring|send) (?:(?:me|us) )?|list(?:ing)? |see |what (?:was|were|are) |(?:were|was|are|is) there |(?:do|did) (?:we|i|you) have )?"

    /// "What did we decide", "what's new", "who agreed to what".
    private static let asks = """
    (?:\(give)\(what) (?:\(happened)|(?:(?:has|have) )?\(changed)\(inMeeting))|(?:whats|what's|what is) (?:new|\(changed)|happened)\
    |(?:what|which) \(modifiers)(?:\(noun) \(happened)|\(figure) (?:came up|\(clause("(?:discuss|mention)", "(?:discussed|mentioned)")))\(inMeeting))|how did (?:things|everything) go|(?:did )?anything (?:goes|go|gone|went) wrong\
    |did \(people) \(verb) (?:anything|(?:any )?(?:new )?\(noun))\(inMeeting)\
    |(?:was|were|has|have|did)(?: there(?: been)?)? (?:anything|any (?:new )?\(noun))(?: been)? (?:\(done)|\(changed)|happen(?:ed)?|come up)\(toPeople)\(inMeeting)\
    |who (?:\(done)|\(doneAbout)) (?:what|\(things))\(inMeeting))
    """
    private static let asksAbout = "(?:\(what)|(?:what|which) \(modifiers)\(noun)) \(clause(verbAbout, doneAbout))"

    /// "the main decisions and todos of our calls", "a report on everything that came up".
    private static let things = "\(modifiers)(?:\(meeting)s? )?(?:\(recap) (?:of|on) \(modifiers))?\(noun)(?:(?: and | or |, (?:and )?)\(modifiers)\(noun))*(?: (?:of|from|in) \(meetings))?"
    private static let requests = """
    \(give)(?:\(things)(?:\(that(done))| (?:that )?(?:came up|happened)\(inMeeting))?\
    |\(modifiers)(?:\(recap) (?:of|on) )?(?:everything|(?:everything|anything|what|all|things)(?:\(that(done))| (?:that )?(?:came up|happened|\(changed))\(inMeeting)| new| important)))
    """

    /// "Friday's meeting", "the March calls". "The Friday calls" are each week.
    private static let timedMeeting = "(?:the |our |my )?<(?:(?:day|weekday|period|adverb)>'s \(modifiers)\(meeting)s?|(?:day|weekday)> \(meeting)|(?:period|adverb)> \(meeting)s?)"
    /// A time that is no object of the words before it.
    private static let inTime = """
    (?:(?:on|from|during|since|after|(?:from )?before) <(?:day|weekday)>|(?:(?:back )?in|from|during|since|after|(?:from )?before) <(?:period|year)>\
    |(?:in|during|since|after|before) <name>|(?:(?:in|over|during|from) )?<adverb>|(?:in|from|during|at|of) \(timedMeeting))
    """
    private static let atTime = "(?:\(inTime)|<(?:day|weekday|period)>)"
    private static let ofTime = "(?:\(atTime)|of <(?:day|weekday|period|year|adverb)>)"

    /// The words that frame a request: "Can you", "please", "in a few lines".
    private static let opening = """
    (?:(?:hey|hi|hello|ok|okay|so|right|well|um|uh|oh)\\b[,!]? |(?:please|pls|plz|kindly)[, ]+|(?:can|could|would|will) you (?:mind (?=\\w+ing\\b))?\
    |(?:can|could|may) (?:i|we) (?:please )?(?:have|get|see) |(?:i need|i want|i'd like|i would like|we need|need|want) (?:to (?:see|have|get|read) )?\
    (?=(?:a|an|the|my|our|all|key|main|quick|short|brief|full|detailed) |summary|recap|overview|report|notes|minutes|highlights|list|decisions|takeaways|news)\
    |(?:share|send|write|make|create|prepare|(?:pull|put) together|pull up) (?:(?:me|us|up|across|over) )?|(?:a |the )?list of \
    |(?:i (?:want|need|would like) to know|i'd like to know|let me know|do you know) )
    """
    private static let closing = """
    (?:[,.?! ]+(?:asap|please|pls|plz|thanks|thank you|thx|if (?:you (?:can|don't mind)|possible)|in (?:short|brief)|briefly|quickly|again\
    |(?:in )?\(length)))
    """

    /// "core" is a form without its frame, and "cut" is what the model does
    /// not get.
    private static let forms = [
        // "What did we decide on 3 December"
        "\(asks)(?<cut> \(atTime))",
        // "What did we talk about in December", not "What did we talk about December"
        "(?:\(asksAbout)|\(give)\(things)\(that(doneAbout)))(?<cut> \(inTime))",
        // "Last quarter, what did we agree on"
        "(?<cut>\(atTime)(?:,|:| [-–])? )(?:\(asks)|\(asksAbout))",
        // "In December, any decisions"
        "(?<cut>(?:\(inTime),?|\(atTime)(?:,|:| [-–])) )\(requests)",
        // "Action items from the first week of January", "Sum up our calls since Monday"
        "(?:\(requests)|\(tell)\(meetings))(?<cut>,? \(ofTime))",
        // "A summary for December"
        "\(give)\(modifiers)\(recap)(?<cut> (?:for|on) <(?:day|period|year|adverb)>)",
        // "The December highlights"
        "\(give)\(modifiers)(?<cut><(?:day|weekday|period|adverb)>(?:'s)? )(?:\(meeting)s? )?\(modifiers)\(noun)(?: (?:and )?\(modifiers)\(noun))*",
        // "Catch me up on December", "Friday's meeting", "2025"
        "(?<cut>(?:\(tell))?(?:\(modifiers)(?:(?:on )?\(ofTime)|<year>)|\(timedMeeting)))",
    ].map { try! NSRegularExpression(pattern: "^\(opening)*(?<core>\($0))(?: for (?:me|us))?(?<closing>\(closing)*)[?!. ]*$", options: .caseInsensitive) }
}

extension String {
    /// With each word of 6 or more letters that is 2 changes or fewer from
    /// one of `words`, lowercased, in place of that word: "meetigns" is
    /// "meetings". A start of a word of `words`, or a word that starts with
    /// one, stays: "happen" and "decision" are right.
    func correctingTypingErrors(toward words: [String]) -> String {
        replacing(/[A-Za-z]{6,}/) { match in
            let word = match.0.lowercased()
            return words.first { !$0.hasPrefix(word) && !word.hasPrefix($0) && $0.difference(from: word).count <= 2 } ?? String(match.0)
        }
    }
}
