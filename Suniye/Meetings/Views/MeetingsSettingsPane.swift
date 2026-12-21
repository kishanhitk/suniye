import AppKit
import SwiftUI

/// The Meetings pane in Settings.
struct MeetingsSettingsPane: View {
    let appState: AppState
    @State private var editingTemplates = false
    @State private var editingNeverAsk = false
    @State private var choosingCalendars = false
    @State private var diskBytes: Int64?
    /// A Keep transcripts choice that deletes transcripts waits for the alert.
    @State private var transcriptDelete: TranscriptDelete?
    @State private var templates: [MeetingTemplate] = []
    /// Read only while Take snapshots is on.
    @State private var screenRecordingAccess = true

    /// Six sections: calendar, calls, models, templates, files, Markdown
    /// copy. Each sheet and load sits on the row that uses it, because a
    /// modifier on a group of sections would apply to every section in it.
    var body: some View {
        SettingsForm(title: SettingsPane.meetings.title) {
            SettingsSection {
                calendarRow
                ToggleSettingRow(
                    .remindBeforeMeetings,
                    in: appState,
                    isOn: Binding(
                        get: { meetings.settings.remindBeforeMeetings },
                        set: { on in meetings.updateSettings { $0.remindBeforeMeetings = on } }
                    )
                )
                ToggleSettingRow(
                    .showNextMeetingInMenuBar,
                    in: appState,
                    isOn: Binding(
                        get: { meetings.settings.showNextMeetingInMenuBar },
                        set: { on in meetings.updateSettings { $0.showNextMeetingInMenuBar = on } }
                    )
                )
            }

            SettingsSection {
                ControlSettingRow(.whenACallStarts, in: appState) {
                    Picker(
                        "When a call starts",
                        selection: Binding(
                            get: { meetings.settings.callStartAction },
                            set: { meetings.chooseCallStartAction($0) }
                        )
                    ) {
                        Text("Ask").tag(MeetingCallStartAction.ask)
                        Text("Record Automatically").tag(MeetingCallStartAction.recordAutomatically)
                        Text("Do Nothing").tag(MeetingCallStartAction.doNothing)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }

                DisclosureSettingRow(.neverAskFor, in: appState, value: neverAskValue) {
                    editingNeverAsk = true
                }
                .sheet(isPresented: $editingNeverAsk) {
                    NeverAskSheet(meetings: meetings)
                }
            }

            SettingsSection {
                MeetingTranscriptModelRow(appState: appState)
                snapshotsRow
                MeetingSummaryModelRow(appState: appState)
            }

            SettingsSection {
                ControlSettingRow(.defaultTemplate, in: appState) {
                    // Template names are typed by the user, so the menu is capped.
                    CappedWidth(maxWidth: 220) {
                        Picker(
                            "Default template",
                            selection: Binding(
                                get: { meetings.settings.templateID },
                                set: { id in meetings.updateSettings { $0.templateID = id } }
                            )
                        ) {
                            Text(MeetingTemplate.automaticName).tag(MeetingTemplate.automaticID)
                            Divider()
                            ForEach(templates) { template in
                                Text(template.name).tag(template.id)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }
                }
                .task(id: editingTemplates) {
                    templates = await meetings.templates.templates()
                }

                DisclosureSettingRow(.summaryTemplates, in: appState, value: "") {
                    editingTemplates = true
                }
                .sheet(isPresented: $editingTemplates) {
                    MeetingTemplateEditor(meetings: meetings)
                }
            }

            SettingsSection {
                ControlSettingRow(.keepMeetingAudio, in: appState) {
                    Picker(
                        "Keep meeting audio",
                        selection: Binding(
                            get: { meetings.settings.audioRetention },
                            set: { retention in meetings.updateSettings { $0.audioRetention = retention } }
                        )
                    ) {
                        Text("Until the Transcript Is Ready").tag(MeetingAudioRetention.untilTranscript)
                        Text("7 Days").tag(MeetingAudioRetention.sevenDays)
                        Text("30 Days").tag(MeetingAudioRetention.thirtyDays)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }

                ControlSettingRow(.keepTranscripts, in: appState) {
                    Picker(
                        "Keep transcripts",
                        selection: Binding(
                            get: { transcriptDelete?.retention ?? meetings.settings.transcriptRetention },
                            set: { retention in
                                let count = meetings.transcriptsToDelete(with: retention)
                                if count == 0 {
                                    meetings.updateSettings { $0.transcriptRetention = retention }
                                } else {
                                    transcriptDelete = TranscriptDelete(retention: retention, count: count)
                                }
                            }
                        )
                    ) {
                        Text("Until You Delete Them").tag(MeetingTranscriptRetention.untilDeleted)
                        Text("7 Days").tag(MeetingTranscriptRetention.sevenDays)
                        Text("30 Days").tag(MeetingTranscriptRetention.thirtyDays)
                        Text("90 Days").tag(MeetingTranscriptRetention.ninetyDays)
                        Text("180 Days").tag(MeetingTranscriptRetention.oneHundredEightyDays)
                        Text("1 Year").tag(MeetingTranscriptRetention.oneYear)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }
                .alert(
                    transcriptDelete.map { $0.count == 1 ? "Delete 1 transcript?" : "Delete \($0.count) transcripts?" } ?? "",
                    isPresented: Binding(get: { transcriptDelete != nil }, set: { if !$0 { transcriptDelete = nil } }),
                    presenting: transcriptDelete
                ) { delete in
                    Button("Delete Transcripts", role: .destructive) {
                        Task { await meetings.keepTranscripts(delete.retention) }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: { delete in
                    Text("Transcripts written more than \(delete.retention.period ?? "") ago are deleted, with their snapshots. The summaries and notes stay. The audio of these meetings is deleted too.")
                }

                ControlSettingRow(.meetingFiles, in: appState) {
                    HStack(spacing: 10) {
                        Text(numbers: diskBytes.map(Self.size) ?? "")
                            .foregroundStyle(MainWindowPalette.settingsSecondaryText)
                        Button("Show in Finder") {
                            try? FileManager.default.createDirectory(at: meetings.store.rootDirectory, withIntermediateDirectories: true)
                            NSWorkspace.shared.activateFileViewerSelecting([meetings.store.rootDirectory])
                        }
                    }
                }
                .task(id: [meetings.meetings.count, meetings.audioOnMac.count, meetings.meetings.filter { $0.transcriptDeletedAt != nil }.count]) {
                    diskBytes = await meetings.store.diskUsage()
                }
            }

            SettingsSection {
                ToggleSettingRow(
                    .markdownCopy,
                    in: appState,
                    isOn: Binding(
                        get: { meetings.settings.markdownCopy },
                        set: { on in
                            if on, meetings.settings.markdownCopyFolder == nil {
                                chooseMarkdownCopyFolder()
                            } else {
                                meetings.setMarkdownCopy(on)
                            }
                        }
                    )
                )
                if meetings.settings.markdownCopy, let folder = meetings.settings.markdownCopyFolder {
                    ControlSettingRow(.markdownCopyFolder, in: appState) {
                        HStack(spacing: 10) {
                            Text(verbatim: (folder as NSString).abbreviatingWithTildeInPath)
                                .foregroundStyle(MainWindowPalette.settingsSecondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Button("Choose…") {
                                chooseMarkdownCopyFolder()
                            }
                        }
                    }
                }
            } footer: {
                if meetings.settings.markdownCopy, let failure = meetings.markdownCopies.failureText {
                    SettingsNoticeLine(message: failure, tint: MainWindowPalette.errorText)
                }
            }
        }
    }

    /// Cancel keeps the folder, and the switch, as they were.
    private func chooseMarkdownCopyFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        if let folder = meetings.settings.markdownCopyFolder {
            panel.directoryURL = URL(fileURLWithPath: folder, isDirectory: true)
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        meetings.chooseMarkdownCopyFolder(url)
    }

    private var meetings: MeetingCoordinator {
        appState.meetings
    }

    /// The access line shows only while the toggle is on, so the pane does
    /// not read access while it is off. macOS gives no change event: the
    /// pane reads it again when Suniye becomes active.
    @ViewBuilder
    private var snapshotsRow: some View {
        ToggleSettingRow(
            .takeSnapshots,
            in: appState,
            isOn: Binding(
                get: { meetings.settings.takeSnapshots },
                set: { on in
                    meetings.setTakeSnapshots(on)
                    readScreenRecordingAccess()
                }
            )
        )
        .onAppear(perform: readScreenRecordingAccess)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            readScreenRecordingAccess()
        }
        if meetings.settings.takeSnapshots, !screenRecordingAccess {
            SettingsWarningRow(warning: "\(AppIdentity.current.displayName) can’t take snapshots without Screen Recording access.") {
                Button("Open System Settings") { appState.openScreenRecordingPrivacySettings() }
            }
        }
    }

    private func readScreenRecordingAccess() {
        screenRecordingAccess = !meetings.settings.takeSnapshots || meetings.hasScreenRecordingAccess
    }

    /// Connect Calendar before access, Open System Settings when access is
    /// off, and the chosen calendars after.
    @ViewBuilder
    private var calendarRow: some View {
        if meetings.agenda.isConnected {
            DisclosureSettingRow(.calendar, in: appState, value: calendarsValue) {
                choosingCalendars = true
            }
            .sheet(isPresented: $choosingCalendars) {
                CalendarsSheet(meetings: meetings)
            }
        } else if meetings.agenda.isBlocked {
            ControlSettingRow(.calendar, in: appState) {
                HStack(spacing: 10) {
                    Button("Stop Using Calendar") { meetings.stopUsingCalendar() }
                    Button("Open System Settings") { appState.openCalendarPrivacySettings() }
                }
            }
        } else {
            ControlSettingRow(.calendar, in: appState) {
                Button("Connect Calendar") {
                    Task { await meetings.connectCalendar() }
                }
            }
        }
    }

    /// "3 calendars"
    private var calendarsValue: String {
        let hidden = Set(meetings.settings.hiddenCalendarIDs)
        let count = meetings.agenda.calendars.filter { !hidden.contains($0.id) }.count
        return count == 1 ? "1 calendar" : "\(count) calendars"
    }

    private struct TranscriptDelete {
        let retention: MeetingTranscriptRetention
        let count: Int
    }

    /// "0 bytes", not ByteCountFormatter's "Zero KB".
    private static func size(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: bytes)
    }

    /// Teams and Webex each have two bundle IDs, so names repeat before the
    /// list removes them.
    private var neverAskValue: String {
        AppNameList.summary(meetings.settings.neverAskBundleIDs.map(Self.appName))
    }

    /// The name that the call card used for the app.
    static func appName(_ bundleID: String) -> String {
        MeetingCallApps.app(forProcess: bundleID)?.name ?? bundleID
    }
}

/// The call apps that get no offer card and no automatic recording.
private struct NeverAskSheet: View {
    let meetings: MeetingCoordinator
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Never ask for")
                .font(AppTypography.cardTitle)
            if meetings.settings.neverAskBundleIDs.isEmpty {
                Text("None")
                    .foregroundStyle(MainWindowPalette.secondaryText)
            } else {
                ForEach(meetings.settings.neverAskBundleIDs, id: \.self) { bundleID in
                    HStack {
                        Text(MeetingsSettingsPane.appName(bundleID))
                        Spacer()
                        Button("Remove") {
                            meetings.updateSettings { $0.neverAskBundleIDs.removeAll { $0 == bundleID } }
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 360)
    }
}

/// The calendars whose events Suniye reads, by account.
private struct CalendarsSheet: View {
    let meetings: MeetingCoordinator
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Calendars")
                .font(AppTypography.cardTitle)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(accounts, id: \.self) { account in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(account)
                                .font(AppTypography.caption)
                                .foregroundStyle(MainWindowPalette.secondaryText)
                            ForEach(meetings.agenda.calendars.filter { $0.account == account }) { calendar in
                                Toggle(isOn: Binding(
                                    get: { !meetings.settings.hiddenCalendarIDs.contains(calendar.id) },
                                    set: { meetings.showCalendar(calendar.id, $0) }
                                )) {
                                    HStack(spacing: 8) {
                                        Circle()
                                            .fill(Color(.sRGB, red: calendar.red, green: calendar.green, blue: calendar.blue))
                                            .frame(width: 9, height: 9)
                                        Text(calendar.title)
                                    }
                                }
                                .toggleStyle(.checkbox)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 420)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Stop Using Calendar") {
                    meetings.stopUsingCalendar()
                    dismiss()
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    /// Accounts in the order of their first calendar.
    private var accounts: [String] {
        var seen = Set<String>()
        return meetings.agenda.calendars.map(\.account).filter { seen.insert($0).inserted }
    }
}

/// The speech model that writes meeting transcripts. A model that is not on
/// the Mac shows its download size, and picking it starts the download.
private struct MeetingTranscriptModelRow: View {
    @Bindable var appState: AppState

    private var selection: ASRModelID? {
        appState.meetings.settings.transcriptModel
    }

    var body: some View {
        ControlSettingRow(.transcriptModel, in: appState) {
            if let downloading = appState.meetingTranscriptModelDownload {
                download(downloading)
            } else {
                HStack(spacing: 10) {
                    if let selection, !appState.isASRModelOnMac(selection) {
                        Button("Download") { appState.useForMeetingTranscripts(selection) }
                            .disabled(!appState.asrModelCanPerformPrimaryAction(for: selection))
                    }
                    picker
                }
            }
        }
        .task(id: appState.meetingTranscriptModelDownload) {
            await appState.refreshSystemManagedASRAssets()
        }
    }

    /// Capped, not fixed: the items of models that are not on the Mac carry
    /// their download size, and a fixed frame centered the menu away from the
    /// trailing edge the other menus end on.
    private var picker: some View {
        CappedWidth(maxWidth: 210) {
            Picker(
                "Transcript model",
                selection: Binding(get: { selection }, set: { appState.useForMeetingTranscripts($0) })
            ) {
                Text("Same as Dictation").tag(ASRModelID?.none)
                Divider()
                ForEach(appState.asrModelCatalog) { entry in
                    Text(label(entry))
                        .tag(ASRModelID?.some(entry.id))
                        .disabled(!appState.isASRModelOnMac(entry.id) && !appState.asrModelCanPerformPrimaryAction(for: entry.id))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }
    }

    private func download(_ model: ASRModelID) -> some View {
        HStack(spacing: 8) {
            ProgressView(value: appState.downloadProgress)
                .progressViewStyle(.linear)
                .frame(width: 80)
            Text(numbers: "\(ASRModelCatalog.entry(for: model).displayName) · \(Int(appState.downloadProgress * 100))%")
                .font(AppTypography.caption)
                .foregroundStyle(MainWindowPalette.secondaryText)
            if appState.canCancelASRModelDownload {
                Button("Cancel") { appState.cancelASRModelDownload() }
            }
        }
    }

    /// The Speech Model page's words for a model that is not on the Mac.
    private func label(_ entry: ASRModelCatalogEntry) -> String {
        guard !appState.isASRModelOnMac(entry.id) else { return entry.displayName }
        let size = entry.isSystemManaged ? "Built into macOS, not yet downloaded" : "\(entry.sizeDisplayText) to download"
        return "\(entry.displayName) · \(size)"
    }
}
