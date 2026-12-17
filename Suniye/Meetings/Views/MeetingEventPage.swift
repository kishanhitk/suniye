import SwiftUI

/// A calendar event before it records: its time and people, the notes typed
/// for it, and the earlier meetings of its series. `id` is its planned
/// record, which keeps the notes.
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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                backLink
                Text(event.title)
                    .font(AppTypography.transcriptsHeadline)
                    .lineLimit(2)
                    .textSelection(.enabled)
                Text(numbers: metaLine)
                    .font(AppTypography.body)
                    .foregroundStyle(MainWindowPalette.secondaryText)
                MeetingAttendeesLine(event: event, limit: nil)
                if event.isNear(meetings.agenda.now), meetings.live == nil {
                    Button(event.callLink == nil ? "Record" : "Join and Record") {
                        actions.record(event, meetings: meetings)
                    }
                    .buttonStyle(.borderedProminent)
                }
                notes
                    .frame(minHeight: 160, alignment: .topLeading)
                series
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, AppMetrics.detailPaddingHorizontal)
            .padding(.top, AppMetrics.detailPaddingTop)
            .padding(.bottom, AppMetrics.detailPaddingBottom)
        }
        .meetingActionDialogs(actions, meetings: meetings)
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

    /// The meetings of the same repeating event, newest first.
    @ViewBuilder
    private var series: some View {
        let earlier = earlierMeetings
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

    private var earlierMeetings: [MeetingRecord] {
        guard let seriesID = event.seriesID else { return [] }
        return Array(meetings.series(seriesID, before: event.start).prefix(Self.seriesCount))
    }
}
