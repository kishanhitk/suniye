import SwiftUI

/// The meetings in the Trash, the last one moved there first.
struct MeetingTrashList: View {
    let meetings: MeetingCoordinator
    let actions: MeetingActions
    @State private var texts: [UUID: MeetingListText] = [:]

    var body: some View {
        let trashed = meetings.trashed
        if trashed.isEmpty {
            EmptyStateCard(icon: "trash", title: "Trash Is Empty", detail: "Meetings that you move to the trash stay here for 30 days.")
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(trashed) { record in
                    row(record)
                        .task(id: meetings.listTextRevision) {
                            texts[record.id] = await meetings.listText(for: record.id)
                        }
                        .contextMenu {
                            Button("Restore") { actions.restore(record, meetings: meetings) }
                            Button("Delete Immediately…") { actions.deletingFromTrash = record }
                        }
                }
            }
        }
    }

    private func row(_ record: MeetingRecord) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(numbers: record.startedAt.formatted(.dateTime.day().month(.abbreviated)))
                .font(AppTypography.body)
                .foregroundStyle(MainWindowPalette.secondaryText)
                .frame(width: 72, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.title)
                    .font(AppTypography.bodyMedium)
                    .lineLimit(1)
                if let snippet = texts[record.id]?.snippet(for: record.status) {
                    Text(snippet)
                        .font(AppTypography.body)
                        .foregroundStyle(MainWindowPalette.secondaryText)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 12)
            Text(numbers: status(of: record))
                .font(AppTypography.body)
                .foregroundStyle(meetings.trashDeleteFailures.contains(record.id) ? MainWindowPalette.warningText : MainWindowPalette.secondaryText)
            Button("Restore") { actions.restore(record, meetings: meetings) }
        }
        .padding(.vertical, AppMetrics.listRowVerticalPadding)
    }

    /// "28 days left", "1 day left", or the failed delete.
    private func status(of record: MeetingRecord) -> String {
        guard !meetings.trashDeleteFailures.contains(record.id) else { return "Couldn’t delete. Suniye tries again." }
        guard let trashedAt = record.trashedAt else { return "" }
        let days = MeetingCoordinator.trashDaysLeft(after: trashedAt, now: meetings.agenda.now)
        return days == 1 ? "1 day left" : "\(days) days left"
    }
}
