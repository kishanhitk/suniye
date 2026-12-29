import SwiftUI

/// The Summary tab: the summary, or the state that stands in for it.
struct MeetingSummaryTab: View {
    let meetings: MeetingCoordinator
    let appState: AppState
    let actions: MeetingActions
    let record: MeetingRecord
    let summary: String?
    /// Which lines the model wrote: they show lighter than the user's lines.
    let source: MeetingSummarySource?
    /// The transcript lines that share the words of a summary line.
    let matches: (String) -> [MeetingTranscriptLine]
    /// The meeting's audio can play.
    let canPlay: Bool
    let play: (UUID) -> Void
    let show: ([UUID]) -> Void
    /// The notes or the transcript changed after the summary.
    let changes: MeetingSummaryChanges
    let acknowledgeChanges: () -> Void
    var isEditable = false
    /// Whether the transcript and the notes have text; nil until the page
    /// knows. A transcript that the page cannot read has none.
    var transcriptHasText: Bool?
    var notesHaveText: Bool?
    var edited: MarkdownTextEditor.Edited = { _, _, _ in }
    @State private var visibleHeight = AppMetrics.emptyStateMinHeight
    private static let statePadding: CGFloat = 4

    var body: some View {
        if record.status == .done, let summary {
            VStack(alignment: .leading, spacing: 12) {
                if let message = changes.message {
                    MeetingSummaryChangesNotice(message: message, acknowledge: acknowledgeChanges, regenerate: record.canRegenerate ? {
                        actions.regenerateSummary(record.id, meetings: meetings)
                    } : nil)
                }
                MarkdownTextEditor(markdown: summary, documentID: record.id.uuidString, isEditable: isEditable, checksSpelling: false, marks: marks(summary), edited: edited)
            }
        } else {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 16) {
                    state
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.vertical, Self.statePadding)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { visibleHeight = $0 }
            .environment(\.emptyStateMinHeight, min(AppMetrics.emptyStateMinHeight, max(visibleHeight - 2 * Self.statePadding, 0)))
        }
    }

    /// A line that the model wrote shows lighter, and gets a button for its
    /// matching lines when it has some. An open action item gets Add to
    /// Reminders, and an item with a reminder shows that.
    private func marks(_ summary: String) -> MarkdownLineMarks {
        let states = MeetingActionItems.states(of: MeetingActionItems.items(in: summary))
        let linked = Set(meetings.reminderSync.links[record.id]?.map(\.key) ?? [])
        let adding = meetings.reminderSync.addingKeys(of: record.id)
        let canAdd = meetings.canCheckActionItems(of: record.id)
        let accessory: (String) -> MarkdownLineAccessory? = { [meetings, actions, record] line in
            guard let text = MeetingActionItems.taskText(line) else { return nil }
            let key = MeetingActionItems.key(of: text)
            guard let done = states[key] else { return nil }
            if linked.contains(key) {
                return .label("In Reminders")
            }
            guard canAdd, !done, !adding.contains(key) else { return nil }
            return .button("Add to Reminders") {
                actions.addToReminders(record.id, key: key, meetings: meetings)
            }
        }
        guard let source else {
            return MarkdownLineMarks(isLight: { _ in false }, accessory: accessory)
        }
        return MarkdownLineMarks(
            isLight: { source.isWritten($0) },
            popoverTitle: "Matching lines",
            hasPopover: { !matches($0).isEmpty },
            popover: { line, close in
                AnyView(MeetingMatchingLinesView(
                    lines: matches(line),
                    canPlay: canPlay,
                    play: { close(); play($0) },
                    show: { close(); show($0) }
                ))
            },
            accessory: accessory
        )
    }

    /// Names only the texts that a failure leaves to read.
    private var savedFiles: String? {
        switch record.summaryFailure {
        case .transcriptUnreadable: notesHaveText == true ? "Your notes are saved." : nil
        case .notesUnreadable: nil
        default: savedWords
        }
    }

    /// Names the transcript and the notes that have text.
    private var savedWords: String? {
        switch (transcriptHasText, notesHaveText) {
        case (true, true): "Your transcript and notes are saved."
        case (true, false): "Your transcript is saved."
        case (false, true): "Your notes are saved."
        default: nil
        }
    }

    @ViewBuilder
    private var state: some View {
        switch record.status {
        case .finishing:
            MeetingTranscriptProgressView(progress: meetings.transcriptPasses[record.id]?.progress, isWaiting: meetings.transcriptPasses[record.id]?.waiting ?? false)
        case .done:
            if meetings.summaryDrafts.isUnreadable(record.id) {
                Text("Couldn’t read the summary.")
                    .foregroundStyle(MainWindowPalette.secondaryText)
            }
        case .summarizing:
            summarizing
        case .summaryFailed:
            EmptyStateCard(
                icon: "exclamationmark.triangle",
                title: MeetingStatus.summaryFailedTitle,
                detail: [record.summaryFailure?.cause(hosted: record.summaryRanOnService), savedFiles]
                    .compactMap { $0 }.joined(separator: " ")
            ) {
                failureActions
            }
        case .noSpeech:
            EmptyStateCard(
                icon: "mic.slash",
                title: MeetingStatus.noSpeechTitle,
                detail: record.transcriptDeletedAt == nil
                    ? "The transcript has fewer than \(MeetingSummaryWriter.minimumWords) words."
                    : "The transcript had fewer than \(MeetingSummaryWriter.minimumWords) words."
            ) {
                Button("Move to Trash") { actions.moveToTrash(record, meetings: meetings) }
                    .disabled(!meetings.canMoveToTrash(record))
            }
        case .interrupted:
            EmptyStateCard(
                icon: "exclamationmark.triangle",
                title: MeetingStatus.interruptedTitle,
                detail: [record.transcriptFailure, "The audio is saved."].compactMap { $0 }.joined(separator: " ")
            ) {
                Button("Finish Transcript") { meetings.finishTranscript(record.id) }
                    .buttonStyle(.borderedProminent)
            }
        case .notTranscribed:
            EmptyStateCard(
                icon: "exclamationmark.triangle",
                title: MeetingStatus.notTranscribedTitle,
                detail: MeetingDurationText.savedAudio(of: record)
            ) {
                Button("Finish Transcript") { meetings.finishTranscript(record.id) }
                    .buttonStyle(.borderedProminent)
            }
        case .planned, .recording, .paused:
            EmptyView()
        }
    }

    private var onDeviceAvailability: MeetingSummaryAvailability {
        MeetingSummaryAvailability(apple: appState.appleMagicFormatAvailability, localModel: appState.localGemmaMagicFormatAvailability)
    }

    /// The first button is the main one.
    private var failureActions: some View {
        let actions = record.summaryFailureActions(canSummarizeOnThisMac: onDeviceAvailability != .unavailable)
        return HStack(spacing: 10) {
            ForEach(Array(actions.enumerated()), id: \.offset) { index, action in
                if index == 0 {
                    failureButton(action).buttonStyle(.borderedProminent)
                } else {
                    failureButton(action)
                }
            }
        }
    }

    private func failureButton(_ action: MeetingSummaryFailureAction) -> some View {
        switch action {
        case .tryAgain:
            return Button("Try Again") {
                Task { await meetings.regenerate(record.id) }
            }
        case .meetingSettings:
            return Button("Meeting Settings…") { appState.openMainWindow(at: .row(.summaryModel)) }
        case .onThisMac:
            return Button("Summarize on this Mac") {
                Task { await meetings.regenerate(record.id, onThisMac: true) }
            }
        case .manageUsage:
            return Button("Manage Usage") { NSWorkspace.shared.open(ChatGPTPlanClient.usageURL) }
        }
    }

    @ViewBuilder
    private var summarizing: some View {
        switch MeetingSummaryAvailability(
            choice: meetings.summaryChoice(for: record.id),
            apple: appState.appleMagicFormatAvailability,
            localModel: appState.localGemmaMagicFormatAvailability
        ) {
        case .ready:
            progress("Writing the summary…")
        case .needsDownload:
            EmptyStateCard(
                icon: "sparkles",
                title: "Summaries need a model",
                detail: ["Download the summary model.", savedWords].compactMap { $0 }.joined(separator: " ")
            ) {
                MeetingModelDownload(appState: appState)
            }
        case .unavailable:
            EmptyStateCard(
                icon: "sparkles",
                title: "Summaries aren’t available on this Mac",
                detail: "They need Apple Intelligence or the local model."
            )
        }
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(numbers: text)
                .font(AppTypography.body)
                .foregroundStyle(MainWindowPalette.secondaryText)
        }
    }
}

/// The notes or the transcript changed after the summary: Regenerate
/// writes it again with its template, and the close button keeps it.
struct MeetingSummaryChangesNotice: View {
    let message: String
    let acknowledge: () -> Void
    /// Nil when no summary can be written: the transcript was deleted.
    let regenerate: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "pencil")
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            Text(message)
                .font(AppTypography.body)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let regenerate {
                Button("Regenerate", action: regenerate)
                    .buttonStyle(.link)
            }
            Button(action: acknowledge) {
                Image(systemName: "xmark")
                    .fontWeight(.semibold)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: AppMetrics.cardCornerRadius, style: .continuous)
                .fill(Color.accentColor.opacity(0.09))
        )
    }
}

/// The regenerate icon. Its menu writes the summary again with the template
/// that the user picks; the current template has a checkmark.
struct MeetingRegenerateMenu: View {
    let meetings: MeetingCoordinator
    let actions: MeetingActions
    let record: MeetingRecord

    var body: some View {
        MeetingTemplateMenu(meetings: meetings, actions: actions, record: record, title: "Regenerate With") { templateID, isCurrent in
            actions.regenerateSummary(record.id, templateID: isCurrent ? nil : templateID, meetings: meetings)
        } label: { _ in
            MeetingIcon(systemName: "arrow.clockwise")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(!record.canRegenerate)
        .help(record.transcriptDeletedAt == nil ? "Regenerate Summary" : "The transcript was deleted.")
        .accessibilityLabel("Regenerate Summary")
    }
}

/// While the meeting records: the template that writes its summary.
struct MeetingLiveTemplateMenu: View {
    let meetings: MeetingCoordinator
    let actions: MeetingActions
    let record: MeetingRecord

    var body: some View {
        MeetingTemplateMenu(meetings: meetings, actions: actions, record: record, title: "Summary Template") { templateID, isCurrent in
            guard !isCurrent else { return }
            Task { await meetings.useTemplate(templateID, for: record.id) }
        } label: { current in
            Text(current.map { "Template: \($0)" } ?? "Template")
        }
        .fixedSize()
    }
}

/// Automatic and the templates, with a checkmark on the meeting's template,
/// and Edit Templates…. `pick` gets the template's ID and whether it is the
/// meeting's; `label` gets the name of the meeting's template, nil until the
/// templates are read.
struct MeetingTemplateMenu<MenuLabel: View>: View {
    let meetings: MeetingCoordinator
    let actions: MeetingActions
    let record: MeetingRecord
    let title: String
    let pick: (_ templateID: String, _ isCurrent: Bool) -> Void
    @ViewBuilder let label: (_ current: String?) -> MenuLabel
    @State private var templates: [MeetingTemplate] = []

    var body: some View {
        Menu {
            Section(title) {
                choice(MeetingTemplate.automaticID, name: MeetingTemplate.automaticName)
                ForEach(templates) { template in
                    choice(template.id, name: template.name)
                }
            }
            Divider()
            Button("Edit Templates…") { actions.editingTemplates = true }
        } label: {
            label(record.templateID == MeetingTemplate.automaticID
                ? MeetingTemplate.automaticName
                : templates.first { $0.id == record.templateID }?.name)
        }
        .task(id: actions.editingTemplates) {
            templates = await meetings.templates.templates()
        }
    }

    private func choice(_ id: String, name: String) -> some View {
        let isCurrent = id == record.templateID
        return Button {
            pick(id, isCurrent)
        } label: {
            if isCurrent {
                Label(name, systemImage: "checkmark")
            } else {
                Text(name)
            }
        }
    }
}
