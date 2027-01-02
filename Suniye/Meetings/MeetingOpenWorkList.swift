import Foundation

struct MeetingOpenWorkAsk: Hashable, Sendable {
    let work: MeetingOpenWork
    let asked: Date
    /// The lowercased first names of the user in the events of the meetings.
    let selfNames: Set<String>
    /// The meetings whose title the question names, when it names one: a
    /// rename after the question does not change them.
    let titled: Set<UUID>?
    /// The list holds the done items too: for a due time that passed, and on
    /// the page of a meeting for "all" or "every" action item with no word
    /// such as "open".
    let includesDone: Bool

    init(work: MeetingOpenWork, asked: Date, selfNames: Set<String>, titled: Set<UUID>?, onPage: Bool = false) {
        self.work = work
        self.asked = asked
        self.selfNames = selfNames
        self.titled = titled
        includesDone = work.due?.includesDone == true || onPage && work.asksEveryItem
    }
}

/// The rows, newest meeting first, or nearest due day first for upcoming
/// work, and counts of the items it cannot place.
struct MeetingOpenWorkList: Equatable, Sendable {
    struct Row: Equatable, Identifiable, Sendable {
        let row: MeetingActionItemRow
        let meeting: Meeting
        let due: DateInterval?
        /// The item as the list shows it: "tomorrow" of yesterday's meeting
        /// is today's date, and a label of an older summary is a pronoun.
        /// The row keeps the item's own words for its key.
        let text: String
        var id: String { row.id }
    }

    /// `other`: the one other person of a call, who owns its items that
    /// "They" or "Them" start.
    struct Meeting: Equatable, Sendable {
        let id: UUID
        let title: String
        let startedAt: Date
        let endedAt: Date?
        let other: String?
    }

    private enum Fit { case inside, outside, overdue, unplaced }

    let rows: [Row]
    /// The meetings that the question picks, and those of them whose saved
    /// summary was read.
    let meetingCount: Int, summaryCount: Int
    /// The items with no due day or a due time that only overlaps the
    /// question's, with no owner, and with a due day before today: the open
    /// ones, and the done ones too when the list holds them.
    let undated: Int, unnamed: Int, overdue: Int
    let includesDone: Bool

    /// `groups`: the items of each summary that was read. `checkedHere`: the
    /// rows that the user checked in this list stay.
    init(_ ask: MeetingOpenWorkAsk, groups: [MeetingActionItemGroup], meetings: [Meeting], checkedHere: Set<String>, calendar: Calendar) {
        let work = ask.work
        let started = work.meetings.flatMap { MeetingOpenWork.days(of: $0, now: ask.asked, calendar: calendar, back: true) }
        let picked = meetings.filter { meeting in
            let inTime = work.meetings == nil || started.map { $0.start <= meeting.startedAt && meeting.startedAt < $0.end } == true
            return inTime && ask.titled?.contains(meeting.id) ?? true
        }
        let picks = Dictionary(picked.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let window = work.due.flatMap { MeetingOpenWork.dueWindow(of: $0, now: ask.asked, calendar: calendar) }
        let today = calendar.startOfDay(for: ask.asked)
        var rows: [Row] = []
        var summaryCount = 0, undated = 0, unnamed = 0, overdue = 0
        for group in groups {
            guard let meeting = picks[group.meetingID] else { continue }
            summaryCount += 1
            for row in group.rows where !row.item.isDone || ask.includesDone || checkedHere.contains(row.id) {
                let counts = !row.item.isDone || ask.includesDone
                let due = MeetingOpenWork.due(of: row.item.text, said: meeting.startedAt, calendar: calendar)
                // "this week", said on Monday, is still to come on Wednesday.
                let open = if case .upcoming = work.due, let due, due.end > today { DateInterval(start: max(due.start, today), end: due.end) } else { due }
                // An item said after the end of the time cannot be due in it.
                let fit: Fit = if let window, meeting.startedAt >= window.end {
                    .outside
                } else if let window, let due = open {
                    if due.start >= window.start && due.end <= window.end { .inside }
                    else if due.start < window.end && window.start < due.end { .unplaced }
                    // An item due before a passed time is outside it, not overdue.
                    else if due.end <= min(window.start, today), work.due?.isPassed != true { .overdue }
                    else { .outside }
                } else {
                    window == nil ? .inside : .unplaced
                }
                if work.whose != .everyone {
                    let holds = work.whose.holds(MeetingOpenWork.itemOwners(of: row.item.text, selfNames: ask.selfNames), other: meeting.other)
                    if holds == nil, fit != .outside, counts {
                        unnamed += 1
                    }
                    guard holds == true else { continue }
                }
                switch fit {
                case .inside:
                    let text = MeetingTime.dated(MeetingPronouns.withoutLabels(row.item.text), startedAt: meeting.startedAt, endedAt: meeting.endedAt, now: ask.asked, calendar: calendar)
                    rows.append(Row(row: row, meeting: meeting, due: due, text: text))
                case .unplaced: undated += counts ? 1 : 0
                case .overdue: overdue += counts ? 1 : 0
                case .outside: break
                }
            }
        }
        self.rows = if case .upcoming = work.due {
            rows.enumerated().sorted { ($0.element.due?.end ?? .distantFuture, $0.offset) < ($1.element.due?.end ?? .distantFuture, $1.offset) }.map(\.element)
        } else {
            rows
        }
        meetingCount = picked.count
        self.summaryCount = summaryCount
        self.undated = undated
        self.unnamed = unnamed
        self.overdue = overdue
        includesDone = ask.includesDone
    }

    /// The list, built off the main actor: a library can hold thousands of
    /// items.
    @concurrent
    static func make(_ ask: MeetingOpenWorkAsk, groups: [MeetingActionItemGroup], meetings: [Meeting], checkedHere: Set<String>, calendar: Calendar) async -> MeetingOpenWorkList {
        MeetingOpenWorkList(ask, groups: groups, meetings: meetings, checkedHere: checkedHere, calendar: calendar)
    }
}

/// The text of an open work answer. It tells what the summaries hold, never
/// that the user has nothing to do.
enum MeetingOpenWorkText {
    /// The rows that an answer shows; the notes count the rest.
    static let shownRows = 20

    /// "Your open action items due today", "Tom’s open action items from
    /// Standup", "Open action items of Tom and you from yesterday’s meetings".
    /// A list that holds the done items too has no "open".
    static func heading(_ ask: MeetingOpenWorkAsk) -> String {
        let work = ask.work
        let items = ask.includesDone ? "action items" : "open action items", first = items.prefix(1).uppercased() + items.dropFirst()
        var text = switch work.whose {
        case .everyone: first
        case .others: "\(first) of other people"
        case let .owners(owners):
            switch people(owners, possessive: false) {
            case ["you"]: "Your \(items)"
            case let names where names.count == 1: "\(names[0])’s \(items)"
            case let names: "\(first) of \(names.dropLast().joined(separator: ", ")) and \(names[names.count - 1])"
            }
        }
        text += work.due.map { $0 == .overdue ? " that are overdue" : " due " + dueTime($0) } ?? ""
        if let titles = work.titles {
            text += " from " + titles.joined(separator: " and ") + (work.meetingTime.map { " (\($0))" } ?? "")
        } else if let time = work.meetingTime {
            text += " from \(time)’s meetings"
        }
        return text
    }

    /// The answer on the page of one meeting: the heading, each shown row as
    /// a list item with a link to the summary, the lines, and the day of the
    /// question, as the answer is saved. A done item ends with "(done)".
    static func answer(_ ask: MeetingOpenWorkAsk, list: MeetingOpenWorkList) -> MeetingAnswer {
        let heading = MeetingAnswer.Sentence(text: heading(ask), cite: nil, start: .line)
        let rows = list.rows.prefix(shownRows).map { row in
            MeetingAnswer.Sentence(text: row.row.item.isDone ? MeetingActionItems.saidDone(row.text) : row.text, cite: nil, summaryOf: row.meeting.id, start: .item)
        }
        let lines = lines(ask.work, list: list, shownRows: shownRows, namesSource: false) + ["As of \(MeetingDayText.withWeekday(ask.asked))."]
        return MeetingAnswer(sentences: [heading] + rows + lines.map { MeetingAnswer.Sentence(text: $0, cite: nil, start: .line) })
    }

    /// The source of the rows when `namesSource`, the meetings with no
    /// summary, and `notes`.
    static func lines(_ work: MeetingOpenWork, list: MeetingOpenWorkList, shownRows: Int, namesSource: Bool = true) -> [String] {
        let summaries = summaries(list.summaryCount)
        let open = list.includesDone ? "" : "open "
        var lines: [String] = []
        if !list.rows.isEmpty {
            if namesSource, list.rows.count <= shownRows { lines.append("From the \(summaries).") }
        } else if list.summaryCount > 0, let due = work.due {
            let owner = switch work.whose {
            case .everyone: ""
            case .others: " of other people"
            case let .owners(owners): " of " + or(people(owners, possessive: true))
            }
            let said = switch due {
            case .overdue: "was due before today."
            case .passed: "was due \(dueTime(due))."
            default: "is due \(dueTime(due))."
            }
            lines.append("No \(open)action item\(owner) in the \(summaries) says that it " + said)
        } else if list.summaryCount > 0 {
            let none = switch work.whose {
            case .everyone: "The \(summaries) \(list.summaryCount == 1 ? "has" : "have") no \(open)action items."
            case .others: "No \(open)action item in the \(summaries) names another person."
            case let .owners(owners): "No \(open)action item in the \(summaries) names \(or(people(owners, possessive: false)))."
            }
            lines.append(none)
        }
        let unread = list.meetingCount - list.summaryCount
        if unread > 0 {
            lines.append("No summary was read for \(count(unread, "meeting")).")
        }
        return lines + notes(work, list: list, shownRows: shownRows)
    }

    /// The items that the rows do not show; Open action items lists the open ones.
    static func notes(_ work: MeetingOpenWork, list: MeetingOpenWorkList, shownRows: Int) -> [String] {
        var notes: [String] = []
        if list.rows.count > shownRows {
            notes.append("\(list.rows.count - shownRows) more, from the \(summaries(list.summaryCount)).")
        }
        func items(_ count: Int, _ one: String, _ many: String) -> String {
            "\(Self.count(count, list.includesDone ? "item" : "open item")) \(count == 1 ? one : many)"
        }
        if list.overdue > 0 {
            notes.append(items(list.overdue, "gives", "give") + " a due day before today.")
        }
        if list.undated > 0, let due = work.due {
            let could = switch due {
            case .overdue: "be overdue"
            case .passed: "have been due " + dueTime(due)
            default: "be due " + dueTime(due)
            }
            notes.append(items(list.undated, "does not give a due day. It", "do not give a due day. They") + " can \(could).")
        }
        let whose: String? = switch work.whose {
        case .everyone: nil
        case .others: "work of other people"
        case let .owners(owners): or(people(owners, possessive: true))
        }
        if list.unnamed > 0, let whose {
            notes.append(items(list.unnamed, "does not say who does it. It", "do not say who does them. They") + " can be \(whose).")
        }
        return notes
    }

    /// "You have no meetings from yesterday.", when no meeting is picked.
    static func noMeetings(_ work: MeetingOpenWork, list: MeetingOpenWorkList) -> String? {
        guard list.meetingCount == 0, let time = work.meetingTime else { return nil }
        return work.titles.map { "You have no meetings named \($0.joined(separator: " or ")) from \(time)." } ?? MeetingLibraryPrompt.noMeetings(from: time)
    }

    /// "Due Wed 17 Dec", or "Due by Sun 21 Dec" for a week.
    static func due(_ interval: DateInterval) -> String {
        let format = Date.FormatStyle.dateTime.weekday(.abbreviated).day().month(.abbreviated)
        return interval.duration > 86_400 * 1.5 ? "Due by \(interval.end.addingTimeInterval(-1).formatted(format))" : "Due \(interval.start.formatted(format))"
    }

    /// One task line per row: "- [ ] text (Standup · Today)".
    static func copy(_ rows: [MeetingOpenWorkList.Row], done: (MeetingOpenWorkList.Row) -> Bool, label: (MeetingOpenWorkList.Row) -> String) -> String {
        rows.map { "- \(done($0) ? "[x]" : "[ ]") \($0.text) (\(label($0)))" }.joined(separator: "\n")
    }

    private static func dueTime(_ due: MeetingOpenWork.Due) -> String {
        switch due {
        case let .within(time): MeetingOpenWork.phrase(of: time)
        case let .by(time): "by " + MeetingOpenWork.phrase(of: time)
        case let .before(time): "before " + MeetingOpenWork.phrase(of: time)
        case .overdue: "before today"
        case let .passed(time, _) where time.kind == .weekday: "last " + MeetingOpenWork.phrase(of: time)
        case let .passed(time, _): MeetingOpenWork.phrase(of: time)
        // The list of "this week" starts today.
        case .upcoming(MeetingOpenWork.Time(kind: .week, offset: 0)): "from today to the end of this week"
        case let .upcoming(time): time.map(MeetingOpenWork.phrase(of:)) ?? "from today on"
        }
    }

    private static func summaries(_ count: Int) -> String {
        count == 1 ? "summary of 1 meeting" : "summaries of \(count) meetings"
    }

    private static func count(_ count: Int, _ noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }

    /// The names, sorted, then "you": "Anne-Marie", "Tom’s", "yours".
    private static func people(_ owners: Set<MeetingOpenWork.Owner>, possessive: Bool) -> [String] {
        let names = owners.compactMap { owner -> String? in
            guard case let .person(name) = owner else { return nil }
            return name.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: "-") + (possessive ? "’s" : "")
        }
        return names.sorted() + (owners.contains(.user) ? [possessive ? "yours" : "you"] : [])
    }

    private static func or(_ names: [String]) -> String {
        names.count < 2 ? names.joined() : names.dropLast().joined(separator: ", ") + " or " + names[names.count - 1]
    }
}

extension MeetingOpenWork {
    var meetingTime: String? { meetings.map(Self.phrase) }

    static func phrase(of time: Time) -> String {
        switch time.kind {
        case .day: ["yesterday", "today", "tomorrow"][time.offset + 1]
        case .week: ["last week", "this week", "next week"][time.offset + 1]
        case .weekday: weekdayNames[time.offset - 1].capitalized
        }
    }
}

extension MeetingOpenWorkList.Meeting {
    init(_ record: MeetingRecord) {
        self.init(id: record.id, title: record.title, startedAt: record.startedAt, endedAt: record.endedAt, other: MeetingAnswerPrompt.otherPerson(record.speakerLabels)?.lowercased())
    }
}
