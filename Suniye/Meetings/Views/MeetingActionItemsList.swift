import SwiftUI

/// One row of Open action items: one item of one meeting.
struct MeetingActionItemRow: Identifiable, Equatable {
    let meetingID: UUID
    let item: MeetingActionItem

    var id: String {
        "\(meetingID.uuidString)/\(item.key)"
    }
}

/// Open action items: the open items of every finished meeting, by
/// meeting, newest first. A row that the user checks here stays, struck
/// through, until the page goes or shows all meetings.
struct MeetingActionItemsList: View {
    let meetings: MeetingCoordinator
    let groups: [MeetingActionItemGroup]
    let query: String
    /// The rows that the user checked in this visit of the list.
    let checkedHere: Set<String>
    /// The state that a row shows while its check saves.
    let saving: [String: Bool]
    let toggle: (MeetingActionItemRow, Bool) -> Void

    var body: some View {
        let shown = Self.shown(groups, query: query, checkedHere: checkedHere)
        if shown.isEmpty {
            if query.isEmpty {
                EmptyStateCard(icon: "checklist", title: "No Open Action Items", detail: "Action items from your summaries show here.")
            } else {
                EmptyStateCard(icon: "magnifyingglass", title: "No Matches", detail: "No action items match this search.")
            }
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(shown, id: \.meetingID) { entry in
                    if let record = meetings.record(entry.meetingID) {
                        header(record)
                        let canCheck = meetings.canCheckActionItems(of: record.id)
                        ForEach(entry.rows) { row in
                            rowView(row, canCheck: canCheck)
                        }
                    }
                }
            }
        }
    }

    /// The rows that the search finds: open ones, and the ones checked in
    /// this visit.
    static func shown(_ groups: [MeetingActionItemGroup], query: String, checkedHere: Set<String>) -> [(meetingID: UUID, rows: [MeetingActionItemRow])] {
        groups.compactMap { group in
            let rows = group.items.map { MeetingActionItemRow(meetingID: group.meetingID, item: $0) }.filter { row in
                (!row.item.isDone || checkedHere.contains(row.id))
                    && (query.isEmpty || row.item.text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil)
            }
            return rows.isEmpty ? nil : (group.meetingID, rows)
        }
    }

    private func header(_ record: MeetingRecord) -> some View {
        Button {
            open(record.id)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(record.title)
                    .font(AppTypography.bodyMedium)
                    .lineLimit(1)
                Text(numbers: MeetingDayText.text(record.startedAt))
                    .font(AppTypography.body)
                    .foregroundStyle(MainWindowPalette.secondaryText)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 18)
        .padding(.bottom, 4)
    }

    @ViewBuilder
    private func rowView(_ row: MeetingActionItemRow, canCheck: Bool) -> some View {
        let done = saving[row.id] ?? row.item.isDone
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if canCheck {
                Toggle(isOn: Binding(get: { done }, set: { toggle(row, $0) })) {
                    EmptyView()
                }
                .toggleStyle(.checkbox)
                .labelsHidden()
                .accessibilityLabel(row.item.text)
            }
            Button {
                open(row.meetingID)
            } label: {
                Text(row.item.text)
                    .font(AppTypography.body)
                    .strikethrough(done)
                    .foregroundStyle(done || !canCheck ? MainWindowPalette.secondaryText : Color.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 6)
    }

    private func open(_ id: UUID) {
        meetings.openMeetingTab = .summary
        meetings.openMeetingID = id
    }
}
