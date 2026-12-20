import SwiftUI

/// A calendar event before it records: its time and people, what is open
/// from last time, the notes typed for it, and the earlier meetings of its
/// series. `id` is its planned record, which keeps the notes and the
/// follow-up link.
struct MeetingEventPage: View {
    static let seriesCount = 5

    @Bindable var meetings: MeetingCoordinator
    let id: UUID
    let event: MeetingEvent

    @State private var actions = MeetingActions()
    /// The page holds the notes draft from its first read until it goes away.
    @State private var holdsNotes = false
    @State private var notesUnreadable = false
    @State private var texts: [UUID: MeetingListText] = [:]
    @State private var card: CardState?
    @State private var linksFollowUp = false

    /// The Last time card of one meeting: its summary items, read while it
    /// is done, and the checks made on the card.
    @MainActor
    private struct CardState {
        let meetingID: UUID
        var items: MeetingFollowUpItems?
        let checks = MeetingItemChecks()
    }

    private struct CardSource: Equatable {
        let meetingID: UUID
        let isDone: Bool
    }

    var body: some View {
        let cardMeeting = meetings.lastTimeMeeting(for: event, planID: id)
        let source = cardMeeting.map { CardSource(meetingID: $0.id, isDone: $0.status == .done) }
        let lastTime = cardMeeting.flatMap { record in
            card.flatMap { card -> MeetingLastTime? in
                guard card.meetingID == record.id, let items = card.items else { return nil }
                return MeetingLastTime(record: record, items: items, checkedHere: card.checks.checkedHere)
            }
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                backLink
                header
                Text(numbers: metaLine)
                    .font(AppTypography.body)
                    .foregroundStyle(MainWindowPalette.secondaryText)
                MeetingAttendeesLine(event: event, limit: nil)
                if let lastTime, let card {
                    MeetingLastTimeCard(meetings: meetings, lastTime: lastTime, checks: card.checks)
                }
                notes
                    .frame(minHeight: 160, alignment: .topLeading)
                series(leavingOut: lastTime?.record.id)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, AppMetrics.detailPaddingHorizontal)
            .padding(.top, AppMetrics.detailPaddingTop)
            .padding(.bottom, AppMetrics.detailPaddingBottom)
        }
        .meetingActionDialogs(actions, meetings: meetings)
        .sheet(isPresented: $linksFollowUp) {
            MeetingFollowUpSheet(meetings: meetings, planID: id, event: event)
        }
        .task(id: ListTextLoad(value: source, revision: meetings.listTextRevision)) {
            await loadItems(of: source)
        }
        .task(id: id) {
            holdsNotes = true
            notesUnreadable = await meetings.notesDrafts.open(id) == nil
        }
        .onDisappear {
            if holdsNotes {
                holdsNotes = false
                meetings.notesDrafts.close(id)
            }
            Task { [meetings, id] in await meetings.unplan(id) }
        }
    }

    /// The card reads the summary each time a meeting's text changes, and
    /// shows nothing of a summary that a model writes again. Another
    /// meeting drops the rows checked on the card.
    private func loadItems(of source: CardSource?) async {
        if card?.meetingID != source?.meetingID {
            card = source.map { CardState(meetingID: $0.meetingID) }
        }
        guard let source, source.isDone else {
            card?.items = nil
            return
        }
        let items = await meetings.followUpItems(of: source.meetingID)
        guard !Task.isCancelled, card?.meetingID == source.meetingID else { return }
        card?.items = items
        if let items {
            card?.checks.publish(items.items.map { MeetingActionItemRow(meetingID: source.meetingID, item: $0) })
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(event.title)
                .font(AppTypography.transcriptsHeadline)
                .lineLimit(2)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if event.isNear(meetings.agenda.now), meetings.live == nil {
                Button {
                    actions.record(event, meetings: meetings)
                } label: {
                    Label(event.callLink == nil ? "Record" : "Join and Record", systemImage: "record.circle")
                }
                .buttonStyle(.borderedProminent)
            }
            followUpMenu
        }
    }

    private var followUpMenu: some View {
        let plan = meetings.record(id)
        return Menu {
            if plan?.followUpOf == nil {
                Button("Link as Follow-up…") { linksFollowUp = true }
            } else {
                Button("Change Follow-up Link…") { linksFollowUp = true }
                Button("Remove Follow-up Link") { removeFollowUpLink() }
            }
        } label: {
            MeetingIcon(systemName: "ellipsis.circle")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(plan?.status != .planned)
        .help("More")
    }

    private func removeFollowUpLink() {
        Task {
            do {
                try await meetings.linkFollowUp(id, to: nil)
            } catch {
                actions.failure = MeetingActionFailure(title: "Couldn’t remove the link", message: error.localizedDescription)
            }
        }
    }

    private var backLink: some View {
        Button {
            meetings.openMeetingID = nil
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.backward")
                    .font(.system(size: 10, weight: .semibold))
                Text("Meetings")
            }
            .font(AppTypography.body)
            .foregroundStyle(Color.accentColor)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut("[", modifiers: .command)
        .accessibilityLabel("Back to Meetings")
    }

    /// "Today · 2:30 to 3:00 PM · Zoom · in 4 min"
    private var metaLine: String {
        let now = meetings.agenda.now
        return [
            MeetingEventText.day(of: event, now: now),
            MeetingEventText.timeRange(event),
            event.callLink?.service.name ?? event.location,
            event.end > now ? MeetingEventText.countdown(to: event, at: now) : nil,
        ].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder
    private var notes: some View {
        if let text = meetings.notesDrafts.texts[id] {
            MarkdownTextEditor(markdown: text, documentID: "\(id.uuidString)-notes", isEditable: true) { markdown, ended, base in
                meetings.notesDrafts.edit(id, markdown: markdown, base: base, ended: ended)
            }
        } else if notesUnreadable {
            Text("Couldn’t read the notes.")
                .foregroundStyle(MainWindowPalette.secondaryText)
        }
    }

    /// The meetings of the same repeating event, newest first, but the one
    /// that the Last time card shows.
    @ViewBuilder
    private func series(leavingOut cardMeetingID: UUID?) -> some View {
        let earlier = earlierMeetings(leavingOut: cardMeetingID)
        if !earlier.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("EARLIER IN THIS SERIES")
                    .font(AppTypography.caption)
                    .tracking(0.8)
                    .foregroundStyle(MainWindowPalette.tertiaryText)
                    .padding(.bottom, 4)
                ForEach(earlier) { record in
                    MeetingRow(record: record, snippet: texts[record.id]?.snippet(for: record.status), showsDay: true) {
                        meetings.openMeetingID = record.id
                    }
                    .task(id: record.id) {
                        texts[record.id] = await meetings.listText(for: record.id)
                    }
                }
            }
            .padding(.top, 10)
        }
    }

    private func earlierMeetings(leavingOut cardMeetingID: UUID?) -> [MeetingRecord] {
        guard let seriesID = event.seriesID else { return [] }
        return Array(meetings.series(seriesID, before: event.start).filter { $0.id != cardMeetingID }.prefix(Self.seriesCount))
    }
}
