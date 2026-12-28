import AppKit
import SwiftUI
import UniformTypeIdentifiers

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
            switch meetings.listScope {
            case .all, .openActionItems, .trash, .folder:
                MeetingsPage(meetings: meetings, appState: appState)
            case let .people(tab):
                MeetingPeopleList(meetings: meetings, tab: tab)
            case let .person(key):
                if let person = meetings.people.person(key) {
                    MeetingPersonPage(meetings: meetings, appState: appState, subject: .person(person))
                        .id(meetings.listScope)
                }
            case let .company(domain):
                if let company = meetings.people.company(domain) {
                    MeetingPersonPage(meetings: meetings, appState: appState, subject: .company(company))
                        .id(meetings.listScope)
                }
            }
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
    /// What the last search found; nil until the first one ends.
    @State private var matches: MeetingListMatches?
    @State private var actions = MeetingActions()
    @State private var itemGroups: [MeetingActionItemGroup] = []
    /// The checks of this visit of Open action items.
    @State private var checks = MeetingItemChecks()
    /// The folder's series question got an answer in this visit: the next
    /// one waits for the next visit.
    @State private var answeredSeries = false
    @State private var choosingImport = false
    @State private var dropIsTargeted = false

    /// VTT and SRT can be dynamic types, which still match their files.
    private static let importTypes: [UTType] = [.audio] + MeetingTranscriptFile.extensions.sorted().compactMap { UTType(filenameExtension: $0) }

    var body: some View {
        VStack(spacing: 0) {
            page
                .aboveMeetingAsk()
            if let scope = meetings.listScope.askScope {
                MeetingLibraryAsk(meetings: meetings, appState: appState, scope: scope, placeholder: shownFolder.map { "Ask about \($0.name)" } ?? "Ask your meetings")
                    .id(scope)
                    .padding(.horizontal, AppMetrics.detailPaddingHorizontal)
                    .padding(.bottom, AppMetrics.detailPaddingBottom)
                    .layoutPriority(1)
            }
        }
    }

    private var page: some View {
        DetailScrollContainer {
            HStack(alignment: .firstTextBaseline) {
                DetailPageTitle(title: "Meetings")
                Spacer()
                Button("Import…") {
                    choosingImport = true
                }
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
            seriesBanner

            if let live = meetings.live, isShown(live.id) {
                LiveMeetingRow(session: live) {
                    meetings.openMeetingID = live.id
                }
            }

            ForEach(meetings.imports) { item in
                MeetingImportRow(item: item) {
                    meetings.cancelImport(item.id)
                }
            }

            if query.isEmpty, meetings.agenda.isConnected, listsMeetings {
                MeetingComingUp(meetings: meetings, actions: actions, events: comingUp)
            }

            HStack(alignment: .center, spacing: 16) {
                MeetingScopeMenu(
                    scope: $meetings.listScope,
                    openActionItems: openActionItemCount,
                    folders: folderCounts,
                    people: meetings.people.mostMet(2),
                    newFolder: { actions.namingFolder = .new(adding: nil) }
                )
                .layoutPriority(1)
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
                        placeholder: searchPlaceholder,
                        resultCount: resultCount
                    )
                    .frame(minWidth: 200)
                }
                if let folder = shownFolder {
                    if !showsSearch {
                        Spacer()
                    }
                    MeetingFolderMenu(folder: folder, meetings: meetings, actions: actions)
                }
            }

            switch meetings.listScope {
            case .all, .folder:
                list
            case .openActionItems:
                MeetingActionItemsList(
                    meetings: meetings,
                    groups: itemGroups,
                    query: query,
                    checks: checks,
                    addToReminders: { row in actions.addToReminders(row.meetingID, key: row.item.key, meetings: meetings) }
                )
            case .trash:
                MeetingTrashList(meetings: meetings, actions: actions)
            case .people, .person, .company:
                EmptyView()
            }
        }
        .meetingActionDialogs(actions, meetings: meetings)
        .fileImporter(isPresented: $choosingImport, allowedContentTypes: Self.importTypes) { result in
            if case let .success(url) = result {
                meetings.importFile(url)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            meetings.importFile(url)
            return true
        } isTargeted: { dropIsTargeted = $0 }
        .overlay {
            if dropIsTargeted {
                MeetingImportDropZone()
            }
        }
        .task(id: ListTextLoad(value: meetings.recordedMeetings.map(\.id), revision: meetings.listTextRevision)) {
            let groups = await meetings.actionItemGroups(of: meetings.recordedMeetings)
            if !Task.isCancelled {
                itemGroups = groups
                checks.publish(groups.flatMap(\.rows))
            }
        }
        .onChange(of: meetings.listScope) {
            searchText = ""
            checks.reset()
            answeredSeries = false
        }
        .task(id: ListTextLoad(value: search, revision: meetings.listTextRevision)) {
            guard let search else {
                matches = nil
                return
            }
            if let found = await meetings.search(search.records, for: search.query) {
                matches = found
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

    /// "Add future Weekly product sync meetings to Product?"
    @ViewBuilder
    private var seriesBanner: some View {
        if let folder = shownFolder, !answeredSeries, let event = meetings.seriesQuestion(in: folder.id), let seriesID = event.seriesID {
            InlineStatusBanner(
                icon: "folder.badge.plus",
                tint: .accentColor,
                title: "Add future \(event.title) meetings to \(folder.name)?",
                actionTitle: "Add Future Meetings",
                action: { answer(seriesID, adds: true, in: folder) },
                secondaryActionTitle: "Not Now",
                secondaryAction: { answer(seriesID, adds: false, in: folder) }
            )
        }
    }

    /// A saved answer hides the question until the next visit.
    private func answer(_ seriesID: String, adds: Bool, in folder: MeetingFolder) {
        Task {
            if await actions.answerSeries(seriesID, adds: adds, in: folder.id, meetings: meetings), meetings.listScope == .folder(folder.id) {
                answeredSeries = true
            }
        }
    }

    @ViewBuilder
    private var list: some View {
        if shownFolder != nil, listed.isEmpty {
            if !isShown(meetings.live?.id), comingUp.isEmpty {
                EmptyStateCard(
                    icon: "folder",
                    title: "No Meetings in This Folder",
                    detail: "Add a meeting with Add to Folder in its menu."
                )
            }
        } else if listed.isEmpty, meetings.live == nil {
            EmptyStateCard(
                icon: "person.2",
                title: "No Meetings Yet",
                detail: meetings.canRecordCallAudio ? "Record a call or a meeting in the room." : "Record a meeting in the room."
            )
        } else if visible.isEmpty, !query.isEmpty {
            EmptyStateCard(icon: "magnifyingglass", title: "No Matches", detail: "No meetings match this search.")
        } else {
            let groups = groups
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
                        Text(numbers: TranscriptBrowser.dayTitle(for: group.day, now: meetings.agenda.today).uppercased())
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

    /// The search of the meetings that the list shows; nil with no query.
    private var search: MeetingListSearch? {
        query.isEmpty || !listsMeetings ? nil : MeetingListSearch(query: query, records: listed)
    }

    /// The folder that the list shows.
    private var shownFolder: MeetingFolder? {
        if case let .folder(id) = meetings.listScope { meetings.folder(id) } else { nil }
    }

    /// Each folder with the count of its meetings that are not in the Trash.
    private var folderCounts: [(folder: MeetingFolder, count: Int)] {
        let active = Set(meetings.meetings.map(\.id))
        return meetings.folders.map { folder in (folder, folder.meetingIDs.filter(active.contains).count) }
    }

    /// All meetings, or a folder.
    private var listsMeetings: Bool {
        switch meetings.listScope {
        case .all, .folder: true
        case .openActionItems, .trash, .people, .person, .company: false
        }
    }

    /// The list shows the meeting: every one, or those of the folder.
    private func isShown(_ id: UUID?) -> Bool {
        guard let id else { return false }
        return shownFolder.map { $0.meetingIDs.contains(id) } ?? true
    }

    /// Today's and tomorrow's events; in a folder, those whose planned
    /// record it holds.
    private var comingUp: [MeetingEvent] {
        guard shownFolder != nil else { return meetings.agenda.upcoming }
        return meetings.agenda.upcoming.filter { isShown(meetings.plannedRecord(for: $0)?.id) }
    }

    private var searchPlaceholder: String {
        if let shownFolder { return "Search \(shownFolder.name)" }
        return meetings.listScope == .all ? "Search meetings" : "Search action items"
    }

    /// Every meeting of the list but the live one, which has its own row
    /// above, and the notes of an event that Coming up still shows.
    private var listed: [MeetingRecord] {
        let upcoming = meetings.agenda.upcoming
        return meetings.meetings.filter { record in
            guard isShown(record.id) else { return false }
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
        case .all, .folder: !listed.isEmpty || !query.isEmpty
        case .openActionItems: !MeetingActionItemsList.shown(itemGroups, query: "", checkedHere: checks.checkedHere).isEmpty
        case .trash, .people, .person, .company: false
        }
    }

    /// "3 meetings" or "3 action items" while a search finds some.
    private var resultCount: String? {
        guard !query.isEmpty else { return nil }
        switch meetings.listScope {
        case .all, .folder:
            guard matches != nil else { return nil }
            let count = visible.count
            guard count > 0 else { return nil }
            return count == 1 ? "1 meeting" : "\(count) meetings"
        case .openActionItems:
            let count = MeetingActionItemsList.shown(itemGroups, query: query, checkedHere: checks.checkedHere).reduce(0) { $0 + $1.rows.count }
            guard count > 0 else { return nil }
            return count == 1 ? "1 action item" : "\(count) action items"
        case .trash, .people, .person, .company:
            return nil
        }
    }

    private var openActionItemCount: Int {
        itemGroups.flatMap(\.rows).filter { !checks.isDone($0) }.count
    }

    /// The listed meetings that the search found; all of them until its
    /// first result.
    private var visible: [MeetingRecord] {
        guard !query.isEmpty, let matches else { return listed }
        return listed.filter { matches.ids.contains($0.id) }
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
        if !query.isEmpty, let line = matches?.lines[record.id] {
            return line
        }
        return texts[record.id]?.snippet(for: record.status)
    }
}

/// An import until its meeting joins the list.
private struct MeetingImportRow: View {
    let item: MeetingImport
    let cancel: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ProgressView()
                .controlSize(.small)
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(AppTypography.body)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if case let .transcribing(progress) = item.step {
                    ProgressView(value: progress?.fraction ?? 0)
                        .progressViewStyle(.linear)
                        .frame(width: 280)
                    if let progress {
                        Text(numbers: progress.minutesText)
                            .font(AppTypography.caption)
                            .foregroundStyle(MainWindowPalette.secondaryText)
                    }
                }
            }
            Spacer()
            Button("Cancel", action: cancel)
                .buttonStyle(.bordered)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 14)
        .background(
            RoundedRectangle(cornerRadius: AppMetrics.cardCornerRadius, style: .continuous)
                .fill(Color.secondary.opacity(0.08))
        )
    }

    private var title: String {
        switch item.step {
        case .preparing:
            "Preparing \(item.fileName)…"
        case .waiting:
            "\(item.fileName): waiting for another transcript…"
        case .transcribing:
            "Transcribing \(item.fileName)…"
        }
    }
}

private struct MeetingImportDropZone: View {
    var body: some View {
        VStack(spacing: 6) {
            Text("Drop an audio or transcript file")
                .font(AppTypography.bodyMedium)
            Text("Audio: MP3, M4A, WAV, AIFF. Transcripts: VTT, SRT, TXT, Markdown.")
                .font(AppTypography.caption)
                .foregroundStyle(MainWindowPalette.secondaryText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: AppMetrics.cardCornerRadius, style: .continuous)
                .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: AppMetrics.cardCornerRadius, style: .continuous))
        )
        .padding(12)
        .allowsHitTesting(false)
    }
}

/// The meeting that records now, on top of the list.
struct LiveMeetingRow: View {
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
                if let duration = record.meetingLength {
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

/// "‹ Meetings" above a page title. ⌘[ goes back too.
struct MeetingBackLink: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.backward")
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
            }
            .font(AppTypography.body)
            .foregroundStyle(Color.accentColor)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut("[", modifiers: .command)
        .accessibilityLabel("Back to \(title)")
    }
}

/// What a search of the list reads.
private struct MeetingListSearch: Equatable {
    let query: String
    let records: [MeetingRecord]
}

/// A task id that also changes when the text of any meeting changes, so the
/// list reads it again.
struct ListTextLoad<Value: Equatable>: Equatable {
    let value: Value
    let revision: Int
}
