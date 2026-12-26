import AppKit
import SwiftUI

/// A thinner, quieter overlay scroller.
///
/// AppKit exposes no app-wide scroller appearance, and SwiftUI's `ScrollView`
/// only offers show/hide. So the knob is drawn here and installed on the
/// `NSScrollView`s SwiftUI creates.
final class SubtleScroller: NSScroller {
    private static let trackWidth: CGFloat = 9
    private static let knobWidth: CGFloat = 4

    override class func scrollerWidth(
        for controlSize: NSControl.ControlSize,
        scrollerStyle: NSScroller.Style
    ) -> CGFloat {
        trackWidth
    }

    override class var isCompatibleWithOverlayScrollers: Bool { true }

    /// No track: the slot is what makes a scrollbar read as a piece of chrome.
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    override func drawKnob() {
        let knobRect = rect(for: .knob)
        guard knobRect.width > 0, knobRect.height > 0 else {
            return
        }

        // NSScroller does not publish its orientation; the track's own shape is
        // the only thing that says which way it runs.
        let isVertical = bounds.height >= bounds.width
        let rect = isVertical
            ? NSRect(
                x: knobRect.midX - Self.knobWidth / 2,
                y: knobRect.minY + 2,
                width: Self.knobWidth,
                height: max(Self.knobWidth, knobRect.height - 4)
            )
            : NSRect(
                x: knobRect.minX + 2,
                y: knobRect.midY - Self.knobWidth / 2,
                width: max(Self.knobWidth, knobRect.width - 4),
                height: Self.knobWidth
            )

        knobColor.setFill()
        NSBezierPath(roundedRect: rect, xRadius: Self.knobWidth / 2, yRadius: Self.knobWidth / 2).fill()
    }

    private var knobColor: NSColor {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return isDark
            ? NSColor.white.withAlphaComponent(0.28)
            : NSColor.black.withAlphaComponent(0.24)
    }

    /// Restyles every scroll view in a window, including the ones inside
    /// `TextEditor`, which SwiftUI never exposes.
    static func apply(in view: NSView) {
        if let scrollView = view as? NSScrollView {
            scrollView.scrollerStyle = .overlay

            if scrollView.hasVerticalScroller, !(scrollView.verticalScroller is SubtleScroller) {
                scrollView.verticalScroller = SubtleScroller()
            }

            if scrollView.hasHorizontalScroller, !(scrollView.horizontalScroller is SubtleScroller) {
                scrollView.horizontalScroller = SubtleScroller()
            }
        }

        for subview in view.subviews {
            apply(in: subview)
        }
    }
}

/// Walks up to the scroll view this sits inside. Used where the scroll view is
/// created later than the window sweep runs — switching to a settings page, for
/// instance, builds its scroll view long after the window appeared.
private struct EnclosingScrollerInstaller: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            var ancestor = nsView.superview
            while let current = ancestor {
                if let scrollView = current as? NSScrollView {
                    SubtleScroller.apply(in: scrollView)
                    return
                }
                ancestor = current.superview
            }
        }
    }
}

private struct SubtleScrollerInstaller: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        // After this pass of layout, so the scroll views exist to be found.
        DispatchQueue.main.async {
            guard let root = nsView.window?.contentView else {
                return
            }
            SubtleScroller.apply(in: root)
        }
    }
}

extension View {
    /// Applies the thin scroller to every scroll view in this view's window.
    /// Attach once per window or sheet root.
    func subtleScrollers() -> some View {
        background(SubtleScrollerInstaller().frame(width: 0, height: 0))
    }

    /// Applies it to the scroll view this content is inside. Attach to scrolling
    /// content that appears after its window does.
    func subtleEnclosingScroller() -> some View {
        background(EnclosingScrollerInstaller().frame(width: 0, height: 0))
    }
}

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

extension View {
    /// The page content above an Ask. A long answer leaves it this height, so
    /// a clicked time can show its line, and notes stay in reach.
    func aboveMeetingAsk() -> some View {
        frame(minHeight: 100)
    }
}

struct MeetingAnswerScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            content()
            ScrollView {
                content()
                    .subtleEnclosingScroller()
            }
            .contentMargins(.bottom, Self.fade, for: .scrollContent)
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: Self.fade)
                }
            }
            .scrollIndicatorsFlash(onAppear: true)
        }
        .layoutPriority(-1)
    }

    /// The last visible row fades out, so a cut answer does not look complete.
    private static var fade: CGFloat { 16 }
}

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
        textView.isVerticallyResizable = false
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
        // SwiftUI also measures widths that the view does not get.
        defer { container.containerSize.width = nsView.frame.width }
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
            text.append(NSAttributedString(string: sentence.lead(first: index == 0, bullet: bullet), attributes: plain))
            guard let cite = sentence.cite else {
                text.append(NSAttributedString(string: sentence.text, attributes: plain))
                continue
            }
            let (words, end) = sentence.parts
            text.append(NSAttributedString(string: words + "\u{00A0}", attributes: plain))
            var time: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: font.pointSize - 1, weight: .medium),
                .foregroundColor: NSColor.secondaryLabelColor,
                .backgroundColor: NSColor.quaternaryLabelColor.withAlphaComponent(0.12),
            ]
            if let line = source(cite) {
                time[.link] = Coordinator.url(citeIndex)
                time[.toolTip] = line
            }
            text.append(NSAttributedString(string: "\u{202F}\(label(cite))\u{202F}", attributes: time))
            text.append(NSAttributedString(string: end, attributes: plain))
            citeIndex += 1
        }
        hangItems(in: text, font: font)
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

enum AppTypography {
    // Semantic text styles so the UI follows the user's system text size; at the
    // default size these match the previous fixed points exactly (title2 17,
    // headline 13 semibold, body 13, callout 12, subheadline 11, caption 10).
    static let appTitle = Font.title2.weight(.semibold)
    static let sidebarIcon = Font.body
    static let sidebarLabel = Font.body
    static let sidebarLabelSelected = Font.body.weight(.medium)
    static let pageTitle = Font.title2.weight(.semibold)
    /// One rung below `pageTitle`, so a card heading cannot be mistaken for the
    /// page heading when both are on screen.
    static let cardTitle = Font.title3.weight(.semibold)
    /// Settings rows in the flattened pages. Body, not callout: callout is 12pt
    /// against body's 13pt on macOS, which put the pages' own content a step
    /// below the sidebar's navigation labels.
    static let rowTitle = Font.body
    /// The Transcripts headline reads as a sentence, so it stays regular weight
    /// and leans on size alone.
    static let transcriptsHeadline = Font.system(.largeTitle, design: .default, weight: .regular)
    /// 26pt reads too loose at the system's default tracking; large text wants
    /// negative tracking the same way the small caps below want positive.
    static let transcriptsHeadlineTracking: CGFloat = -0.5
    /// A settings section heading: body size, semibold, sentence case.
    static let settingsSectionTitle = Font.body.weight(.semibold)
    static let body = Font.body
    static let bodyMedium = Font.body.weight(.medium)
    static let subheadline = Font.subheadline
    static let subheadlineSemibold = Font.subheadline.weight(.semibold)
    static let caption = Font.caption
    static let callout = Font.callout
    static let calloutMedium = Font.callout.weight(.medium)
    static let codeCaption = Font.system(.caption, design: .monospaced, weight: .medium)
    static let codeBody = Font.system(.body, design: .monospaced)
    static let codeBodyMedium = Font.system(.body, design: .monospaced, weight: .medium)
    static let codeCalloutSemibold = Font.system(.callout, design: .monospaced, weight: .semibold)
    static let metricValue = Font.system(.title, design: .rounded, weight: .semibold).monospacedDigit()
    static let emptyIcon = Font.system(size: 34, weight: .light)
}

enum AppMetrics {
    /// How opaque the detail pane's scrim is. 1 would kill the material
    /// entirely; this leaves just enough for the pane to still read as glass.
    static let detailPaneOpacity: Double = 0.9

    static let sidebarWidth: CGFloat = 208
    static let sidebarBrandTop: CGFloat = 24
    /// The brand icon is centered on the rows' icon column.
    static let sidebarBrandHorizontal: CGFloat = sidebarPaddingHorizontal + sidebarRowHorizontalPadding + (sidebarIconColumn - sidebarBrandIcon) / 2
    static let sidebarBrandBottom: CGFloat = 24
    static let sidebarBrandIcon: CGFloat = 24
    /// The brand name starts on the rows' text edge.
    static let sidebarBrandSpacing: CGFloat = sidebarPaddingHorizontal + sidebarTextInset - sidebarBrandHorizontal - sidebarBrandIcon
    static let sidebarPaddingHorizontal: CGFloat = 14
    static let sidebarRowSpacing: CGFloat = 2
    static let sidebarRowHorizontalPadding: CGFloat = 12
    static let sidebarIconColumn: CGFloat = 20
    static let sidebarIconSpacing: CGFloat = 12
    /// Where the text of a sidebar row starts: the row padding, the icon
    /// column and the gap after it.
    static let sidebarTextInset: CGFloat = sidebarRowHorizontalPadding + sidebarIconColumn + sidebarIconSpacing
    static let sidebarRowHeight: CGFloat = 32
    static let sidebarRowCornerRadius: CGFloat = 8
    static let sidebarFooterPadding: CGFloat = 18
    static let detailSpacing: CGFloat = 20
    static let detailPaddingHorizontal: CGFloat = 28
    static let detailPaddingTop: CGFloat = 24
    static let detailPaddingBottom: CGFloat = 24
    static let cardPadding: CGFloat = 12
    static let cardCornerRadius: CGFloat = 10
    /// Settings pages: the column stops growing past this width so rows stay
    /// readable when the window is wide.
    static let settingsColumnMaxWidth: CGFloat = 680
    static let settingsSectionSpacing: CGFloat = 28
    /// Row text starts this far inside the card; section headings and
    /// footers start at the same place.
    static let settingsRowInset: CGFloat = 14
    static let settingsRowVerticalPadding: CGFloat = 10
    static let settingsRowMinHeight: CGFloat = 44
    static let metricPanelCornerRadius: CGFloat = 12
    static let cardSectionSpacing: CGFloat = 12
    static let listRowVerticalPadding: CGFloat = 10
    static let emptyStateSpacing: CGFloat = 14
    static let emptyStateMinHeight: CGFloat = 280
    static let emptyStateMaxWidth: CGFloat = 420
    static let iconButtonSize: CGFloat = 24
}

extension MeetingAnswer.Sentence {
    /// What goes before the sentence: a space, a line break, or a line break
    /// and `bullet` for a list item.
    func lead(first: Bool, bullet: String) -> String {
        switch start {
        case .sameLine: first ? "" : " "
        case .line: first ? "" : "\n"
        case .item: (first ? "" : "\n") + bullet
        }
    }

    /// The words, and the end mark that the time goes before; "" when the
    /// sentence has none.
    var parts: (words: String, end: String) {
        guard let last = text.last, ".!?".contains(last) else { return (text, "") }
        return (String(text.dropLast()), String(last))
    }
}

enum MainWindowPalette {
    static let secondaryText = Color.secondary
    static let cardBackground = Color(nsColor: .textBackgroundColor)
    static let cardStroke = Color.primary.opacity(0.06)
}

struct MeetingAnswer {
    struct Cite: Equatable {
        let seconds: Int
        var time: String { String(format: "%02d:%02d", seconds / 60, seconds % 60) }
    }
    struct Sentence: Equatable {
        enum Start { case sameLine, line, item }
        let text: String
        let cite: Cite?
        let start: Start
    }
}

// The answer card in the layout of the meeting page, while the page updates as in a recording.
let answer: [(String, Int?)] = [
    ("User missed the following:", nil),
    ("The payment button was moved to the top of the page because it was below the fold on small phones.", 20),
    ("The price was decided to be 9 euros a month with the first month being free.", 42),
    ("The launch date was decided to be March 17th.", 57),
]

@Observable
final class Page {
    var lines = 9
    var clock = 60
    var answered = false
    var recording = true
}

struct PageView: View {
    let page: Page
    let sentences: [MeetingAnswer.Sentence]

    var body: some View {
        let lines = page.lines
        VStack(alignment: .leading, spacing: 14) {
            Text("Meetings")
            Text("Meeting").font(.title)
            Text(verbatim: "02:\(page.clock)")
            Text("Notes | Transcript")
            ScrollView {
                VStack(alignment: .leading) {
                    ForEach(0 ..< lines, id: \.self) { Text(verbatim: "00:\($0)  Them  Because it is below the fold on small phones. So we move the payment button to the top of the page.") }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .aboveMeetingAsk()
            VStack(spacing: 10) {
                if page.answered {
                    MeetingAskCard(title: "What did I miss?", close: {}) {
                        MeetingAnswerScroll {
                            MeetingAnswerText(sentences: sentences, source: { _ in "Them: line \(lines)" }) { _ in }
                        }
                        HStack(spacing: 10) {
                            MeetingAnswerCopyButton(text: "x")
                            Button("Add to Notes") {}
                        }
                    }
                }
                Text("Ask about this meeting so far")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.1)))
            }
            .layoutPriority(1)
        }
        .padding(.horizontal, 28)
        .padding(.top, 40)
        .padding(.bottom, 24)
    }
}

func textViews(in view: NSView) -> [NSTextView] {
    (view as? NSTextView).map { [$0] } ?? view.subviews.flatMap(textViews)
}

@MainActor
func run() throws {
    setvbuf(stdout, nil, _IOLBF, 0)
    let env = ProcessInfo.processInfo.environment
    let show = env["SHOW"] == "1"
    NSApplication.shared.setActivationPolicy(show ? .regular : .prohibited)
    let sentences = answer.enumerated().map { index, item in
        MeetingAnswer.Sentence(text: item.0, cite: item.1.map { MeetingAnswer.Cite(seconds: $0) }, start: index == 0 ? .line : .item)
    }
    let page = Page()
    let height = env["HEIGHT"].flatMap(Double.init) ?? 680
    let host = NSHostingView(rootView: PageView(page: page, sentences: sentences))
    let window = NSWindow(contentRect: NSRect(x: 200, y: 40, width: 571, height: height), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.contentView = host
    if show { window.makeKeyAndOrderFront(nil) }
    func step(_ seconds: Double) {
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        window.layoutIfNeeded()
    }
    func report(_ name: String) {
        for text in textViews(in: host) {
            let own = text.convert(text.bounds, to: nil)
            let box = text.superview.map { $0.convert($0.bounds, to: nil) } ?? .zero
            print(String(format: "%@: text top %.1f height %.1f, its host top %.1f height %.1f, below its place by %.1f; origin %.1f,%.1f host flipped %@ (%@)",
                         name, own.maxY, own.height, box.maxY, box.height, box.maxY - own.maxY, text.frame.minX, text.frame.minY, text.superview?.isFlipped == true ? "yes" : "no", String(describing: type(of: text.superview!))))
        }
    }
    let version = ProcessInfo.processInfo.operatingSystemVersion
    print("macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)")
    step(0.3)
    page.answered = true
    step(0.5)
    report("answer shown")
    for second in 1 ... 12 {
        page.clock += 1
        if second % 3 == 0 { page.lines += 1 }
        step(show ? 0.5 : 0.1)
        report("after \(second) updates")
    }
    if let out = env["PICTURE"], let picture = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
        host.cacheDisplay(in: host.bounds, to: picture)
        try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
    }
}

try MainActor.assumeIsolated { try run() }

