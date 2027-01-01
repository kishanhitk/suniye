import Foundation

/// The answer to a `MeetingFacts` question over the meetings as they are
/// now: a heading, one row for each meeting or person, and notes.
struct MeetingFactsAnswer {
    /// A meeting as the answer reads it.
    struct Meeting {
        let id: UUID
        let title: String
        let startedAt: Date
        /// Nil when the meeting has no end.
        let length: TimeInterval?
        let hasInvitation: Bool
        /// The invited people who are not the user, with no email addresses.
        let names: [String]

        /// `me`: the user's email addresses, lowercased.
        init(_ record: MeetingRecord, me: Set<String>) {
            id = record.id
            title = record.title
            startedAt = record.startedAt
            length = record.meetingLength
            hasInvitation = record.event != nil
            names = MeetingLibraryMeeting(record, me: me).attendees
        }
    }

    struct Row: Identifiable {
        let id: String
        let text: String
        /// The meeting that the row opens; nil for a person.
        let meeting: UUID?
    }

    static let shownRows = 20

    let heading: String
    let rows: [Row]
    let notes: [String]

    /// The answer as plain text, for Copy.
    var text: String {
        ([heading] + rows.map(\.text) + notes).joined(separator: "\n")
    }

    /// `scope`: "in this folder", "with Priya Shah"; nil for all meetings.
    init(_ facts: MeetingFacts, meetings: [Meeting], scope: String?, calendar: Calendar) {
        let picked = meetings.filter { facts.holds($0.startedAt) }.sorted { $0.startedAt > $1.startedAt }
        let words = Words(scope: scope, time: facts.time)
        guard !picked.isEmpty else {
            self.init(heading: "No meetings\(words.after).", rows: [], of: 0, notes: [])
            return
        }
        let row = { (meeting: Meeting) -> Row in
            let clock = meeting.startedAt.formatted(Date.FormatStyle(date: .omitted, time: .shortened, calendar: calendar, timeZone: calendar.timeZone))
            let parts = [meeting.title, MeetingLibraryPrompt.day(meeting.startedAt, calendar: calendar), clock] + [meeting.length.map(MeetingDurationText.text)].compactMap(\.self)
            return Row(id: meeting.id.uuidString, text: parts.joined(separator: ", "), meeting: meeting.id)
        }
        let known = picked.compactMap(\.length)
        let total = MeetingDurationText.text(known.reduce(0, +))
        let unknown = picked.count - known.count
        let lengthNote = unknown == 0 || known.isEmpty ? [] : ["\(Words.count(unknown, "meeting")) \(unknown == 1 ? "has" : "have") no length."]
        let noLength = known.isEmpty ? ["No meeting has a length."] : []
        let all = words.meetings(picked.count)
        switch facts.kind {
        case .count, .list:
            let heading = known.isEmpty ? "\(all):"
                : unknown == 0 ? "\(all), \(total)\(picked.count == 1 ? "" : " in all"):"
                : "\(all), \(total) in the \(known.count) with a length:"
            self.init(heading: heading, rows: picked.prefix(Self.shownRows).map(row), of: picked.count, notes: lengthNote + noLength)
        case .time:
            let heading = known.isEmpty ? "\(all):" : unknown == 0 ? "\(total) in \(all):" : "\(total) in \(known.count) of the \(all):"
            self.init(heading: heading, rows: picked.prefix(Self.shownRows).map(row), of: picked.count, notes: lengthNote + noLength)
        case .longest, .shortest:
            let rank = facts.kind == .longest ? "longest" : "shortest"
            let ranked = picked.compactMap { meeting in meeting.length.map { (meeting, $0) } }
                .sorted { facts.kind == .longest ? $0.1 > $1.1 : $0.1 < $1.1 }
                .prefix(3)
                .map(\.0)
            guard !ranked.isEmpty else {
                self.init(heading: "No meeting\(words.after) has a length.", rows: [], of: 0, notes: [])
                return
            }
            let heading = unknown == 0 ? "The \(rank) \(ranked.count == 1 ? "meeting" : "meetings")\(words.after):"
                : known.count == 1 ? "The only meeting\(words.after) with a length:"
                : "The \(rank) of the \(known.count) meetings\(words.after) with a length:"
            self.init(heading: heading, rows: ranked.map(row), of: ranked.count, notes: lengthNote)
        case .people:
            self.init(people: picked, words: words)
        }
    }

    /// `rows`: the first rows of `count`.
    private init(heading: String, rows: [Row], of count: Int, notes: [String]) {
        self.heading = heading
        self.rows = rows
        self.notes = notes + (rows.count < count ? ["Shows \(rows.count) of \(count)."] : [])
    }

    /// The invited people of `picked`, the most meetings first. An
    /// invitation does not show who joined.
    private init(people picked: [Meeting], words: Words) {
        let invited = picked.filter(\.hasInvitation)
        guard !invited.isEmpty else {
            self.init(heading: picked.count == 1 ? "The meeting\(words.after) has no invitation." : "None of the \(words.meetings(picked.count)) has an invitation.", rows: [], of: 0, notes: [])
            return
        }
        var counts: [String: (name: String, meetings: Int)] = [:]
        for meeting in invited {
            for name in Set(meeting.names.map { $0.lowercased() }) {
                let shown = counts[name]?.name ?? meeting.names.first { $0.lowercased() == name } ?? name
                counts[name] = (shown, (counts[name]?.meetings ?? 0) + 1)
            }
        }
        let people = counts.values.sorted { $0.meetings != $1.meetings ? $0.meetings > $1.meetings : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let noun = invited.count == 1 ? "The invitation" : "The invitations"
        let subject = invited.count < picked.count ? "\(noun) of \(invited.count) of the \(words.meetings(picked.count))"
            : "\(noun) of the \(words.meetings(picked.count))"
        let verb = invited.count == 1 ? "lists" : "list"
        let heading = people.isEmpty ? "\(subject) \(verb) no other names." : "\(subject) \(verb) \(Words.count(people.count, "name")):"
        let uninvited = picked.count - invited.count
        let nameless = people.isEmpty ? 0 : invited.filter { $0.names.isEmpty }.count
        let notes = (uninvited == 0 ? [] : ["\(Words.count(uninvited, "meeting")) \(uninvited == 1 ? "has" : "have") no invitation."])
            + (nameless == 0 ? [] : ["\(Words.count(nameless, "invitation")) \(nameless == 1 ? "lists" : "list") no other name."])
            + ["Invitations do not show who joined."]
        let rows = people.map { Row(id: $0.name.lowercased(), text: "\($0.name), \(Words.count($0.meetings, "meeting"))", meeting: nil) }
        self.init(heading: heading, rows: Array(rows.prefix(Self.shownRows)), of: rows.count, notes: notes)
    }

    /// The words for the meetings of the question: "5 meetings with Priya
    /// Shah from last week".
    private struct Words {
        let scope: String?
        let time: String?

        /// " in this folder from last week", or "" for all meetings.
        var after: String {
            [scope, time].compactMap(\.self).map { " " + $0 }.joined()
        }

        func meetings(_ count: Int) -> String {
            Self.count(count, "meeting") + after
        }

        static func count(_ count: Int, _ noun: String) -> String {
            "\(count) \(noun)\(count == 1 ? "" : "s")"
        }
    }
}
