import SwiftUI

/// Today's and tomorrow's events above the search field of the Meetings page.
struct MeetingComingUp: View {
    static let shortCount = 3

    let meetings: MeetingCoordinator
    let actions: MeetingActions
    /// The events of the list, from `agenda.upcoming`.
    let events: [MeetingEvent]
    @State private var showsAll = false

    var body: some View {
        if !events.isEmpty {
            let shown = showsAll ? events : Array(events.prefix(Self.shortCount))
            VStack(alignment: .leading, spacing: 0) {
                header("Coming up")
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, event in
                    if startsTomorrow(event, after: index == 0 ? nil : shown[index - 1]) {
                        header("Tomorrow")
                            .padding(.top, 14)
                    }
                    MeetingComingUpRow(
                        event: event,
                        detail: detail(of: event),
                        now: meetings.agenda.now,
                        canRecord: meetings.live == nil,
                        open: { actions.open(event, meetings: meetings) },
                        record: { actions.record(event, meetings: meetings) }
                    )
                    .contextMenu {
                        if let plan = meetings.plannedRecord(for: event) {
                            MeetingAddToFolderMenu(meetingID: plan.id, meetings: meetings, actions: actions)
                        }
                    }
                }
                if events.count > Self.shortCount {
                    Button(showsAll ? "Show Less" : "Show All · \(events.count)") { showsAll.toggle() }
                        .buttonStyle(.link)
                        .padding(.top, 6)
                }
            }
        }
    }

    private func header(_ title: String) -> some View {
        Text(title.uppercased())
            .font(AppTypography.caption)
            .tracking(0.8)
            .foregroundStyle(MainWindowPalette.tertiaryText)
            .padding(.bottom, 4)
    }

    /// "in 4 min · Zoom · Priya Shah, Arjun Rao, Meera Iyer +2"
    private func detail(of event: MeetingEvent) -> String? {
        let now = meetings.agenda.now
        let parts = [
            event.isNear(now) ? MeetingEventText.countdown(to: event, at: now) : nil,
            event.callLink?.service.name ?? event.location,
            MeetingEventText.names(meetings.people.others(in: event), limit: MeetingAttendeesLine.shownNames),
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The first event of tomorrow gets the "Tomorrow" header.
    private func startsTomorrow(_ event: MeetingEvent, after previous: MeetingEvent?) -> Bool {
        let calendar = Calendar.autoupdatingCurrent
        guard !calendar.isDate(event.start, inSameDayAs: meetings.agenda.now) else { return false }
        return previous.map { calendar.isDate($0.start, inSameDayAs: meetings.agenda.now) } ?? true
    }
}

/// One event. The event that runs, or starts in 5 minutes or less, has a
/// highlight and the button that records it.
struct MeetingComingUpRow: View {
    let event: MeetingEvent
    let detail: String?
    let now: Date
    let canRecord: Bool
    let open: () -> Void
    let record: () -> Void

    var body: some View {
        let isNear = event.isNear(now)
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Button(action: open) {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    Text(numbers: event.start.formatted(date: .omitted, time: .shortened))
                        .font(AppTypography.body)
                        .foregroundStyle(MainWindowPalette.secondaryText)
                        .frame(width: 72, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(event.title)
                            .font(AppTypography.bodyMedium)
                            .lineLimit(1)
                        if let detail {
                            Text(numbers: detail)
                                .font(AppTypography.body)
                                .foregroundStyle(MainWindowPalette.secondaryText)
                                .lineLimit(2)
                        }
                    }
                    Spacer(minLength: 12)
                    Text(numbers: MeetingDurationText.text(event.duration))
                        .font(AppTypography.body)
                        .foregroundStyle(MainWindowPalette.tertiaryText)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle(pressedScale: 0.995))
            if isNear, canRecord {
                Button(event.callLink == nil ? "Record" : "Join and Record", action: record)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(.vertical, AppMetrics.listRowVerticalPadding)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: AppMetrics.cardCornerRadius, style: .continuous)
                .fill(isNear ? Color.accentColor.opacity(0.08) : .clear)
        )
        .padding(.horizontal, -12)
    }
}
