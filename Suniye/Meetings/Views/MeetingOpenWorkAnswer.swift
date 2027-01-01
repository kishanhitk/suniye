import SwiftUI

/// The answer of Ask your meetings to a question for a list of open work:
/// the open action items of the meetings that it picks, and for a due time
/// that passed the done ones too, read again at each change of a summary. A row that the user checks here stays, struck
/// through, while this view shows.
struct MeetingOpenWorkAnswer: View {

    let meetings: MeetingCoordinator
    let ask: MeetingOpenWorkAsk
    /// The finished meetings of the scope when the user asked.
    let meetingIDs: Set<UUID>
    @State private var list: MeetingOpenWorkList?
    @State private var checks = MeetingItemChecks()
    @State private var actions = MeetingActions()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let list {
                content(list)
            } else {
                Text("Reading your meetings…")
                    .foregroundStyle(MainWindowPalette.secondaryText)
            }
        }
        .meetingActionDialogs(actions, meetings: meetings)
        .task(id: ListTextLoad(value: meetingIDs, revision: meetings.listTextRevision)) {
            let source = await meetings.openWorkSource(of: meetingIDs)
            let built = await MeetingOpenWorkList.make(ask, groups: source.groups, meetings: source.meetings, checkedHere: checks.checkedHere, calendar: .current)
            guard !Task.isCancelled else { return }
            checks.publish(source.groups.flatMap(\.rows))
            list = built
        }
    }

    @ViewBuilder
    private func content(_ list: MeetingOpenWorkList) -> some View {
        if let noMeetings = MeetingOpenWorkText.noMeetings(ask.work, list: list) {
            Text(noMeetings)
        } else {
            Text(MeetingOpenWorkText.heading(ask.work))
                .font(AppTypography.bodyMedium)
            if !list.rows.isEmpty {
                MeetingAnswerScroll {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(list.rows.prefix(MeetingOpenWorkText.shownRows)) { row in
                            rowView(row)
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(MeetingOpenWorkText.lines(ask.work, list: list, shownRows: MeetingOpenWorkText.shownRows), id: \.self) { Text(numbers: $0) }
            }
            .foregroundStyle(MainWindowPalette.secondaryText)
            HStack(spacing: 12) {
                if !MeetingOpenWorkText.notes(ask.work, list: list, shownRows: MeetingOpenWorkText.shownRows).isEmpty {
                    Button("Open action items") {
                        meetings.listScope = .openActionItems
                    }
                }
                if !list.rows.isEmpty {
                    MeetingAnswerCopyButton(text: MeetingOpenWorkText.copy(list.rows, done: { checks.isDone($0.row) }, label: { label(of: $0.meeting) }))
                }
            }
        }
    }

    private func rowView(_ row: MeetingOpenWorkList.Row) -> some View {
        let id = row.row.meetingID
        let detail = [label(of: row.meeting), row.due.map(MeetingOpenWorkText.due)].compactMap(\.self).joined(separator: " · ")
        return MeetingActionItemRowView(
            row: row.row,
            text: row.text,
            detail: detail,
            done: checks.isDone(row.row),
            canCheck: meetings.canCheckActionItems(of: id),
            reminders: meetings.reminderSync,
            toggle: { checks.toggle(row.row, done: $0, from: .ask, meetings: meetings) },
            open: { meetings.openSummary(of: id) },
            addToReminders: { actions.addToReminders(id, key: row.row.item.key, meetings: meetings) }
        )
    }

    /// "Standup · Today".
    private func label(of meeting: MeetingOpenWorkList.Meeting) -> String {
        "\(meeting.title) · \(MeetingDayText.text(meeting.startedAt, now: meetings.agenda.today))"
    }
}
