import SwiftUI

/// Open action items: the open items of every finished meeting, by
/// meeting, newest first. A row that the user checks here stays, struck
/// through, until the page goes or shows all meetings.
struct MeetingActionItemsList: View {
    let meetings: MeetingCoordinator
    let groups: [MeetingActionItemGroup]
    let query: String
    let checks: MeetingItemChecks
    let addToReminders: (MeetingActionItemRow) -> Void

    var body: some View {
        let shown = Self.shown(groups, query: query, checkedHere: checks.checkedHere)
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
                            MeetingActionItemRowView(
                                row: row,
                                done: checks.isDone(row),
                                canCheck: canCheck,
                                reminders: meetings.reminderSync,
                                toggle: { checks.toggle(row, done: $0, from: .list, meetings: meetings) },
                                open: { open(row.meetingID) },
                                addToReminders: { addToReminders(row) }
                            )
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
            let rows = group.rows.filter { row in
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
                Text(numbers: MeetingDayText.text(record.startedAt, now: meetings.agenda.today))
                    .font(AppTypography.body)
                    .foregroundStyle(MainWindowPalette.secondaryText)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 18)
        .padding(.bottom, 4)
    }

    private func open(_ id: UUID) {
        meetings.openMeetingTab = .summary
        meetings.openMeetingID = id
    }
}

/// One item: its check, its text, which opens its meeting, and its place
/// in Reminders. "Add to Reminders" shows while the pointer is on an open
/// item that has no reminder. Its column stays when it is hidden, so the
/// row keeps its size under the pointer.
struct MeetingActionItemRowView: View {
    let row: MeetingActionItemRow
    /// The text to show, when it is not the item's own words.
    var text: String?
    /// The meeting of the item, under its text, where no header names it.
    var detail: String?
    let done: Bool
    let canCheck: Bool
    let reminders: MeetingReminderSync
    let toggle: (Bool) -> Void
    let open: () -> Void
    let addToReminders: () -> Void
    @State private var isHovered = false
    @FocusState private var isAddFocused: Bool

    var body: some View {
        let isLinked = reminders.isLinked(row.meetingID, key: row.item.key)
        let canAdd = canCheck && !done && !isLinked
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if canCheck {
                Toggle(isOn: Binding(get: { done }, set: toggle)) {
                    EmptyView()
                }
                .toggleStyle(.checkbox)
                .labelsHidden()
                .accessibilityLabel(text ?? row.item.text)
            }
            Button(action: open) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(text ?? row.item.text)
                        .font(AppTypography.body)
                        .strikethrough(done)
                        .foregroundStyle(done || !canCheck ? MainWindowPalette.secondaryText : Color.primary)
                    if let detail {
                        Text(numbers: detail)
                            .font(AppTypography.body)
                            .foregroundStyle(MainWindowPalette.secondaryText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            ZStack(alignment: Alignment(horizontal: .trailing, vertical: .firstTextBaseline)) {
                Button("Add to Reminders", action: addToReminders)
                    .disabled(!canAdd || reminders.addingKeys(of: row.meetingID).contains(row.item.key))
                    .focused($isAddFocused)
                    .opacity(canAdd && (isHovered || isAddFocused) ? 1 : 0)
                    .allowsHitTesting(canAdd && isHovered)
                    .accessibilityHidden(!canAdd)
                Text("In Reminders")
                    .font(AppTypography.callout)
                    .foregroundStyle(MainWindowPalette.secondaryText)
                    .opacity(isLinked ? 1 : 0)
                    .accessibilityHidden(!isLinked)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(isHovered ? Color.primary.opacity(0.06) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal, -8)
        .onHover { isHovered = $0 }
    }
}
