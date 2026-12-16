import SwiftUI

/// The Summary tab: the summary, or the state that stands in for it.
struct MeetingSummaryTab: View {
    let meetings: MeetingCoordinator
    let appState: AppState
    let actions: MeetingActions
    let record: MeetingRecord
    let summary: String?
    /// Which lines the model wrote: they show lighter than the user's lines.
    var source: MeetingSummarySource?
    /// The transcript lines that share the words of a summary line.
    var matches: (String) -> [MeetingTranscriptLine] = { _ in [] }
    /// The meeting's audio can play.
    var canPlay = false
    var play: (UUID) -> Void = { _ in }
    var show: ([UUID]) -> Void = { _ in }
    /// The notes or the transcript changed after the summary.
    var changes: MeetingSummaryChanges = []
    var acknowledgeChanges: () -> Void = {}
    var isEditable = false
    var edited: (_ markdown: String, _ ended: Bool) -> Void = { _, _ in }

    var body: some View {
        if record.status == .done, let summary {
            VStack(alignment: .leading, spacing: 12) {
                if let message = changes.message {
                    MeetingSummaryChangesNotice(message: message, acknowledge: acknowledgeChanges) {
                        actions.regenerateSummary(record.id, meetings: meetings)
                    }
                }
                MarkdownTextEditor(markdown: summary, documentID: record.id.uuidString, isEditable: isEditable, marks: marks) { markdown, ended, _ in
                    edited(markdown, ended)
                }
            }
        } else {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 16) {
                    state
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.vertical, 4)
            }
        }
    }

    /// A line that the model wrote shows lighter, and gets a button for its
    /// matching lines when it has some.
    private var marks: MarkdownLineMarks? {
        source.map { source in
            MarkdownLineMarks(isLight: { source.isWritten($0) }, popoverTitle: "Matching lines") { line, close in
                let lines = matches(line)
                guard !lines.isEmpty else { return nil }
                return AnyView(MeetingMatchingLinesView(
                    lines: lines,
                    canPlay: canPlay,
                    play: { close(); play($0) },
                    show: { close(); show($0) }
                ))
            }
        }
    }

    @ViewBuilder
    private var state: some View {
        switch record.status {
        case .finishing:
            MeetingTranscriptProgressView(progress: meetings.transcriptPasses[record.id]?.progress, isWaiting: meetings.transcriptPasses[record.id]?.waiting ?? false)
        case .done:
            EmptyView()
        case .summarizing:
            summarizing
        case .summaryFailed:
            EmptyStateCard(
                icon: "exclamationmark.triangle",
                title: MeetingStatus.summaryFailedTitle,
                detail: [record.summaryFailure?.cause(hosted: record.summaryRanOnService), "Your transcript and notes are saved."]
                    .compactMap { $0 }.joined(separator: " ")
            ) {
                failureActions
            }
        case .noSpeech:
            EmptyStateCard(
                icon: "mic.slash",
                title: MeetingStatus.noSpeechTitle,
                detail: "The transcript has fewer than \(MeetingSummaryWriter.minimumWords) words."
            ) {
                Button("Delete Meeting…") { actions.confirmDelete(record) }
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
        case .recording, .paused:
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
        case .summarizeOnThisMac:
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
                detail: "Download the summary model. Your transcript is saved."
            ) {
                switch appState.localGemmaInstallState {
                case .downloading, .verifying:
                    VStack(spacing: 8) {
                        if let progress = appState.localGemmaInstallProgress {
                            ProgressView(value: progress)
                                .progressViewStyle(.linear)
                                .frame(width: 260)
                        }
                        Text(numbers: appState.localGemmaInstallStatusText)
                            .font(AppTypography.caption)
                            .foregroundStyle(MainWindowPalette.secondaryText)
                        Button("Cancel") { appState.cancelLocalGemmaDownload() }
                    }
                case .notInstalled, .failed, .installed, .unavailable:
                    Button {
                        appState.startLocalGemmaDownload()
                    } label: {
                        Text(numbers: "Download · \(LocalGemmaDefaults.expectedSizeText)")
                    }
                        .buttonStyle(.borderedProminent)
                        .disabled(!appState.canStartLocalGemmaDownload)
                }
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
    let regenerate: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "pencil")
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            Text(message)
                .font(AppTypography.body)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Regenerate", action: regenerate)
                .buttonStyle(.link)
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
        MeetingTemplateMenu(meetings: meetings, actions: actions, record: record, title: "Regenerate With") { template, isCurrent in
            // Another template also becomes the default; the current one
            // leaves the default as it is.
            actions.regenerateSummary(record.id, templateID: isCurrent ? nil : template.id, meetings: meetings)
        } label: { _ in
            MeetingIcon(systemName: "arrow.clockwise")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(!record.status.canRegenerate)
        .help("Regenerate Summary")
        .accessibilityLabel("Regenerate Summary")
    }
}

/// While the meeting records: the template that writes its summary. The
/// template that the user picks also becomes the default.
struct MeetingLiveTemplateMenu: View {
    let meetings: MeetingCoordinator
    let actions: MeetingActions
    let record: MeetingRecord

    var body: some View {
        MeetingTemplateMenu(meetings: meetings, actions: actions, record: record, title: "Summary Template") { template, isCurrent in
            guard !isCurrent else { return }
            Task { await meetings.useTemplate(template.id, for: record.id) }
        } label: { current in
            Text(current.map { "Template: \($0.name)" } ?? "Template")
        }
        .fixedSize()
    }
}

/// The templates, with a checkmark on the meeting's template, and Edit
/// Templates…. `pick` gets the template and whether it is the meeting's;
/// `label` gets the meeting's template, nil until the templates are read.
struct MeetingTemplateMenu<MenuLabel: View>: View {
    let meetings: MeetingCoordinator
    let actions: MeetingActions
    let record: MeetingRecord
    let title: String
    let pick: (_ template: MeetingTemplate, _ isCurrent: Bool) -> Void
    @ViewBuilder let label: (_ current: MeetingTemplate?) -> MenuLabel
    @State private var templates: [MeetingTemplate] = []

    var body: some View {
        Menu {
            Section(title) {
                ForEach(templates) { template in
                    let isCurrent = template.id == record.templateID
                    Button {
                        pick(template, isCurrent)
                    } label: {
                        if isCurrent {
                            Label(template.name, systemImage: "checkmark")
                        } else {
                            Text(template.name)
                        }
                    }
                }
            }
            Divider()
            Button("Edit Templates…") { actions.editingTemplates = true }
        } label: {
            label(templates.first { $0.id == record.templateID })
        }
        .task(id: actions.editingTemplates) {
            templates = await meetings.templates.templates()
        }
    }
}
