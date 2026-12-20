import AppKit
import SwiftUI

/// The Meetings section of the main window: the list, one meeting's page,
/// or the page of an event before it records.
struct MeetingsSection: View {
    @Bindable var meetings: MeetingCoordinator
    let appState: AppState

    var body: some View {
        if let id = meetings.openMeetingID, let record = meetings.record(id) {
            if record.status == .planned, let event = record.event {
                MeetingEventPage(meetings: meetings, id: id, event: currentEvent(event))
                    .id(id)
            } else {
                MeetingPage(meetings: meetings, appState: appState, id: id)
                    .id(id)
            }
        } else {
            MeetingsPage(meetings: meetings, appState: appState)
        }
    }

    /// The event as the calendar has it now, else as the record saved it.
    private func currentEvent(_ event: MeetingEvent) -> MeetingEvent {
        meetings.agenda.upcoming.first { $0.isSame(as: event) } ?? event
    }
}

struct MeetingsPage: View {
    @Bindable var meetings: MeetingCoordinator
    let appState: AppState

    @State private var searchText = ""
    @FocusState private var isSearchFocused: Bool
    @State private var texts: [UUID: MeetingListText] = [:]
    @State private var actions = MeetingActions()
    @State private var itemGroups: [MeetingActionItemGroup] = []
    /// The action items that the user checked in this visit of the list.
    @State private var checkedHere: Set<String> = []
    /// The state that a row shows from its check until `itemGroups` has the
    /// saved state, with the check that set it.
    @State private var savingChecks: [String: PendingCheck] = [:]
    /// Goes up each time the list changes scope, so a check that ends later
    /// does not keep its row in the next visit.
    @State private var scopeVisit = 0

    var body: some View {
        VStack(spacing: 0) {
            page
            if meetings.listScope == .all {
                MeetingLibraryAsk(meetings: meetings, appState: appState)
                    .padding(.horizontal, AppMetrics.detailPaddingHorizontal)
                    .padding(.bottom, AppMetrics.detailPaddingBottom)
            }
        }
    }

    private var page: some View {
        DetailScrollContainer {
            HStack(alignment: .firstTextBaseline) {
                DetailPageTitle(title: "Meetings")
                Spacer()
                if meetings.live == nil {
                    Button {
                        actions.startMeeting(meetings)
                    } label: {
                        Label("Record Meeting", systemImage: "record.circle")
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("n", modifiers: .command)
                }
            }

            if !meetings.canRecordCallAudio {
                InlineStatusBanner(
                    icon: "info.circle",
                    tint: .accentColor,
                    title: "Recording a call needs macOS 14.4 or later",
                    detail: "You can still record a meeting in the room.",
                    actionTitle: "Software Update",
                    action: { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension")!) },
                    actionIsProminent: false
                )
            }

            ForEach(notTranscribed) { record in
                InlineStatusBanner(
                    icon: "exclamationmark.triangle.fill",
                    tint: .orange,
                    title: MeetingStatus.notTranscribedTitle,
                    detail: MeetingDurationText.savedAudio(of: record),
                    actionTitle: "Finish Transcript",
                    action: { meetings.finishTranscript(record.id) },
                    secondaryActionTitle: "Move to Trash",
                    secondaryAction: { actions.moveToTrash(record, meetings: meetings) }
                )
            }

            ForEach(unfinished) { record in
                InlineStatusBanner(
                    icon: "exclamationmark.triangle.fill",
                    tint: .orange,
                    title: MeetingStatus.interruptedTitle,
                    detail: unfinishedDetail(record),
                    actionTitle: "Finish Transcript",
                    action: { meetings.finishTranscript(record.id) }
                )
            }

            calendarBanner

            if let live = meetings.live {
                LiveMeetingRow(session: live) {
                    meetings.openMeetingID = live.id
                }
            }

            if query.isEmpty, meetings.agenda.isConnected, meetings.listScope == .all {
                MeetingComingUp(meetings: meetings, actions: actions)
            }

            HStack(alignment: .center, spacing: 16) {
                MeetingScopeMenu(scope: $meetings.listScope, openActionItems: openActionItemCount)
                if meetings.listScope == .trash {
                    Text("Meetings in the trash are deleted after 30 days.")
                        .font(AppTypography.body)
                        .foregroundStyle(MainWindowPalette.secondaryText)
                    Spacer()
                    Button("Empty Trash…") {
                        actions.emptyingTrash = meetings.trashed
                    }
                    .disabled(meetings.trashed.isEmpty)
                } else if showsSearch {
                    TranscriptSearchBar(
                        searchText: $searchText,
                        isSearchFocused: $isSearchFocused,
                        placeholder: meetings.listScope == .all ? "Search meetings" : "Search action items",
                        resultCount: resultCount
                    )
                }
            }

            switch meetings.listScope {
            case .all:
                list
            case .openActionItems:
                MeetingActionItemsList(
                    meetings: meetings,
                    groups: itemGroups,
                    query: query,
                    checkedHere: checkedHere,
                    saving: savingChecks.mapValues(\.done),
                    toggle: toggle,
                    addToReminders: { row in actions.addToReminders(row.meetingID, key: row.item.key, meetings: meetings) }
                )
            case .trash:
                MeetingTrashList(meetings: meetings, actions: actions)
            }
        }
        .meetingActionDialogs(actions, meetings: meetings)
        .task(id: ListTextLoad(value: meetings.recordedMeetings.map(\.id), revision: meetings.listTextRevision)) {
            let groups = await meetings.actionItemGroups()
            if !Task.isCancelled {
                itemGroups = groups
                settleChecks()
            }
        }
        .onChange(of: meetings.listScope) {
            searchText = ""
            checkedHere = []
            savingChecks = [:]
            scopeVisit += 1
        }
        .task(id: ListTextLoad(value: searchText, revision: meetings.listTextRevision)) {
            guard !query.isEmpty, meetings.listScope == .all else { return }
            for record in listed {
                texts[record.id] = await meetings.listText(for: record.id)
            }
        }
    }

    /// "Connect your calendar" until the first answer; how to turn access on
    /// when macOS has it off.
    @ViewBuilder
    private var calendarBanner: some View {
        if meetings.agenda.isBlocked {
            InlineStatusBanner(
                icon: "exclamationmark.triangle.fill",
                tint: .orange,
                title: "Suniye can’t read your calendar",
                detail: "Calendar access is off in System Settings.",
                actionTitle: "Open System Settings",
                action: { appState.openCalendarPrivacySettings() },
                actionIsProminent: false
            )
        } else if !meetings.settings.calendarCardAnswered, !meetings.settings.calendarConnected {
            InlineStatusBanner(
                icon: "calendar",
                tint: .accentColor,
                title: "Connect your calendar",
                detail: "Upcoming meetings show here, and recordings take the event name.",
                actionTitle: "Connect Calendar",
                action: { Task { await meetings.connectCalendar() } },
                secondaryActionTitle: "Not Now",
                secondaryAction: { meetings.declineCalendar() }
            )
        }
    }

    @ViewBuilder
    private var list: some View {
        if listed.isEmpty, meetings.live == nil {
            EmptyStateCard(
                icon: "person.2",
                title: "No Meetings Yet",
                detail: meetings.canRecordCallAudio ? "Record a call or a meeting in the room." : "Record a meeting in the room."
            )
        } else if visible.isEmpty, !query.isEmpty {
            EmptyStateCard(icon: "magnifyingglass", title: "No Matches", detail: "No meetings match this search.")
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(groups, id: \.day) { group in
                    Section {
                        ForEach(group.records) { record in
                            MeetingRow(record: record, snippet: snippet(for: record), query: query) {
                                meetings.openMeetingID = record.id
                            }
                            .task(id: ListTextLoad(value: record, revision: meetings.listTextRevision)) {
                                texts[record.id] = await meetings.listText(for: record.id)
                            }
                            .contextMenu {
                                MeetingMenuItems(record: record, meetings: meetings, actions: actions, isLive: false, includesOpen: true)
                            }
                        }
                    } header: {
                        Text(numbers: TranscriptBrowser.dayTitle(for: group.day).uppercased())
                            .font(AppTypography.caption)
                            .tracking(0.8)
                            .foregroundStyle(MainWindowPalette.tertiaryText)
                            .padding(.top, group.day == groups.first?.day ? 0 : 18)
                    }
                }
            }
        }
    }

    private var query: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Every meeting but the live one, which has its own row above, and the
    /// notes of an event that Coming up still shows.
    private var listed: [MeetingRecord] {
        let upcoming = meetings.agenda.upcoming
        return meetings.meetings.filter { record in
            guard record.status == .planned else { return record.id != meetings.live?.id }
            return !upcoming.contains { event in record.event?.isSame(as: event) == true }
        }
    }

    private func unfinishedDetail(_ record: MeetingRecord) -> String {
        let time = record.startedAt.formatted(date: .omitted, time: .shortened)
        guard let failure = record.transcriptFailure else {
            return "Suniye closed before the transcript of the \(time) meeting was done. The audio is saved."
        }
        return "\(failure) The audio of the \(time) meeting is saved."
    }

    private var unfinished: [MeetingRecord] {
        meetings.meetings.filter { $0.status == .interrupted }
    }

    private var notTranscribed: [MeetingRecord] {
        meetings.meetings.filter { $0.status == .notTranscribed }
    }

    private var showsSearch: Bool {
        switch meetings.listScope {
        case .all: !listed.isEmpty
        case .openActionItems: !MeetingActionItemsList.shown(itemGroups, query: "", checkedHere: checkedHere).isEmpty
        case .trash: false
        }
    }

    /// "3 meetings" or "3 action items" while a search finds some.
    private var resultCount: String? {
        guard !query.isEmpty else { return nil }
        switch meetings.listScope {
        case .all:
            guard !visible.isEmpty else { return nil }
            return visible.count == 1 ? "1 meeting" : "\(visible.count) meetings"
        case .openActionItems:
            let count = MeetingActionItemsList.shown(itemGroups, query: query, checkedHere: checkedHere).reduce(0) { $0 + $1.rows.count }
            guard count > 0 else { return nil }
            return count == 1 ? "1 action item" : "\(count) action items"
        case .trash:
            return nil
        }
    }

    private var openActionItemCount: Int {
        itemGroups.reduce(0) { count, group in
            count + group.items.filter { item in
                !(savingChecks[MeetingActionItemRow(meetingID: group.meetingID, item: item).id]?.done ?? item.isDone)
            }.count
        }
    }

    /// A saved check stops showing its own state once `itemGroups` has it.
    private func settleChecks() {
        let published = Dictionary(itemGroups.flatMap { group in
            group.items.map { (MeetingActionItemRow(meetingID: group.meetingID, item: $0).id, $0.isDone) }
        }, uniquingKeysWith: { first, _ in first })
        savingChecks = savingChecks.filter { id, pending in
            !pending.isSaved || published[id].map { $0 != pending.done } == true
        }
    }

    /// The row shows the new state at once and stays in the list; it goes
    /// back when the save fails. Only the newest check of a row ends its
    /// pending state. The saved summary reaches `itemGroups` through the
    /// list text revision.
    private func toggle(_ row: MeetingActionItemRow, done: Bool) {
        let check = UUID()
        let visit = scopeVisit
        savingChecks[row.id] = PendingCheck(done: done, check: check)
        if done {
            checkedHere.insert(row.id)
        }
        Task {
            let saved = await meetings.setActionItem(row.meetingID, key: row.item.key, done: done, from: .list)
            guard visit == scopeVisit, savingChecks[row.id]?.check == check else { return }
            if saved {
                savingChecks[row.id]?.isSaved = true
                settleChecks()
            } else {
                if done, !row.item.isDone {
                    checkedHere.remove(row.id)
                }
                savingChecks[row.id] = nil
            }
        }
    }

    private var visible: [MeetingRecord] {
        guard !query.isEmpty else { return listed }
        return listed.filter { record in
            record.title.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                || texts[record.id]?.line(matching: query) != nil
        }
    }

    private var groups: [(day: Date, records: [MeetingRecord])] {
        let calendar = Calendar.autoupdatingCurrent
        var groups: [(day: Date, records: [MeetingRecord])] = []
        for record in visible {
            let day = calendar.startOfDay(for: record.startedAt)
            if groups.last?.day == day {
                groups[groups.count - 1].records.append(record)
            } else {
                groups.append((day, [record]))
            }
        }
        return groups
    }

    private func snippet(for record: MeetingRecord) -> String? {
        guard let text = texts[record.id] else { return nil }
        if !query.isEmpty, let line = text.line(matching: query) {
            return line
        }
        return text.snippet(for: record.status)
    }
}

/// The meeting that records now, on top of the list.
private struct LiveMeetingRow: View {
    let session: MeetingSession
    let open: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(session.isPaused ? Color.secondary : Color.red)
                .frame(width: 8, height: 8)
            Text(session.isPaused ? "Paused" : "Recording")
                .font(AppTypography.body)
            MeetingTimer(session: session)
            Text(session.record.title)
                .font(AppTypography.bodyMedium)
                .lineLimit(1)
            Spacer()
            Button("Open Notes", action: open)
                .buttonStyle(.bordered)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 14)
        .background(
            RoundedRectangle(cornerRadius: AppMetrics.cardCornerRadius, style: .continuous)
                .fill(Color.red.opacity(0.07))
        )
    }
}

struct MeetingRow: View {
    /// The search match marks of the approved list: the system yellow.
    static let matchColor = Color.yellow.opacity(0.45)

    let record: MeetingRecord
    let snippet: String?
    var query = ""
    /// The day, not the time: rows from more than one day without headers.
    var showsDay = false
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text(numbers: showsDay
                    ? record.startedAt.formatted(.dateTime.day().month(.abbreviated))
                    : record.startedAt.formatted(date: .omitted, time: .shortened))
                    .font(AppTypography.body)
                    .foregroundStyle(MainWindowPalette.secondaryText)
                    .frame(width: 72, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(record.title)
                            .font(AppTypography.bodyMedium)
                            .lineLimit(1)
                        if record.status == .notTranscribed {
                            Text("Not finished")
                                .font(AppTypography.caption.weight(.medium))
                                .foregroundStyle(MainWindowPalette.warningText)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.orange.opacity(0.16)))
                        }
                    }
                    if let snippet {
                        Text(snippet.highlightingMatches(of: query, color: Self.matchColor))
                            .font(AppTypography.body)
                            .foregroundStyle(MainWindowPalette.secondaryText)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 12)
                if let duration = record.duration {
                    Text(numbers: MeetingDurationText.text(duration))
                        .font(AppTypography.body)
                        .foregroundStyle(MainWindowPalette.tertiaryText)
                }
            }
            .padding(.vertical, AppMetrics.listRowVerticalPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle(pressedScale: 0.995))
    }
}

/// A task id that also changes when the text of any meeting changes, so the
/// list reads it again.
private struct ListTextLoad<Value: Equatable>: Equatable {
    let value: Value
    let revision: Int
}

/// A check of an action item from the list.
private struct PendingCheck {
    let done: Bool
    let check: UUID
    var isSaved = false
}
