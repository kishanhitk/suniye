import AppKit
import SuniyeAnalytics
import SwiftUI

/// The Ask of a meeting above its Ask field: the answer, the Ask at work,
/// its failure, or why no model can answer.
struct MeetingAskPanel: View {
    let asks: MeetingAsks
    let appState: AppState
    let record: MeetingRecord
    /// The transcript as the page shows it, the live lines while the meeting
    /// records; empty until the final transcript, so no time is a link.
    let segments: [MeetingSegment]
    /// Nil until the notes are read; "" when they cannot be read.
    let notes: String?
    /// The summary as the page shows it.
    let summary: String?
    let availability: MeetingSummaryAvailability
    /// The page shows why no model can answer.
    @Binding var showsModelPanel: Bool
    /// The transcript is final: an answer tells when its text changed.
    let showsChanges: Bool
    /// The meeting's audio can play.
    let canPlay: Bool
    let play: (UUID) -> Void
    let show: ([UUID]) -> Void
    let cancelled: () -> Void
    /// Escape cancels the working Ask; false while the recipes menu is open.
    let escapeCancels: Bool
    /// The request again, and the interval of the answer that it replaces.
    let askAgain: (MeetingAskRequest, MeetingAskInterval?) -> Void
    let addedToNotes: () -> Void
    /// "Ask All Meetings": the question goes to Ask your meetings. Nil while
    /// no model can answer it.
    let askAllMeetings: ((String) -> Void)?
    /// Nil while the summary cannot be edited.
    let replaceSummary: ((MeetingSummaryProposal) async -> Void)?
    @State private var adding = false
    @State private var replacing = false
    @State private var addFailed = false

    var body: some View {
        if let submission = asks.working, submission.meetingID == record.id {
            MeetingAskCard(title: submission.request.title, detail: detail(submission.request)) {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Reading the transcript…")
                        .foregroundStyle(MainWindowPalette.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Cancel") {
                        asks.cancel()
                        cancelled()
                    }
                    .keyboardShortcut(escapeCancels ? .cancelAction : nil)
                }
            }
        } else if showsModelPanel, availability == .needsDownload || availability == .unavailable {
            MeetingAskModelCard(availability: availability, appState: appState) { showsModelPanel = false }
        } else if let failure = asks.failures[record.id] {
            self.failure(failure.submission, failure.error)
        } else if let proposal = asks.proposals[record.id] {
            switch proposal {
            case let .ready(proposal):
                self.proposal(proposal)
            case let .changed(request):
                MeetingAskCard(title: request.title, close: { asks.closeProposal(record.id) }) {
                    changed("The summary changed after this proposal.") { askAgain(request, nil) }
                }
            }
        } else if let saved = asks.answers[record.id] {
            answer(saved)
        }
    }

    // MARK: - Answer

    private func answer(_ saved: MeetingSavedAnswer) -> some View {
        MeetingAskCard(title: saved.request.title, detail: detail(saved.request), close: { asks.close(record.id) }) {
            if saved.answer.sentences.isEmpty {
                Text(empty(saved))
                if case let .question(question) = saved.request, let askAllMeetings {
                    Button("Ask All Meetings") { askAllMeetings(question) }
                }
            } else {
                MeetingAnswerText(sentences: saved.answer.sentences, source: source) { cite in
                    guard let segment = cite.segment(in: segments) else { return }
                    if canPlay {
                        play(segment.id)
                    } else {
                        show([segment.id])
                    }
                }
            }
            if showsChanges, let notes, let message = saved.changes(notes: notes, segments: segments, speakerLabels: record.speakerLabels).answerMessage {
                changed(message) { askAgain(saved.request, saved.interval) }
            }
            if !saved.answer.sentences.isEmpty {
                HStack(spacing: 10) {
                    MeetingAnswerCopyButton(text: saved.answer.plainText)
                    Button("Add to Notes") {
                        adding = true
                        Task {
                            do {
                                try await asks.addToNotes(record.id)
                                addedToNotes()
                            } catch {
                                addFailed = true
                            }
                            adding = false
                        }
                    }
                    .disabled(adding)
                }
                .alert("Couldn’t add the answer to your notes", isPresented: $addFailed) {
                    Button("OK", role: .cancel) {}
                }
            }
        }
    }

    private func detail(_ request: MeetingAskRequest) -> String? {
        request == .missed ? "Last \(MeetingAskInterval.missedMinutes) min" : nil
    }

    private func empty(_ saved: MeetingSavedAnswer) -> String {
        switch saved.request {
        case .question: MeetingAnswerPrompt.notSaid
        case .recipe: MeetingRecipePrompt.nothing
        case .missed: saved.readNoLines ? MeetingAnswerPrompt.noLinesToMiss : MeetingAnswerPrompt.nothingMissed
        }
    }

    /// The speaker and the text of a cited line, for its tooltip; nil when
    /// the line is not in the transcript any more.
    private func source(of cite: MeetingAnswer.Cite) -> String? {
        guard let segment = cite.segment(in: segments) else { return nil }
        return (record.speakerLabels.map { "\($0.label(segment.track)): " } ?? "") + segment.text
    }

    private func changed(_ message: String, askAgain: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(MainWindowPalette.secondaryText)
                .accessibilityHidden(true)
            Text(message)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Ask Again", action: askAgain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: AppMetrics.cardCornerRadius, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    // MARK: - Shorter summary

    /// The proposal shows only after the summary and the notes have loaded
    /// and are the ones that it read.
    private func proposal(_ proposal: MeetingSummaryProposal) -> some View {
        let stale = notes.flatMap { notes in summary.map { proposal.isStale(summary: $0, notes: notes) } }
        return MeetingAskCard(title: proposal.submission.request.title, close: { asks.closeProposal(record.id) }) {
            if stale == false {
                proposalBody(proposal)
            }
        }
        .onChange(of: stale, initial: true) { _, stale in
            if stale == true {
                asks.proposalChanged(record.id)
            }
        }
    }

    @ViewBuilder
    private func proposalBody(_ proposal: MeetingSummaryProposal) -> some View {
            MarkdownTextEditor(markdown: proposal.body, documentID: "proposal-\(proposal.submission.id.uuidString)")
                .frame(minHeight: 120, maxHeight: 320)
            HStack(spacing: 10) {
                Button("Replace Summary") {
                    replacing = true
                    Task {
                        await replaceSummary?(proposal)
                        replacing = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(replacing || replaceSummary == nil)
                MeetingAnswerCopyButton(text: proposal.body)
            }
    }

    // MARK: - Failure

    private func failure(_ submission: MeetingAskSubmission, _ error: MeetingAnswerError) -> some View {
        MeetingAskCard(title: submission.request.title, close: { asks.closeFailure(record.id) }) {
            MeetingAskFailureContent(
                error: error,
                hosted: !submission.engine.isOnDevice,
                canRunOnThisMac: asks.onThisMacEngine != nil,
                appState: appState,
                tryAgain: { await asks.tryAgain(record.id) },
                askOnThisMac: { asks.askOnThisMac(record.id) }
            )
        }
    }
}

/// The card of an Ask: its title, a close button, and its content.
struct MeetingAskCard<Content: View>: View {
    let title: String
    /// Beside the title, such as the minutes that "What did I miss?" read.
    var detail: String?
    var close: (() -> Void)?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title)
                        .font(AppTypography.bodyMedium.weight(.semibold))
                        .textSelection(.enabled)
                    if let detail {
                        Text(numbers: detail)
                            .font(AppTypography.caption)
                            .foregroundStyle(MainWindowPalette.secondaryText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let close {
                    Button(action: close) {
                        Image(systemName: "xmark")
                            .fontWeight(.semibold)
                    }
                    .buttonStyle(.plain)
                    .help("Close")
                    .accessibilityLabel("Close")
                }
            }
            content()
        }
        .font(AppTypography.body)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppMetrics.cardCornerRadius + 4, style: .continuous)
                .fill(MainWindowPalette.cardBackground)
                .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppMetrics.cardCornerRadius + 4, style: .continuous)
                .strokeBorder(MainWindowPalette.cardStroke, lineWidth: 1)
        )
    }
}

/// Why no model can answer: the local model's download, or none on this Mac.
struct MeetingAskModelCard: View {
    let availability: MeetingSummaryAvailability
    let appState: AppState
    let close: () -> Void

    var body: some View {
        if availability == .unavailable {
            MeetingAskCard(title: "Answers aren’t available on this Mac", close: close) {
                Text("They need Apple Intelligence or the local model.")
                    .foregroundStyle(MainWindowPalette.secondaryText)
            }
        } else {
            MeetingAskCard(title: "Answers need a model", close: close) {
                Text("Download the local model to ask about your meetings.")
                    .foregroundStyle(MainWindowPalette.secondaryText)
                MeetingModelDownload(appState: appState)
            }
        }
    }
}

/// The cause of a failed Ask and its buttons, the main one first.
struct MeetingAskFailureContent: View {
    let error: MeetingAnswerError
    let hosted: Bool
    let canRunOnThisMac: Bool
    let appState: AppState
    let tryAgain: () async -> Void
    let askOnThisMac: () -> Void

    var body: some View {
        let actions = error.actions(hosted: hosted, canRunOnThisMac: canRunOnThisMac)
        Text(error.cause(hosted: hosted))
        if !actions.isEmpty {
            HStack(spacing: 10) {
                ForEach(Array(actions.enumerated()), id: \.offset) { index, action in
                    if index == 0 {
                        button(action).buttonStyle(.borderedProminent)
                    } else {
                        button(action)
                    }
                }
            }
        }
    }

    private func button(_ action: MeetingSummaryFailureAction) -> some View {
        switch action {
        case .tryAgain:
            Button("Try Again") {
                Task { await tryAgain() }
            }
        case .meetingSettings:
            Button("Meeting Settings…") { appState.openMainWindow(at: .row(.summaryModel)) }
        case .onThisMac:
            Button("Ask on this Mac", action: askOnThisMac)
        case .manageUsage:
            Button("Manage Usage") { NSWorkspace.shared.open(ChatGPTPlanClient.usageURL) }
        }
    }
}

/// "Copy", and "Copied" for a moment after a copy.
struct MeetingAnswerCopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(text, forType: .string)
            if copied {
                AccessibilityNotification.Announcement("Copied").post()
            }
        } label: {
            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}

/// The answer's sentences, with the time of each cited line as a link after
/// the sentence. The text can be selected, VoiceOver lists the links, and a
/// time's tooltip shows its line. A time whose line is gone is plain text.
struct MeetingAnswerText: NSViewRepresentable {
    let sentences: [MeetingAnswer.Sentence]
    /// The text of a cite: its time, or for Ask your meetings also its
    /// meeting and day.
    var label: (MeetingAnswer.Cite) -> String = { $0.time }
    /// The tooltip of a cited time; nil when its line is gone.
    let source: (MeetingAnswer.Cite) -> String?
    let open: (MeetingAnswer.Cite) -> Void

    func makeNSView(context: Context) -> NSTextView {
        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.linkTextAttributes = [.foregroundColor: NSColor.secondaryLabelColor, .cursor: NSCursor.pointingHand]
        textView.delegate = context.coordinator
        return textView
    }

    func updateNSView(_ textView: NSTextView, context: Context) {
        context.coordinator.open = open
        context.coordinator.cites = sentences.compactMap(\.cite)
        let text = Self.text(sentences, label: label, source: source)
        if textView.textStorage?.isEqual(to: text) != true {
            textView.textStorage?.setAttributedString(text)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
        guard let container = nsView.textContainer, let layout = nsView.layoutManager else { return nil }
        let width = proposal.width ?? 400
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        return CGSize(width: width, height: ceil(layout.usedRect(for: container).height))
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(open: open)
    }

    private static func text(_ sentences: [MeetingAnswer.Sentence], label: (MeetingAnswer.Cite) -> String, source: (MeetingAnswer.Cite) -> String?) -> NSAttributedString {
        let font = NSFont.preferredFont(forTextStyle: .body)
        let plain: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        let text = NSMutableAttributedString()
        var citeIndex = 0
        for (index, sentence) in sentences.enumerated() {
            text.append(NSAttributedString(string: sentence.lead(first: index == 0, bullet: "•\u{2002}"), attributes: plain))
            guard let cite = sentence.cite else {
                text.append(NSAttributedString(string: sentence.text, attributes: plain))
                continue
            }
            let (words, end) = sentence.parts
            text.append(NSAttributedString(string: words + " ", attributes: plain))
            var time: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: font.pointSize - 1, weight: .medium),
                .foregroundColor: NSColor.secondaryLabelColor,
                .backgroundColor: NSColor.quaternaryLabelColor.withAlphaComponent(0.12),
            ]
            if let line = source(cite) {
                time[.link] = Coordinator.url(citeIndex)
                time[.toolTip] = line
            }
            text.append(NSAttributedString(string: "\u{2009}\(label(cite))\u{2009}", attributes: time))
            text.append(NSAttributedString(string: end, attributes: plain))
            citeIndex += 1
        }
        return text
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var open: (MeetingAnswer.Cite) -> Void
        var cites: [MeetingAnswer.Cite] = []

        init(open: @escaping (MeetingAnswer.Cite) -> Void) {
            self.open = open
        }

        private static let scheme = "suniye-cite"

        static func url(_ index: Int) -> URL {
            URL(string: "\(scheme):\(index)")!
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let url = link as? URL, url.scheme == Self.scheme,
                  let index = Int(url.absoluteString.dropFirst(Self.scheme.count + 1)), cites.indices.contains(index) else { return false }
            open(cites[index])
            return true
        }
    }
}
