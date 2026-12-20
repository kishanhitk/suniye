import SwiftUI

/// "Last time" on an event page: the open action items and open questions
/// of the meeting that `MeetingCoordinator.lastTimeMeeting` gives.
struct MeetingLastTimeCard: View {
    let meetings: MeetingCoordinator
    let lastTime: MeetingLastTime
    let checks: MeetingItemChecks

    var body: some View {
        let record = lastTime.record
        let canCheck = meetings.canCheckActionItems(of: record.id)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Last time")
                    .font(AppTypography.bodyMedium)
                Text(numbers: MeetingDayText.withWeekday(record.startedAt))
                    .font(AppTypography.body)
                    .foregroundStyle(MainWindowPalette.secondaryText)
                Spacer(minLength: 0)
                Button("Open Meeting") {
                    meetings.openMeetingTab = .summary
                    meetings.openMeetingID = record.id
                }
                .buttonStyle(.link)
            }
            if !lastTime.rows.isEmpty {
                label("Open action items")
                ForEach(lastTime.rows) { row in
                    itemRow(row, canCheck: canCheck)
                }
            }
            if !lastTime.questions.isEmpty {
                label("Open questions")
                ForEach(Array(lastTime.questions.enumerated()), id: \.offset) { _, question in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(verbatim: "–")
                            .foregroundStyle(MainWindowPalette.secondaryText)
                            .accessibilityHidden(true)
                        Text(question)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 3)
                }
            }
        }
        .font(AppTypography.body)
        .textSelection(.enabled)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppMetrics.cardCornerRadius + 4, style: .continuous)
                .fill(MainWindowPalette.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppMetrics.cardCornerRadius + 4, style: .continuous)
                .strokeBorder(MainWindowPalette.cardStroke, lineWidth: 1)
        )
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(AppTypography.callout)
            .foregroundStyle(MainWindowPalette.secondaryText)
            .padding(.top, 14)
            .padding(.bottom, 4)
    }

    private func itemRow(_ row: MeetingActionItemRow, canCheck: Bool) -> some View {
        let done = checks.isDone(row)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Toggle(isOn: Binding(get: { done }, set: { checks.toggle(row, done: $0, from: .lastTime, meetings: meetings) })) {
                EmptyView()
            }
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(!canCheck)
            .accessibilityLabel(row.item.text)
            Text(row.item.text)
                .strikethrough(done)
                .foregroundStyle(done || !canCheck ? MainWindowPalette.secondaryText : Color.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 3)
    }
}
