import AppKit
import SuniyeAnalytics
import SwiftUI

enum MeetingTab: Int, CaseIterable {
    case summary
    case notes
    case transcript

    static let whileRecording: [MeetingTab] = [.notes, .transcript]

    var title: String {
        switch self {
        case .summary: return "Summary"
        case .notes: return "Notes"
        case .transcript: return "Transcript"
        }
    }
}

/// One meeting: while it records, and after.
struct MeetingPage: View {
    @Bindable var meetings: MeetingCoordinator
    let appState: AppState
    let id: UUID

    @State private var tab: MeetingTab
    @State private var actions = MeetingActions()
    @State private var segments: [MeetingSegment] = []
    @State private var summary: String?
    /// Nil for a summary that an older build wrote.
    @State private var summarySource: MeetingSummarySource?
    /// The matching transcript lines of each summary line that has some,
    /// for the transcript and the summary of `matched`.
    @State private var matches: [String: [MeetingSegment]] = [:]
    @State private var matched: MatchesKey?
    /// The lines that Show in Transcript marks.
    @State private var reveal: MeetingTranscriptReveal?
    @State private var reveals = 0
    /// The page holds the notes draft from its first read until it goes away.
    @State private var holdsNotes = false
    @State private var notesUnreadable = false
    /// The parts of the text that the user changed in this visit of the page.
    @State private var editedParts: Set<MeetingEditedText> = []
    /// The audio played in this visit of the page.
    @State private var played = false
    @State private var question = ""
    @FocusState private var askFocused: Bool
    @State private var showsModelPanel = false
    /// The recipe editor is open; true: with a new recipe.
    @State private var recipeEditor: RecipeEditorStart?
    @Environment(\.undoManager) private var undoManager
    /// The target of this page's "Undo Replace Summary".
    @State private var undoTarget = UndoTarget()
    /// The transcript that `segments` holds.
    @State private var readTranscript: TranscriptKey?

    init(meetings: MeetingCoordinator, appState: AppState, id: UUID) {
        self.meetings = meetings
        self.appState = appState
        self.id = id
        _tab = State(initialValue: meetings.openMeetingTab ?? (meetings.live?.id == id ? .notes : .summary))
    }

    var body: some View {
        if let record = meetings.record(id) {
            VStack(alignment: .leading, spacing: 14) {
                backLink
                header(record)
                if let live {
                    HStack(spacing: 14) {
                        MeetingLiveMeta(session: live)
                        MeetingLiveTemplateMenu(meetings: meetings, actions: actions, record: record)
                    }
                } else {
                    Text(numbers: metaLine(record))
                        .font(AppTypography.body)
                        .foregroundStyle(MainWindowPalette.secondaryText)
                }
                if let event = record.event {
                    MeetingAttendeesLine(event: event)
                }
                if let live {
                    MeetingLiveBanner(session: live, meetings: meetings)
                }
                if let failure = meetings.writeFailure, failure.meetingID == id, let duration = record.duration {
                    InlineStatusBanner(
                        icon: "exclamationmark.triangle.fill",
                        tint: .red,
                        title: failure.outOfSpace ? "Recording stopped because the disk is full" : "Recording stopped because the audio could not be saved",
                        detail: "Everything up to \(MeetingTranscript.clock(duration)) is saved." + (failure.outOfSpace ? " Free up space to record again." : "")
                    )
                }
                if live != nil {
                    MeetingTabs(selection: $tab, tabs: MeetingTab.whileRecording)
                        .fixedSize()
                } else {
                    HStack(spacing: 12) {
                        MeetingTabs(selection: $tab, tabs: MeetingTab.allCases)
                            .fixedSize()
                        Spacer(minLength: 12)
                        HStack(spacing: 4) {
                            if tab == .summary {
                                MeetingRegenerateMenu(meetings: meetings, actions: actions, record: record)
                            }
                            MeetingCopyButton(title: "Copy \(tab.title)", hasText: hasCopyText) {
                                copyText(record)
                            }
                            .id(tab)
                        }
                    }
                }
                content(record)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                if showsComposer(record) || meetings.asks.hasAsk(for: id) {
                    ask(record)
                }
            }
            .padding(.horizontal, AppMetrics.detailPaddingHorizontal)
            .padding(.top, AppMetrics.detailPaddingTop)
            .padding(.bottom, AppMetrics.detailPaddingBottom)
            .meetingActionDialogs(actions, meetings: meetings)
            // A new status brings new text: a finished transcript or summary.
            // The user's own edits change the record too, and must not read
            // back older text over what they type.
            .task(id: record.status) {
                summary = await meetings.summary(of: id)
                summarySource = await meetings.summarySource(of: id)
            }
            .task(id: transcriptKey) {
                let key = transcriptKey
                let read = await meetings.transcript(of: id)
                guard !Task.isCancelled else { return }
                segments = read
                readTranscript = key
                if let cite = meetings.takeReveal(for: id), let segment = cite.segment(in: read) {
                    showLines([segment.id])
                }
            }
            // An edit on the Transcript tab changes the segments at each
            // keystroke: the lines match again when the summary shows.
            .task(id: tab == .summary ? matchesKey : nil) {
                guard tab == .summary, let key = matchesKey, key != matched else { return }
                let found = await meetings.matchingLines(of: id)
                if !Task.isCancelled {
                    matches = found
                    matched = key
                }
            }
            .task(id: id) {
                holdsNotes = true
                notesUnreadable = await meetings.notesDrafts.open(id) == nil
                if let record = meetings.record(id) {
                    await meetings.asks.load(record)
                }
            }
            .onAppear {
                meetings.pageOnScreen = id
                meetings.openMeetingTab = nil
            }
            .onDisappear {
                meetings.textSaves.saveNow(id)
                if holdsNotes {
                    holdsNotes = false
                    meetings.notesDrafts.close(id)
                }
                meetings.playback.close(id)
                if meetings.pageOnScreen == id {
                    meetings.pageOnScreen = nil
                }
            }
            .onChange(of: tab) {
                meetings.textSaves.saveNow(id)
                // The controls are on the Transcript tab: no sound plays
                // without them in sight.
                if tab != .transcript {
                    meetings.playback.pause()
                }
            }
            .onChange(of: meetings.playback.isPlaying && meetings.playback.meetingID == id) { _, playing in
                if playing, !played {
                    played = true
                    meetings.playbackStarted()
                }
            }
            .onChange(of: live == nil) { _, finished in
                if finished, tab == .notes, notes?.isEmpty ?? true {
                    tab = .summary
                }
            }
        }
    }

    private var live: MeetingSession? {
        guard let live = meetings.live, live.id == id else { return nil }
        return live
    }

    /// Nil until the notes are read, so the editor never saves over them.
    private var notes: String? {
        meetings.notesDrafts.texts[id]
    }

    // MARK: - Header

    /// "‹ Meetings" above the title, back to the list.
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

    private func header(_ record: MeetingRecord) -> some View {
        HStack(alignment: .center, spacing: 10) {
            // The hidden text gives the row the height and the room that the
            // title text had before it could be edited; the text view draws
            // the title on top, a little taller, so no letter is cut.
            Text(record.title)
                .font(AppTypography.transcriptsHeadline)
                .lineLimit(1)
                .hidden()
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .topLeading) {
                    MeetingTitleField(title: record.title) { title in
                        noteEdit(.title)
                        meetings.textSaves.save(.title, of: id) {
                            await meetings.rename(id, to: title)
                        }
                    }
                    .frame(height: MeetingTitleField.height)
                }
                .padding(.trailing, 22)

            if let live {
                Button {
                    meetings.setMicrophoneMuted(!live.microphoneMuted)
                } label: {
                    MeetingIcon(systemName: live.microphoneMuted ? "mic.slash" : "mic", tint: live.microphoneMuted ? .orange : nil)
                }
                .buttonStyle(.plain)
                .help(live.microphoneMuted ? MeetingMute.unmuteTitle : MeetingMute.help)
                .accessibilityLabel(live.microphoneMuted ? MeetingMute.unmuteTitle : MeetingMute.muteTitle)
                Button {
                    Task {
                        if live.isPaused {
                            do {
                                try await meetings.resume()
                            } catch {
                                actions.failure = MeetingActionFailure(title: "Couldn’t resume the recording", message: error.localizedDescription)
                            }
                        } else {
                            await meetings.pause()
                        }
                    }
                } label: {
                    Label(live.isPaused ? "Resume" : "Pause", systemImage: live.isPaused ? "record.circle" : "pause.fill")
                }
                Button {
                    Task { await meetings.stop() }
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .keyboardShortcut(".", modifiers: .command)
            }

            Menu {
                MeetingMenuItems(record: record, meetings: meetings, actions: actions, isLive: live != nil)
            } label: {
                MeetingIcon(systemName: "ellipsis.circle")
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")
        }
    }

    /// "Today · 2:06 PM · 38 min · Zoom"
    private func metaLine(_ record: MeetingRecord) -> String {
        var parts = [
            TranscriptBrowser.dayTitle(for: record.startedAt),
            record.startedAt.formatted(date: .omitted, time: .shortened),
        ]
        if let duration = record.duration {
            parts.append(MeetingDurationText.text(duration))
        }
        if let app = record.callAppName {
            parts.append(app)
        }
        return parts.joined(separator: " · ")
    }

    /// Each update of the page reads this, so it does not build the
    /// transcript text, which can be long. A click builds it.
    private var hasCopyText: Bool {
        switch tab {
        case .summary:
            return !(summary ?? "").allSatisfy(\.isWhitespace)
        case .notes:
            return !(notes ?? "").allSatisfy(\.isWhitespace)
        case .transcript:
            return meetings.record(id)?.status != .finishing && segments.contains { !$0.text.allSatisfy(\.isWhitespace) }
        }
    }

    private func copyText(_ record: MeetingRecord) -> String {
        switch tab {
        case .summary:
            return summary ?? ""
        case .notes:
            return notes ?? ""
        case .transcript:
            return MeetingExport.transcript(record: record, segments: segments)
        }
    }

    // MARK: - Content

    @ViewBuilder
    private func content(_ record: MeetingRecord) -> some View {
        if let live, tab == .transcript {
            MeetingLiveTranscriptPane(session: live, reveal: reveal)
                .onAppear { meetings.liveTranscriptShown() }
        } else {
            finishedContent(record)
        }
    }

    /// While the meeting records, only the notes show here.
    @ViewBuilder
    private func finishedContent(_ record: MeetingRecord) -> some View {
        switch live == nil ? tab : .notes {
        case .summary:
            MeetingSummaryTab(
                meetings: meetings,
                appState: appState,
                actions: actions,
                record: record,
                summary: summary,
                source: summarySource,
                matches: { line in matchingLines(of: line, in: record) },
                canPlay: hasAudio(record) && !meetings.playback.isBlocked,
                play: playLine,
                show: showLines,
                changes: summaryChanges,
                acknowledgeChanges: acknowledgeSummaryChanges,
                isEditable: canEditText(record) && record.status == .done
            ) { markdown, ended in
                editSummary(markdown, ended: ended)
            }
        case .notes:
            if let notes {
                MarkdownTextEditor(markdown: notes, documentID: "\(id.uuidString)-notes", isEditable: true, focusesOnOpen: true) { markdown, ended, base in
                    meetings.notesDrafts.edit(id, markdown: markdown, base: base, ended: ended)
                }
            } else if notesUnreadable {
                Text("Couldn’t read the notes.")
                    .foregroundStyle(MainWindowPalette.secondaryText)
            }
        case .transcript:
            if record.status == .finishing {
                MeetingTranscriptProgressView(progress: meetings.transcriptPasses[id]?.progress, isWaiting: meetings.transcriptPasses[id]?.waiting ?? false)
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    if let pass = meetings.transcriptPasses[id], pass.kind == .again {
                        MeetingTranscriptProgressView(progress: pass.progress, isWaiting: pass.waiting, title: "Transcribing again…")
                    }
                    MeetingTranscriptPane(
                        playback: meetings.playback,
                        id: id,
                        segments: segments,
                        lines: MeetingTranscriptLine.lines(of: segments, in: record),
                        timeline: MeetingTimeline(pauses: record.pauses),
                        hasAudio: hasAudio(record),
                        reveal: reveal,
                        isEditable: canEditText(record)
                    ) { texts, ended in
                        editTranscript(texts, ended: ended)
                    }
                }
            }
        }
    }

    // MARK: - Ask

    private struct TranscriptKey: Equatable {
        let status: MeetingStatus
        let transcribingAgain: Bool
    }

    /// The model of the meeting's summary, which answers its questions, as
    /// the Summary tab reads it, so the page updates when a model becomes
    /// ready.
    private func ask(_ record: MeetingRecord) -> some View {
        let availability = MeetingSummaryAvailability(
            choice: meetings.summaryChoice(for: id),
            apple: appState.appleMagicFormatAvailability,
            localModel: appState.localGemmaMagicFormatAvailability
        )
        let isFinal = hasFinalInput(record)
        return VStack(spacing: 10) {
            MeetingAskPanel(
                asks: meetings.asks,
                appState: appState,
                record: record,
                segments: live?.transcript.lines ?? (isFinal ? segments : []),
                notes: askNotes,
                summary: summary,
                availability: availability,
                showsModelPanel: $showsModelPanel,
                showsChanges: isFinal,
                canPlay: isFinal && hasAudio(record) && !meetings.playback.isBlocked,
                play: playLine,
                show: showLines,
                cancelled: { askFocused = true },
                escapeCancels: !(question.hasPrefix("/") && askFocused),
                askAgain: { request, interval in ask(request, about: record, interval: interval) },
                addedToNotes: { tab = .notes },
                askAllMeetings: meetings.asks.canAskLibrary ? { question in
                    if meetings.askLibrary(.question(question)) {
                        meetings.openMeetingID = nil
                    }
                } : nil,
                replaceSummary: canShortenSummary(record) ? replaceSummary : nil
            )
            if showsComposer(record) {
                MeetingAskComposer(
                    placeholder: live == nil ? "Ask about this meeting" : "Ask about this meeting so far",
                    text: $question,
                    focus: $askFocused,
                    hasModel: availability != .needsDownload && availability != .unavailable,
                    canAsk: canAsk,
                    recipes: meetings.asks.recipes.filter { $0.scope == .meeting && (!$0.rewritesSummary || canShortenSummary(record)) },
                    chips: showsChips && (live != nil || isFinal) ? chips(record) : [],
                    ask: { text in
                        if ask(.question(text), about: record) {
                            question = ""
                        }
                    },
                    run: { recipe in ask(.recipe(recipe.request), about: record) },
                    newRecipe: { recipeEditor = RecipeEditorStart(withNewRecipe: true) },
                    editRecipes: { recipeEditor = RecipeEditorStart(withNewRecipe: false) },
                    showNeedsModel: { showsModelPanel = true }
                )
            }
        }
        .sheet(item: $recipeEditor) { start in
            MeetingRecipeEditor(asks: meetings.asks, startsWithNewRecipe: start.withNewRecipe, newRecipeScope: .meeting)
        }
        .onChange(of: meetings.replacedSummaries[id] == nil) { _, gone in
            if gone {
                undoManager?.removeAllActions(withTarget: undoTarget)
            }
        }
        .onDisappear {
            undoManager?.removeAllActions(withTarget: undoTarget)
        }
        .onChange(of: availability) { _, availability in
            if case .ready = availability {
                showsModelPanel = false
            }
        }
        // An Ask that stops with no answer and no failure (Cancel, or a
        // change of the transcript) gives its question back, unless the user
        // types the next one.
        .onChange(of: workingQuestion) { asked, working in
            guard let asked, working == nil, meetings.asks.working?.meetingID != id, meetings.asks.answers[id] == nil,
                  meetings.asks.failures[id] == nil, question.isEmpty else { return }
            question = asked
        }
    }

    private final class UndoTarget {}

    private struct RecipeEditorStart: Identifiable {
        let id = UUID()
        let withNewRecipe: Bool
    }

    /// The chips show above an empty field when no Ask shows.
    /// While the meeting records, and after its final transcript; while the
    /// transcript finishes, a field that takes no question. With no final
    /// transcript, only an Ask that the meeting already has shows.
    private func showsComposer(_ record: MeetingRecord) -> Bool {
        live != nil || record.status == .finishing || record.status.hasFinalTranscript
    }

    /// The page has read the final transcript: links, playback, the change
    /// notice and a new Ask use it.
    private func hasFinalInput(_ record: MeetingRecord) -> Bool {
        live == nil && record.status.hasFinalTranscript && transcriptKey == readTranscript
    }

    private func chips(_ record: MeetingRecord) -> [MeetingAskChip] {
        guard live == nil else {
            return [MeetingAskChip(id: "missed", title: MeetingAskRequest.missedTitle) { ask(.missed, about: record) }]
        }
        let recipes = meetings.asks.recipes
        return MeetingRecipe.chipIDs.compactMap { id in recipes.first { $0.id == id } }.map { (recipe: MeetingRecipe) in
            MeetingAskChip(id: recipe.id, title: recipe.name) { ask(.recipe(recipe.request), about: record) }
        }
    }

    private var showsChips: Bool {
        !meetings.asks.hasAsk(for: id) && !showsModelPanel
    }

    /// "Shorter summary" runs on a done summary with text that no regenerate
    /// or Transcribe Again changes now.
    private func canShortenSummary(_ record: MeetingRecord) -> Bool {
        record.status == .done && meetings.transcriptPasses[id] == nil
            && summary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    /// Replaces the summary with the proposal, with an Undo in the Edit menu
    /// while the page is open.
    private func replaceSummary(_ proposal: MeetingSummaryProposal) async {
        guard await meetings.replaceSummary(with: proposal), let replacement = meetings.replacedSummaries[id] else { return }
        await reloadSummary()
        undoManager?.removeAllActions(withTarget: undoTarget)
        undoManager?.registerUndo(withTarget: undoTarget) { [meetings] _ in
            Task { @MainActor in
                await meetings.undoReplaceSummary(replacement)
                await reloadSummary()
            }
        }
        undoManager?.setActionName("Replace Summary")
    }

    private func reloadSummary() async {
        summary = await meetings.summary(of: id)
        summarySource = await meetings.summarySource(of: id)
    }

    /// The question of the meeting's working Ask; nil for a recipe, which
    /// does not go back into the field.
    private var workingQuestion: String? {
        guard let working = meetings.asks.working, working.meetingID == id, case let .question(question) = working.request else { return nil }
        return question
    }

    /// The page asks once it has read the transcript of the meeting's
    /// current status and its notes, so the Ask reads what the page shows.
    /// The page has read what an Ask reads: while the meeting records, the
    /// notes; after it, also the final transcript.
    private var canAsk: Bool {
        guard askNotes != nil, let record = meetings.record(id) else { return false }
        return live != nil || hasFinalInput(record)
    }

    /// The notes that an Ask reads: nil until read, "" when they cannot be
    /// read.
    private var askNotes: String? {
        notes ?? (notesUnreadable ? "" : nil)
    }

    /// What the page's transcript depends on: the status brings the final
    /// transcript, and the end of Transcribe Again a new one.
    private var transcriptKey: TranscriptKey? {
        meetings.record(id).map { TranscriptKey(status: $0.status, transcribingAgain: meetings.transcriptPasses[id]?.kind == .again) }
    }

    /// `interval`: for Ask Again of "What did I miss?", the part of the
    /// recording that the answer read.
    @discardableResult
    private func ask(_ request: MeetingAskRequest, about record: MeetingRecord, interval: MeetingAskInterval? = nil) -> Bool {
        guard canAsk else { return false }
        if request.rewritesSummary, !canShortenSummary(record) {
            return false
        }
        let asked: Bool
        if live != nil {
            asked = meetings.askLive(request, notes: askNotes ?? "")
        } else if request == .missed {
            guard let interval else { return false }
            asked = meetings.asks.ask(request, about: record, segments: segments, notes: "", interval: interval)
        } else {
            asked = meetings.asks.ask(request, about: record, segments: segments, notes: askNotes ?? "", summary: summary)
        }
        showsModelPanel = !asked
        return asked
    }

    /// Nil notes are not read yet, and a summary that an older build wrote
    /// has no source: neither shows a change.
    private var summaryChanges: MeetingSummaryChanges {
        guard let summarySource, let notes else { return [] }
        return summarySource.changes(notes: notes, transcript: segments)
    }

    private func acknowledgeSummaryChanges() {
        Task {
            if let current = await meetings.acknowledgeSummaryChanges(id) {
                summarySource = current
            }
        }
    }

    private func hasAudio(_ record: MeetingRecord) -> Bool {
        meetings.audioOnMac.contains(id) && record.status.hasFinalTranscript
    }

    private var matchesKey: MatchesKey? {
        summarySource.map { MatchesKey(segments: segments, source: $0) }
    }

    private func matchingLines(of line: String, in record: MeetingRecord) -> [MeetingTranscriptLine] {
        guard let text = MeetingSummarySource.line(line), let found = matches[text] else { return [] }
        return MeetingTranscriptLine.lines(of: found, in: record)
    }

    /// The Transcript tab shows the player, and sound plays only with it in
    /// sight.
    private func playLine(_ lineID: UUID) {
        guard let segment = segments.first(where: { $0.id == lineID }) else { return }
        tab = .transcript
        meetings.playback.play(segment, of: id)
    }

    private func showLines(_ lineIDs: [UUID]) {
        tab = .transcript
        reveals += 1
        let playback = meetings.playback
        reveal = MeetingTranscriptReveal(lines: Set(lineIDs), moves: playback.meetingID == id ? playback.moves : 0, count: reveals)
    }

    /// No edit while a transcript or a summary is written: either would
    /// replace the text under the user.
    private func canEditText(_ record: MeetingRecord) -> Bool {
        live == nil && record.status.hasFinalTranscript && record.status != .summarizing && meetings.transcriptPasses[id] == nil
    }

    /// The page shows the edit at once; the save waits for a pause in the
    /// typing, and an emptied line goes only when the edit ends.
    private func editTranscript(_ texts: [UUID: String], ended: Bool) {
        noteEdit(.transcript)
        segments = segments.compactMap { segment in
            guard let text = texts[segment.id] else { return segment }
            return text.isEmpty && ended ? nil : segment.withText(text)
        }
        meetings.textSaves.edited(.transcript, of: id, ended: ended) { [meetings, id] in
            await meetings.editTranscript(id, texts: texts, deleteEmpty: ended)
        }
    }

    private func editSummary(_ markdown: String, ended: Bool) {
        noteEdit(.summary)
        summary = markdown
        meetings.textSaves.edited(.summary, of: id, ended: ended) { [meetings, id] in
            await meetings.editSummary(id, markdown: markdown)
        }
    }

    private func noteEdit(_ part: MeetingEditedText) {
        if editedParts.insert(part).inserted {
            meetings.textEdited(part)
        }
    }
}

/// The transcript and the summary that the matching lines are found for.
private struct MatchesKey: Equatable {
    let segments: [MeetingSegment]
    let source: MeetingSummarySource
}

/// The tabs in one native segmented control.
private struct MeetingTabs: NSViewRepresentable {
    @Binding var selection: MeetingTab
    let tabs: [MeetingTab]

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(
            labels: tabs.map(\.title),
            trackingMode: .selectOne,
            target: context.coordinator,
            action: #selector(Coordinator.changed(_:))
        )
        control.segmentDistribution = .fit
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.selection = $selection
        context.coordinator.tabs = tabs
        control.selectedSegment = tabs.firstIndex(of: selection) ?? -1
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(selection: $selection, tabs: tabs)
    }

    final class Coordinator: NSObject {
        var selection: Binding<MeetingTab>
        var tabs: [MeetingTab]

        init(selection: Binding<MeetingTab>, tabs: [MeetingTab]) {
            self.selection = selection
            self.tabs = tabs
        }

        @objc func changed(_ sender: NSSegmentedControl) {
            guard tabs.indices.contains(sender.selectedSegment) else { return }
            selection.wrappedValue = tabs[sender.selectedSegment]
        }
    }
}

/// The copy icon of the open tab, a checkmark for a moment after a copy.
struct MeetingCopyButton: View {
    let title: String
    let hasText: Bool
    let text: () -> String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(text(), forType: .string)
            if copied {
                AccessibilityNotification.Announcement("Copied").post()
            }
        } label: {
            MeetingIcon(systemName: copied ? "checkmark" : "doc.on.doc")
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .disabled(!hasText)
        .help(title)
        .accessibilityLabel(title)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}

/// An icon button label of the meeting page: a square of the same size for
/// each symbol, so icons of different widths line up by their centers. Its
/// control uses the plain style: the borderless styles draw a menu's image
/// themselves and leave out this frame.
struct MeetingIcon: View {
    let systemName: String
    var tint: Color?
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Image(systemName: systemName)
            .foregroundStyle(isEnabled ? tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
            .frame(width: AppMetrics.iconButtonSize, height: AppMetrics.iconButtonSize)
            .contentShape(Rectangle())
    }
}

/// While the meeting records: the timer, and a meter for each track with its
/// problem, or the mute of the microphone, in place of the meter.
private struct MeetingLiveMeta: View {
    let session: MeetingSession

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                Circle()
                    .fill(session.isPaused ? Color.secondary : Color.red)
                    .frame(width: 8, height: 8)
                if session.isPaused {
                    Text("Paused")
                        .font(AppTypography.bodyMedium)
                }
                MeetingTimer(session: session)
            }
            track(.you, level: session.youLevel)
            if session.hasCallTrack {
                track(.them, level: session.callAudioProblem == nil ? session.themLevel : 0)
            }
        }
        .font(AppTypography.body)
        .foregroundStyle(MainWindowPalette.secondaryText)
    }

    private func label(_ track: MeetingTrack) -> String {
        session.record.speakerLabels?.label(track) ?? track.speakerLabel
    }

    /// A failed track shows its cause in place of the meter.
    @ViewBuilder
    private func track(_ track: MeetingTrack, level: Float) -> some View {
        if let problem = session.failedTracks[track] {
            Label(label(track), systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .help(problem)
        } else if track == .you, session.microphoneMuted {
            Label("\(track.speakerLabel) muted", systemImage: "mic.slash")
                .foregroundStyle(.orange)
        } else {
            HStack(spacing: 6) {
                Text(label(track))
                MeetingLevelMeter(level: level, tint: track == .you ? .accentColor : MainWindowPalette.secondaryText, isPaused: session.isPaused)
            }
        }
    }
}

/// No sound from the call, or a new microphone, above the tabs.
private struct MeetingLiveBanner: View {
    let session: MeetingSession
    let meetings: MeetingCoordinator

    var body: some View {
        if session.hasCallTrack, let problem = session.callAudioProblem {
            switch problem {
            case .neverHeard:
                InlineStatusBanner(
                    icon: "exclamationmark.circle",
                    tint: .orange,
                    title: "No sound from the call for \(MeetingDurationText.spelledOut(MeetingRecorder.callSilenceLimit))",
                    detail: "If people are talking, Suniye may need permission to record system audio.",
                    actionTitle: "Open System Settings",
                    action: { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!) }
                )
            case let .stopped(since):
                InlineStatusBanner(
                    icon: "exclamationmark.circle",
                    tint: .orange,
                    title: "Call audio stopped",
                    detail: "No sound from the call since \(MeetingTranscript.clock(since)).",
                    actionTitle: "Restart Call Audio",
                    action: { meetings.restartCallAudio() }
                )
            }
        } else if let name = session.changedInput {
            InlineStatusBanner(
                icon: "mic",
                tint: .accentColor,
                title: "Microphone changed",
                detail: "Recording continues with \(name)."
            )
        }
    }
}

/// Five bars for a track: its last five levels, the newest on the right.
struct MeetingLevelMeter: View {
    let level: Float
    let tint: Color
    var restTint = MainWindowPalette.divider
    var barWidth: CGFloat = 3
    var height: CGFloat = 14
    /// While paused the bars rest. A pause sends one zero, so the bars before
    /// it would otherwise stay up for the whole pause.
    var isPaused = false
    @State private var levels = [Float](repeating: 0, count: 5)

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(levels.indices, id: \.self) { index in
                RoundedRectangle(cornerRadius: barWidth / 2)
                    .fill(levels[index] > 0.02 ? tint : restTint)
                    .frame(width: barWidth, height: 3 + (height - 3) * CGFloat(min(max(levels[index], 0), 1)))
            }
        }
        .frame(height: height, alignment: .bottom)
        .animation(.linear(duration: 0.066), value: levels)
        .onChange(of: level) { _, newLevel in
            guard !isPaused else { return }
            levels = Array((levels + [newLevel]).suffix(5))
        }
        .onChange(of: isPaused) { _, paused in
            if paused {
                levels = [Float](repeating: 0, count: 5)
            }
        }
        .accessibilityHidden(true)
    }
}
