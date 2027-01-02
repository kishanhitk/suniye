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
    /// Nil until the notes are read, and when they cannot be read.
    let notes: String?
    /// The summary as the page shows it; nil until it is read.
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
    /// Opens the Summary tab; nil while the page cannot show the summary.
    let openSummary: (() -> Void)?
    let cancelled: () -> Void
    let askAgain: (MeetingAskRequest) -> Void
    /// Sends a request over the meeting as the page shows it now. False
    /// when no model can answer. Nil until the page has read what an Ask
    /// reads, such as the final transcript after the recording stops.
    let send: ((MeetingAskRequest) -> Bool)?
    let addedToNotes: () -> Void
    /// "Ask All Meetings": the question goes to Ask your meetings. Nil while
    /// no model can answer it.
    let askAllMeetings: ((String) -> Void)?
    @State private var adding = false
    @State private var addFailed = false

    var body: some View {
        Group {
            content
            if asks.unsaved.contains(record.id) {
                notice(asks.answers[record.id] == nil ? "Couldn’t remove the last answer." : "Couldn’t save this answer.", action: "Try Again") {
                    asks.saveAgain(record.id)
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let submission = asks.working, submission.meetingID == record.id {
            MeetingAskCard(title: submission.request.title) {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(asks.readsSummary ? "Reading the summary…" : "Reading the transcript…")
                        .foregroundStyle(MainWindowPalette.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Cancel") {
                        asks.cancel()
                        cancelled()
                    }
                    .keyboardShortcut(.cancelAction)
                }
            }
        } else if showsModelPanel, availability == .needsDownload || availability == .unavailable {
            MeetingAskModelCard(availability: availability, appState: appState) { showsModelPanel = false }
        } else if let failure = asks.failures[record.id] {
            self.failure(failure.submission, failure.error)
        } else if let saved = asks.answers[record.id] {
            answer(saved)
        }
    }

    // MARK: - Answer

    private func answer(_ saved: MeetingSavedAnswer) -> some View {
        MeetingAskCard(title: saved.request.title, close: { asks.close(record.id) }) {
            if saved.answer.sentences.isEmpty {
                Text(saved.emptyText)
            } else {
                MeetingAnswerScroll {
                    MeetingAnswerText(sentences: saved.answer.sentences, source: source, opensSummary: openSummary != nil) { target in
                        switch target {
                        case let .line(cite):
                            guard let segment = cite.segment(in: segments) else { return }
                            if canPlay {
                                play(segment.id)
                            } else {
                                show([segment.id])
                            }
                        case .summary:
                            openSummary?()
                        }
                    }
                }
            }
            if let question = saved.questionForAllMeetings, let askAllMeetings {
                Button("Ask All Meetings") { askAllMeetings(question) }
            }
            // The notes and the transcript are not the source of a list from the summary.
            if saved.summaryDigest != nil {
                if let summary, saved.summaryChanged(summary) {
                    notice("The summary changed after this answer.", action: "Ask Again") { askAgain(saved.request) }
                }
            } else if showsChanges, let notes, let message = saved.changes(notes: notes, segments: segments, speakerLabels: record.speakerLabels).answerMessage {
                notice(message, action: "Ask Again") { askAgain(saved.request) }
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

    /// The speaker and the text of a cited line, for its tooltip; nil when
    /// the line is not in the transcript any more.
    private func source(of cite: MeetingAnswer.Cite) -> String? {
        guard let segment = cite.segment(in: segments) else { return nil }
        return (record.speakerLabels.map { "\($0.label(segment)): " } ?? "") + segment.text
    }

    private func notice(_ message: String, action: String, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(MainWindowPalette.secondaryText)
                .accessibilityHidden(true)
            Text(message)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action, action: perform)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: AppMetrics.cardCornerRadius, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    // MARK: - Failure

    private func failure(_ submission: MeetingAskSubmission, _ error: MeetingAnswerError) -> some View {
        MeetingAskCard(title: submission.request.title, close: { asks.closeFailure(record.id) }) {
            MeetingAskFailureContent(
                error: error,
                hosted: !submission.engine.isOnDevice,
                canRunOnThisMac: asks.onThisMacEngine != nil,
                appState: appState,
                tryAgain: send.map { send in
                    {
                        if await !asks.tryAgain(record.id, ask: send) {
                            showsModelPanel = true
                        }
                    }
                },
                askOnThisMac: { asks.askOnThisMac(record.id) }
            )
        }
    }
}

/// The card of an Ask: its title, a close button, and its content.
struct MeetingAskCard<Content: View>: View {
    let title: String
    var close: (() -> Void)?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title)
                    .font(AppTypography.bodyMedium.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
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
                MeetingModelDownload(appState: appState, alignment: .leading)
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
    /// Nil while Try Again cannot ask: its button is off.
    let tryAgain: (() async -> Void)?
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

    @ViewBuilder
    private func button(_ action: MeetingSummaryFailureAction) -> some View {
        switch action {
        case .tryAgain:
            Button("Try Again") {
                Task { await tryAgain?() }
            }
            .disabled(tryAgain == nil)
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

extension View {
    /// The page content above an Ask. A long answer leaves it this height, so
    /// a clicked time can show its line, and notes stay in reach.
    func aboveMeetingAsk() -> some View {
        frame(minHeight: 100)
    }
}

/// The text of an answer; it scrolls when the page has no room for all of it.
/// The page gives the room: its Ask has a higher layout priority than the
/// content above it. In the card, the text has the lowest priority: it gets
/// the height that the other rows leave. With an equal priority it can get
/// only an equal share, and then it scrolls although the card has room.
///
/// The content is always in the scroll view. `ViewThatFits` with a plain and
/// a scrolling form builds all rows of a list again each time a view around it
/// asks for a size, and the app stops for seconds.
struct MeetingAnswerScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content
    /// The page has no room for all of the content.
    @State private var isCut = false

    var body: some View {
        CappedHeight {
            ScrollView {
                content()
                    .padding(.horizontal, Self.rowInset)
                    .subtleEnclosingScroller()
                    .onGeometryChange(for: Bool.self) { content in
                        guard let room = content.bounds(of: Self.room) else { return false }
                        // SwiftUI rounds the height of the room to pixels.
                        return content.size.height - room.height >= 1
                    } action: { isCut = $0 }
            }
            .contentMargins(.bottom, isCut ? Self.fade : 0, for: .scrollContent)
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicatorsFlash(trigger: isCut)
            .coordinateSpace(Self.room)
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: isCut ? Self.fade : 0)
                }
            }
        }
        .padding(.horizontal, -Self.rowInset)
        .layoutPriority(-1)
    }

    /// The last visible row fades out, so a cut answer does not look complete.
    private static var fade: CGFloat { 16 }
    /// A row under the pointer has a background that is wider than its text on
    /// both sides, and a scroll view clips its content.
    private static var rowInset: CGFloat { 8 }
    /// The bounds of the scroll view. The space `.scrollView` leaves out the
    /// margin under the content.
    private nonisolated static var room: NamedCoordinateSpace { .named("room") }
}

/// Lays its content out at its ideal height, but never higher than the room.
private struct CappedHeight: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let ideal = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: ideal.width, height: min(ideal.height, proposal.height ?? .infinity))
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// The answer's sentences, with the time of each cited line, or the summary
/// of a meeting, as a link after the sentence. The text can be selected,
/// VoiceOver lists the links, and a time's tooltip shows its line. A time
/// whose line is gone is plain text.
struct MeetingAnswerText: NSViewRepresentable {
    private let text: NSAttributedString
    private let targets: [MeetingAnswer.Sentence.Target]
    private let open: (MeetingAnswer.Sentence.Target) -> Void

    /// `label`: the text of a link, its time or "Summary", or for Ask your
    /// meetings also its meeting and day. `source`: the tooltip of a cited
    /// time; nil when its line is gone. `opensSummary`: false shows a Summary
    /// link as plain text. `meeting`: the first row of the tooltip of a link,
    /// its meeting.
    init(
        sentences: [MeetingAnswer.Sentence],
        label: (MeetingAnswer.Link) -> String = { $0.target.label },
        source: (MeetingAnswer.Cite) -> String?,
        opensSummary: Bool = true,
        meeting: (MeetingAnswer.Link) -> String? = { _ in nil },
        open: @escaping (MeetingAnswer.Sentence.Target) -> Void
    ) {
        let links = sentences.links
        text = Self.text(sentences, links: links, label: label, source: source, meeting: meeting, opensSummary: opensSummary)
        targets = links.compactMap { $0?.target }
        self.open = open
    }

    func makeNSView(context: Context) -> NSTextView {
        let textView = NSTextView(usingTextLayoutManager: false)
        textView.textContainer?.replaceLayoutManager(MeetingAnswerLayoutManager())
        textView.isEditable = false
        textView.isSelectable = true
        // SwiftUI sets the frame. A resizable text view also changes its own
        // frame and origin, at each width that `sizeThatFits` lays out.
        textView.isVerticallyResizable = false
        textView.drawsBackground = false
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        textView.delegate = context.coordinator
        return textView
    }

    func updateNSView(_ textView: NSTextView, context: Context) {
        context.coordinator.open = open
        context.coordinator.targets = targets
        guard context.coordinator.text !== text else { return }
        context.coordinator.text = text
        guard textView.textStorage?.isEqual(to: text) != true else { return }
        textView.textStorage?.setAttributedString(text)
        context.coordinator.heights = [:]
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
        guard let container = nsView.textContainer, let layout = nsView.layoutManager else { return nil }
        let width = proposal.width ?? 400
        if let height = context.coordinator.heights[width] {
            return CGSize(width: width, height: height)
        }
        // SwiftUI also measures widths that the view does not get.
        defer { container.containerSize.width = nsView.frame.width }
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let height = ceil(layout.usedRect(for: container).height)
        context.coordinator.heights[width] = height
        return CGSize(width: width, height: height)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(open: open)
    }

    private static func text(_ sentences: [MeetingAnswer.Sentence], links: [MeetingAnswer.Link?], label: (MeetingAnswer.Link) -> String, source: (MeetingAnswer.Cite) -> String?, meeting: (MeetingAnswer.Link) -> String?, opensSummary: Bool) -> NSAttributedString {
        let font = NSFont.preferredFont(forTextStyle: .body)
        let plain: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        let titleRow: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: font.pointSize, weight: .medium), .foregroundColor: NSColor.labelColor]
        let sectionRow: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: font.pointSize - 1), .foregroundColor: NSColor.secondaryLabelColor]
        let text = NSMutableAttributedString()
        var spaces: [(location: Int, before: CGFloat)] = []
        var targetIndex = 0
        for (index, (sentence, link)) in zip(sentences, links).enumerated() {
            text.append(NSAttributedString(string: sentence.lead(first: index == 0, bullet: bullet, beforeMeeting: "\n"), attributes: plain))
            let own: [NSAttributedString.Key: Any]
            switch sentence.start {
            case .meeting:
                own = titleRow
                spaces.append((text.length, 10))
            case .section:
                own = sectionRow
                spaces.append((text.length, 3))
            case .sameLine, .line, .item:
                own = plain
            }
            guard let link else {
                text.append(NSAttributedString(string: sentence.text, attributes: own))
                continue
            }
            let (words, end) = sentence.parts
            let titleStart = text.length
            text.append(NSAttributedString(string: words + "\u{00A0}", attributes: own))
            var time: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: font.pointSize - 1, weight: .medium),
                .foregroundColor: NSColor.secondaryLabelColor,
                .backgroundColor: NSColor.quaternaryLabelColor.withAlphaComponent(0.12),
            ]
            switch link.target {
            case let .line(cite):
                if let line = source(cite) {
                    time[.link] = Coordinator.url(targetIndex)
                    time[.toolTip] = [meeting(link), line].compactMap(\.self).joined(separator: "\n")
                }
            case .summary:
                if opensSummary {
                    time[.link] = Coordinator.url(targetIndex)
                }
                if let meeting = meeting(link) {
                    time[.toolTip] = meeting
                }
            }
            let shown = sentence.start == .meeting ? label(link).replacing(" ", with: "\u{00A0}") : label(link)
            text.append(NSAttributedString(string: "\u{202F}\(shown)\u{202F}", attributes: time))
            // VoiceOver reads the text of a link: the title and its day.
            if sentence.start == .meeting {
                text.addAttribute(.link, value: Coordinator.url(targetIndex), range: NSRange(location: titleStart, length: text.length - titleStart))
            }
            text.append(NSAttributedString(string: end, attributes: own))
            targetIndex += 1
        }
        hangItems(in: text, font: font)
        let string = text.string as NSString
        for space in spaces {
            let style = NSMutableParagraphStyle()
            style.paragraphSpacingBefore = space.before
            text.addAttribute(.paragraphStyle, value: style, range: string.paragraphRange(for: NSRange(location: space.location, length: 0)))
        }
        return text
    }

    private static let bullet = "•\u{2002}"

    /// The next rows of an item start under its text, not under its bullet.
    private static func hangItems(in text: NSMutableAttributedString, font: NSFont) {
        let item = NSMutableParagraphStyle()
        item.headIndent = (bullet as NSString).size(withAttributes: [.font: font]).width
        let string = text.string as NSString
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: [.byParagraphs, .substringNotRequired]) { _, range, enclosing, _ in
            if string.range(of: bullet, options: .anchored, range: range).location != NSNotFound {
                text.addAttribute(.paragraphStyle, value: item, range: enclosing)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var open: (MeetingAnswer.Sentence.Target) -> Void
        var targets: [MeetingAnswer.Sentence.Target] = []
        /// The text that the view shows, and its height at each width that
        /// SwiftUI measured: a layout of a long text takes long.
        var text: NSAttributedString?
        var heights: [CGFloat: CGFloat] = [:]

        init(open: @escaping (MeetingAnswer.Sentence.Target) -> Void) {
            self.open = open
        }

        private static let scheme = "suniye-cite"

        static func url(_ index: Int) -> URL {
            URL(string: "\(scheme):\(index)")!
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let url = link as? URL, url.scheme == Self.scheme,
                  let index = Int(url.absoluteString.dropFirst(Self.scheme.count + 1)), targets.indices.contains(index) else { return false }
            open(targets[index])
            return true
        }
    }
}

/// Keeps the box of a link behind its words. A plain layout manager fills the
/// rest of the row at which a link wraps, and the indent of the next row.
private final class MeetingAnswerLayoutManager: NSLayoutManager {
    override func fillBackgroundRectArray(_ rects: UnsafePointer<NSRect>, count: Int, forCharacterRange characters: NSRange, color: NSColor) {
        // The selection also comes here, and keeps its full rows.
        guard textStorage?.attribute(.backgroundColor, at: characters.location, effectiveRange: nil) as? NSColor == color else {
            return super.fillBackgroundRectArray(rects, count: count, forCharacterRange: characters, color: color)
        }
        let origin = firstTextView?.textContainerOrigin ?? .zero
        var boxes: [NSRect] = []
        enumerateLineFragments(forGlyphRange: glyphRange(forCharacterRange: characters, actualCharacterRange: nil)) { _, used, _, _, _ in
            let row = used.offsetBy(dx: origin.x, dy: origin.y)
            boxes += UnsafeBufferPointer(start: rects, count: count).map { $0.intersection(row) }.filter { !$0.isEmpty }
        }
        super.fillBackgroundRectArray(boxes, count: boxes.count, forCharacterRange: characters, color: color)
    }
}
