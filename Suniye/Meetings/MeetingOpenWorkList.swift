import Foundation

/// A question of Ask your meetings that the open action items answer.
struct MeetingOpenWorkAsk: Hashable {
    let work: MeetingOpenWork
    let asked: Date
    /// The lowercased first names of the user in the events of the meetings.
    let selfNames: Set<String>
}

/// The open action items that answer a question, newest meeting first, and
/// the open items that it cannot place.
struct MeetingOpenWorkList: Equatable {
    struct Row: Equatable, Identifiable {
        let row: MeetingActionItemRow
        let meeting: Meeting
        /// The day or the week that the item text names.
        let due: DateInterval?

        var id: String { row.id }
    }

    /// A finished meeting of the scope.
    struct Meeting: Equatable {
        let id: UUID
        let title: String
        let startedAt: Date
        /// The lowercased first name of the one other person of a call, who
        /// owns its items that "They" or "Them" start.
        let other: String?
    }

    private enum Fit {
        case inside, outside, overdue
        /// No due day, or a due time that only overlaps the question's, such
        /// as "this week" for "today".
        case unplaced
    }

    let rows: [Row]
    /// The meetings that the question picks.
    let meetingCount: Int
    /// The picked meetings whose saved summary was read.
    let summaryCount: Int
    /// Open items that the due time cannot place: their text names no day
    /// that code reads, or a time that is longer than the question's.
    let undated: Int
    /// Open items that the owner leaves out because their text names no one.
    let unnamed: Int
    /// Open items that a question for a later time leaves out because they
    /// give a due day before today.
    let overdue: Int

    /// `groups`: the items of each meeting whose saved summary was read, also
    /// with no item. `meetings`: the finished meetings of the scope, newest
    /// first. `checkedHere`: the rows that the user checked in this list;
    /// they stay.
    init(_ ask: MeetingOpenWorkAsk, groups: [MeetingActionItemGroup], meetings: [Meeting], checkedHere: Set<String>, calendar: Calendar) {
        let work = ask.work
        var picked = meetings
        if let titles = work.titles {
            picked = picked.filter { titles.contains($0.title) }
        }
        switch work.meetings {
        case let .newest(count):
            picked = Array(picked.prefix(count))
        case let .within(time):
            let window = MeetingOpenWork.meetingWindow(of: time, now: ask.asked, calendar: calendar)
            picked = picked.filter { meeting in window.map { $0.start <= meeting.startedAt && meeting.startedAt < $0.end } == true }
        case nil:
            break
        }
        let picks = Dictionary(picked.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let window = work.due.flatMap { MeetingOpenWork.dueWindow(of: $0, now: ask.asked, calendar: calendar) }
        var rows: [Row] = []
        var summaryCount = 0
        var undated = 0
        var unnamed = 0
        var overdue = 0
        let today = calendar.startOfDay(for: ask.asked)
        for group in groups {
            guard let meeting = picks[group.meetingID] else { continue }
            summaryCount += 1
            for row in group.rows where !row.item.isDone || checkedHere.contains(row.id) {
                let due = MeetingOpenWork.due(of: row.item.text, said: meeting.startedAt, calendar: calendar)
                let fit: Fit = if work.due == nil {
                    .inside
                } else if let due, let window {
                    if due.start >= window.start && due.end <= window.end {
                        .inside
                    } else if due.start < window.end && window.start < due.end {
                        .unplaced
                    } else if due.end <= today && due.end <= window.start {
                        .overdue
                    } else {
                        .outside
                    }
                } else {
                    .unplaced
                }
                if !work.owners.isEmpty {
                    let owners = MeetingOpenWork.owners(of: row.item.text, selfNames: ask.selfNames, other: meeting.other)
                    if owners.isEmpty {
                        if fit != .outside, !row.item.isDone {
                            unnamed += 1
                        }
                        continue
                    }
                    guard !owners.isDisjoint(with: work.owners) else { continue }
                }
                switch fit {
                case .inside:
                    rows.append(Row(row: row, meeting: meeting, due: due))
                case .unplaced:
                    if !row.item.isDone {
                        undated += 1
                    }
                case .overdue:
                    if !row.item.isDone {
                        overdue += 1
                    }
                case .outside:
                    break
                }
            }
        }
        self.rows = rows
        meetingCount = picked.count
        self.summaryCount = summaryCount
        self.undated = undated
        self.unnamed = unnamed
        self.overdue = overdue
    }
}

/// The text of an open work answer.
enum MeetingOpenWorkText {
    /// "Your open action items due today", "Tom's open action items from
    /// Standup", "Open action items of Tom and you from yesterday's meetings".
    static func heading(_ work: MeetingOpenWork) -> String {
        let names = work.owners.compactMap { owner -> String? in
            if case let .person(name) = owner { displayName(name) } else { nil }
        }.sorted() + (work.owners.contains(.user) ? ["you"] : [])
        var text: String
        switch names.count {
        case 0: text = "Open action items"
        case 1 where names[0] == "you": text = "Your open action items"
        case 1: text = "\(names[0])’s open action items"
        default: text = "Open action items of \(names.dropLast().joined(separator: ", ")) and \(names.last ?? "")"
        }
        if let due = work.due {
            text += " " + dueText(due)
        }
        if let titles = work.titles {
            text += " from " + titles.joined(separator: " and ")
            if let time = work.meetingTime {
                text += " (\(time))"
            }
        } else if case let .newest(count) = work.meetings {
            text += count == 1 ? " from your last meeting" : " from your last \(count) meetings"
        } else if let time = work.meetingTime {
            text += " from \(time)’s meetings"
        }
        return text
    }

    /// What the summaries do not hold, never that the user has nothing to
    /// do: "No open action item of yours in the summaries of 8 meetings says that
    /// it is due today."
    private static func none(_ work: MeetingOpenWork, meetingCount: Int) -> String {
        let summaries = summaries(meetingCount)
        guard let due = work.due else {
            return work.owners.isEmpty ? "The \(summaries) \(meetingCount == 1 ? "has" : "have") no open action items." : "No open action item in the \(summaries) names \(people(work.owners))."
        }
        let owner = work.owners.isEmpty ? "" : " of " + possessive(work.owners)
        let when = switch due {
        case .overdue: "that it was due before today"
        case let .within(time, onOrBefore): "that it is due " + (onOrBefore ? "by " : "") + MeetingOpenWork.phrase(of: time, due: true)
        }
        return "No open action item\(owner) in the \(summaries) says \(when)."
    }

    /// The lines under the rows: the summaries that they come from, the
    /// meetings with no summary and the items that the rows do not show.
    static func lines(_ work: MeetingOpenWork, list: MeetingOpenWorkList, shownRows: Int) -> [String] {
        var lines: [String] = []
        if list.rows.isEmpty {
            if list.summaryCount > 0 {
                lines.append(none(work, meetingCount: list.summaryCount))
            }
        } else if list.rows.count <= shownRows {
            lines.append("From the \(summaries(list.summaryCount)).")
        }
        let unread = list.meetingCount - list.summaryCount
        if unread > 0 {
            lines.append(unread == 1 ? "No summary was read for 1 meeting." : "No summary was read for \(unread) meetings.")
        }
        return lines + notes(work, list: list, shownRows: shownRows)
    }

    /// "You have no meetings from yesterday.", "You have no meetings named
    /// Standup from yesterday."; nil when the question picks a meeting.
    static func noMeetings(_ work: MeetingOpenWork, list: MeetingOpenWorkList) -> String? {
        guard list.meetingCount == 0, let time = work.meetingTime else { return nil }
        guard let titles = work.titles else { return MeetingLibraryPrompt.noMeetings(from: time) }
        return "You have no meetings named \(titles.joined(separator: " or ")) from \(time)."
    }

    private static func summaries(_ count: Int) -> String {
        count == 1 ? "summary of 1 meeting" : "summaries of \(count) meetings"
    }

    /// "you", "Tom", "Tom or you".
    private static func people(_ owners: Set<MeetingOpenWork.Owner>) -> String {
        let names = owners.compactMap { owner -> String? in
            if case let .person(name) = owner { displayName(name) } else { nil }
        }.sorted() + (owners.contains(.user) ? ["you"] : [])
        return names.count < 2 ? names.joined() : names.dropLast().joined(separator: ", ") + " or " + (names.last ?? "")
    }

    /// The open items that the rows do not show: Open action items lists
    /// them.
    /// A count of the items that the question cannot place also says that
    /// they can answer it: "They can be due today."
    static func notes(_ work: MeetingOpenWork, list: MeetingOpenWorkList, shownRows: Int) -> [String] {
        var notes: [String] = []
        if list.rows.count > shownRows {
            notes.append("\(list.rows.count - shownRows) more, from the \(summaries(list.summaryCount)).")
        }
        if list.overdue > 0 {
            notes.append(list.overdue == 1 ? "1 open item gives a due day before today." : "\(list.overdue) open items give a due day before today.")
        }
        if list.undated > 0, let due = work.due {
            let when = switch due {
            case .overdue: "overdue"
            case let .within(time, onOrBefore): "due " + (onOrBefore ? "by " : "") + MeetingOpenWork.phrase(of: time, due: true)
            }
            notes.append(list.undated == 1
                ? "1 open item does not give a due day. It can be \(when)."
                : "\(list.undated) open items do not give a due day. They can be \(when).")
        }
        if list.unnamed > 0, !work.owners.isEmpty {
            let whose = possessive(work.owners)
            notes.append(list.unnamed == 1
                ? "1 open item does not say who does it. It can be \(whose)."
                : "\(list.unnamed) open items do not say who does them. They can be \(whose).")
        }
        return notes
    }

    /// "anne-marie" as "Anne-Marie".
    private static func displayName(_ name: String) -> String {
        name.split(separator: "-", omittingEmptySubsequences: false).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: "-")
    }

    /// "Tom’s", "yours", "Tom’s or yours".
    private static func possessive(_ owners: Set<MeetingOpenWork.Owner>) -> String {
        let names = owners.compactMap { owner -> String? in
            if case let .person(name) = owner { displayName(name) + "’s" } else { nil }
        }.sorted() + (owners.contains(.user) ? ["yours"] : [])
        return names.count < 2 ? names.joined() : names.dropLast().joined(separator: ", ") + " or " + (names.last ?? "")
    }

    /// "Due Wed 17 Dec", or "Due by Sun 21 Dec" for a week.
    static func due(_ interval: DateInterval) -> String {
        let format = Date.FormatStyle.dateTime.weekday(.abbreviated).day().month(.abbreviated)
        return interval.duration > 86_400 * 1.5
            ? "Due by \(interval.end.addingTimeInterval(-1).formatted(format))"
            : "Due \(interval.start.formatted(format))"
    }

    /// One task line per row: "- [ ] text (Standup · Today)".
    static func copy(_ rows: [MeetingOpenWorkList.Row], done: (MeetingOpenWorkList.Row) -> Bool, label: (MeetingOpenWorkList.Row) -> String) -> String {
        rows.map { row in
            let box = done(row) ? "[x]" : "[ ]"
            return "- \(box) \(row.row.item.text) (\(label(row)))"
        }.joined(separator: "\n")
    }

    private static func dueText(_ due: MeetingOpenWork.Due) -> String {
        switch due {
        case .overdue: "that are overdue"
        case let .within(time, onOrBefore): (onOrBefore ? "due by " : "due ") + MeetingOpenWork.phrase(of: time, due: true)
        }
    }
}

extension MeetingOpenWork {
    private static let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    /// The time of the meetings in words: "yesterday", "last week".
    var meetingTime: String? {
        if case let .within(time) = meetings { Self.phrase(of: time, due: false) } else { nil }
    }

    /// "today", "this week", "Friday"; a due time of a part of the day is
    /// the day: "this afternoon" is "today".
    static func phrase(of time: Time, due: Bool) -> String {
        switch (time.kind, time.offset) {
        case (.morning, _): due ? "today" : "this morning"
        case (.afternoon, _): due ? "today" : "this afternoon"
        case (.evening, _): due ? "today" : "this evening"
        case (.day, 0): "today"
        case (.day, 1): "tomorrow"
        case (.day, -1): "yesterday"
        case (.week, 0): "this week"
        case (.week, 1): "next week"
        case (.week, _): "last week"
        case (.month, 0): "this month"
        case (.month, _): "last month"
        case let (.weekday, weekday): weekdays[(weekday - 1) % 7]
        case (.day, _): "today"
        }
    }
}

extension MeetingOpenWorkList.Meeting {
    /// `other`: the first name of the call track, the one other person of the
    /// event.
    init(_ record: MeetingRecord) {
        self.init(
            id: record.id,
            title: record.title,
            startedAt: record.startedAt,
            other: MeetingAnswerPrompt.otherPerson(record.speakerLabels)?.lowercased()
        )
    }
}
