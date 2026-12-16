import AppKit
import MarkdownEngine
import SwiftUI

/// Markdown with a live preview: the marks hide, except on the line or the
/// span that holds the caret. The text goes in and comes back as Markdown.
/// Each change reports it, and the end of an edit reports it once more when
/// the edit changed the text. ⌘F opens the find bar. `marks` can show lines
/// lighter and give a line a button that opens a popover.
struct MarkdownTextEditor: NSViewRepresentable {
    /// What a change reports: the new text, whether the edit ended, and the
    /// editor's text before the change. The page compares `base` with its own
    /// text to keep text it added while the editor had not shown it yet.
    typealias Edited = (_ markdown: String, _ ended: Bool, _ base: String) -> Void

    let markdown: String
    /// Keeps the undo history of one document apart from another.
    let documentID: String
    var isEditable = false
    /// Puts the caret in the text when the editor opens.
    var focusesOnOpen = false
    var marks: MarkdownLineMarks?
    var edited: Edited = { _, _, _ in }

    func makeNSView(context: Context) -> Host {
        let model = Model(markdown: markdown, documentID: documentID)
        model.isEditable = isEditable
        return Host(model: model, focusesOnOpen: focusesOnOpen)
    }

    static func dismantleNSView(_ host: Host, coordinator: ()) {
        host.dismantle()
    }

    func updateNSView(_ host: Host, context: Context) {
        host.model.edited = edited
        host.model.isEditable = isEditable
        // The engine skips its own update while Writing Tools run.
        host.editorTextView?.isEditable = isEditable
        host.model.documentID = documentID
        host.model.load(markdown)
        host.marks = marks
    }

    /// The text that the editor shows and what the page last gave it.
    @MainActor
    @Observable
    final class Model {
        private(set) var text: String
        var isEditable = false
        var isFocused = false {
            didSet { focusChanged() }
        }
        var documentID: String
        @ObservationIgnored var edited: Edited = { _, _, _ in }
        /// The Markdown that the page gave last; an edit that comes back from
        /// the page is no new text.
        @ObservationIgnored private var source: String
        /// The user changed the text since the edit began.
        @ObservationIgnored private var changed = false

        init(markdown: String, documentID: String) {
            text = markdown
            source = markdown
            self.documentID = documentID
        }

        /// Text from the page: it shows, and it is no edit.
        func load(_ markdown: String) {
            guard markdown != source else { return }
            source = markdown
            guard markdown != text else { return }
            text = markdown
            changed = false
        }

        /// The engine's menu for a right click, with the host's items added.
        @ObservationIgnored var buildMenu: (NSMenu, NSRange) -> NSMenu = { menu, _ in menu }

        /// Text from the engine, as the user changed it.
        func typed(_ markdown: String) {
            guard markdown != text else { return }
            let base = text
            text = markdown
            changed = true
            edited(markdown, false, base)
        }

        private func focusChanged() {
            guard !isFocused, changed else { return }
            changed = false
            edited(text, true, text)
        }
    }

    /// Holds the engine's view. The engine keeps its text view to itself, so
    /// the host finds it below itself to turn on the find bar, and to pass
    /// an undo on as a change: a TextKit 2 text view sends no change notice
    /// for an undo or a redo, so the engine would not see the undone text.
    /// The host also lays the text view out again when the text grows: the
    /// engine keeps a short text at the height of the view, and AppKit then
    /// does not grow the area that draws the text, so the last lines do not
    /// show.
    final class Host: NSView {
        let model: Model
        var marks: MarkdownLineMarks? {
            didSet { markLater() }
        }
        private var focusesOnOpen: Bool
        private let hosting: NSHostingView<EditorView>
        private weak var textView: NSTextView?
        private var undoObservers: [NSObjectProtocol] = []
        private var changeObserver: NSObjectProtocol?
        private var selectionObserver: NSObjectProtocol?
        private var frameObserver: NSObjectProtocol?
        private var heightObservation: NSKeyValueObservation?
        private var markScheduled = false
        /// The line under the pointer that has a button, and its band.
        private var hovered: NSRange?
        private let band = LineBand()
        private let hoverButton = LineButton()
        /// The button of the line that holds the caret, or that a right click
        /// chose.
        private let caretButton = LineButton()
        private var caretLine: NSRange?
        private var popover: NSPopover?

        init(model: Model, focusesOnOpen: Bool = false) {
            self.model = model
            self.focusesOnOpen = focusesOnOpen
            hosting = NSHostingView(rootView: EditorView(model: model))
            super.init(frame: .zero)
            model.buildMenu = { [weak self] menu, selection in
                self?.menu(menu, at: selection) ?? menu
            }
            for button in [hoverButton, caretButton] {
                button.target = self
                button.action = #selector(openPopover(_:))
            }
            hosting.translatesAutoresizingMaskIntoConstraints = false
            addSubview(hosting)
            NSLayoutConstraint.activate([
                hosting.leadingAnchor.constraint(equalTo: leadingAnchor),
                hosting.trailingAnchor.constraint(equalTo: trailingAnchor),
                hosting.topAnchor.constraint(equalTo: topAnchor),
                hosting.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not used")
        }

        deinit {
            undoObservers.forEach(NotificationCenter.default.removeObserver)
            for observer in [changeObserver, selectionObserver, frameObserver].compactMap({ $0 }) {
                NotificationCenter.default.removeObserver(observer)
            }
        }

        /// Leaves the caret where the user put it: a text that another field
        /// edits keeps it.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard focusesOnOpen, let window else { return }
            focusesOnOpen = false
            if (window.firstResponder as? NSTextView)?.isEditable != true {
                model.isFocused = true
            }
        }

        override func layout() {
            super.layout()
            attachIfNeeded()
        }

        /// The engine's text view, once it is in the view tree.
        var editorTextView: NSTextView? {
            attachIfNeeded()
            return textView
        }

        private func attachIfNeeded() {
            guard textView == nil, let found = Self.firstTextView(in: hosting) else { return }
            textView = found
            found.usesFindBar = true
            found.isIncrementalSearchingEnabled = true
            heightObservation = found.textLayoutManager?.observe(\.usageBoundsForTextContainer, options: .initial) { [weak found] _, _ in
                DispatchQueue.main.async { found?.needsLayout = true }
            }
            changeObserver = NotificationCenter.default.addObserver(forName: NSText.didChangeNotification, object: found, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.markLater() }
            }
            selectionObserver = NotificationCenter.default.addObserver(forName: NSTextView.didChangeSelectionNotification, object: found, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.markLater() }
            }
            found.postsFrameChangedNotifications = true
            frameObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: found, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.markLater() }
            }
            found.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
            found.addSubview(band, positioned: .below, relativeTo: nil)
            found.addSubview(hoverButton)
            found.addSubview(caretButton)
            markLater()
            guard let undoManager = found.undoManager else { return }
            for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
                // Queued behind the engine's own binding update for the text
                // before the undo, so the engine compares the undone text with it.
                undoObservers.append(NotificationCenter.default.addObserver(forName: name, object: undoManager, queue: nil) { [weak found] _ in
                    DispatchQueue.main.async {
                        guard let found else { return }
                        NotificationCenter.default.post(name: NSText.didChangeNotification, object: found)
                    }
                })
            }
        }

        /// Marks the lines after the engine has shown the text and styled
        /// it, once for a burst of changes.
        private func markLater() {
            guard !markScheduled else { return }
            markScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                markScheduled = false
                markLines()
            }
        }

        private static let listMarker = try! NSRegularExpression(pattern: #"^[ \t]*(?:[-*+]|\d+[.)])[ \t]+(?:\[[ xX]\][ \t]+)?"#)

        /// A rendering attribute colors a line without a change to the text,
        /// so the Markdown, the undo history and the engine's styling stay
        /// as they are. Each pass sets every line again, because an edit
        /// moves the lines. Writing Tools color the text that they hide with
        /// the same attribute, so no pass runs while they are active.
        private func markLines() {
            guard let textView, let layoutManager = textView.textLayoutManager, let content = layoutManager.textContentManager else { return }
            if #available(macOS 15.0, *), textView.isWritingToolsActive {
                return
            }
            layoutManager.removeRenderingAttribute(.foregroundColor, for: content.documentRange)
            if let marks {
                let string = textView.string as NSString
                string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: .byParagraphs) { line, range, _, _ in
                    guard let line, marks.isLight(line) else { return }
                    // The engine draws the list marker itself from characters that it hides.
                    let marker = Self.listMarker.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length))?.range.length ?? 0
                    guard let start = content.location(content.documentRange.location, offsetBy: range.location + marker),
                          let end = content.location(start, offsetBy: range.length - marker),
                          let textRange = NSTextRange(location: start, end: end)
                    else { return }
                    layoutManager.addRenderingAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, for: textRange)
                }
            }
            Self.redraw(textView)
            let selection = textView.selectedRange()
            if textView.window?.firstResponder === textView, selection.length == 0 {
                caretLine = buttonLine(at: selection.location)
            } else if popover == nil {
                caretLine = nil
            }
            if let hovered, buttonLine(at: hovered.location) != hovered {
                self.hovered = nil
            }
            placeButtons()
        }

        // MARK: - Line buttons

        override func mouseMoved(with event: NSEvent) {
            // The button of an open popover stays where it is.
            guard popover == nil, let textView else { return }
            let line = line(at: textView.convert(event.locationInWindow, from: nil))
            guard line != hovered else { return }
            hovered = line
            placeButtons()
        }

        override func mouseExited(with event: NSEvent) {
            guard popover == nil else { return }
            hovered = nil
            placeButtons()
        }

        /// The line at a point of the text view that gets a button, if any.
        private func line(at point: NSPoint) -> NSRange? {
            guard let textView, let layoutManager = textView.textLayoutManager, let content = layoutManager.textContentManager else { return nil }
            let origin = textView.textContainerOrigin
            guard let fragment = layoutManager.textLayoutFragment(for: CGPoint(x: point.x - origin.x, y: point.y - origin.y)) else { return nil }
            return buttonLine(at: content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location))
        }

        /// The paragraph at `location`, without its line break, when it is
        /// light and has a popover.
        private func buttonLine(at location: Int) -> NSRange? {
            guard let textView, let marks, marks.popover != nil else { return nil }
            let string = textView.string as NSString
            guard location <= string.length else { return nil }
            var start = 0
            var contentsEnd = 0
            string.getParagraphStart(&start, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            let line = NSRange(location: start, length: contentsEnd - start)
            let text = string.substring(with: line)
            guard marks.isLight(text), marks.popover?(text, {}) != nil else { return nil }
            return line
        }

        /// The band behind the line under the pointer, and a button at the
        /// end of that line and of the line that holds the caret.
        private func placeButtons() {
            guard let textView else { return }
            let hoveredRows = hovered.flatMap { rows(of: $0, in: textView) }
            band.isHidden = hoveredRows == nil
            if let hoveredRows {
                let x = max(0, hoveredRows.first.minX - 6)
                let frame = hoveredRows.all
                band.frame = NSRect(x: x, y: frame.minY - 3, width: textView.bounds.width - x, height: frame.height + 6)
            }
            place(hoverButton, after: hoveredRows?.last, in: textView)
            let caretRows = caretLine == hovered ? nil : caretLine.flatMap { rows(of: $0, in: textView) }
            place(caretButton, after: caretRows?.last, in: textView)
            hoverButton.line = hovered
            caretButton.line = caretLine
            hoverButton.setAccessibilityLabel(marks?.popoverTitle)
            caretButton.setAccessibilityLabel(marks?.popoverTitle)
            hoverButton.toolTip = marks?.popoverTitle
            caretButton.toolTip = marks?.popoverTitle
        }

        private func place(_ button: LineButton, after row: NSRect?, in textView: NSTextView) {
            button.isHidden = row == nil
            guard let row else { return }
            let size = LineButton.size
            let x = min(row.maxX + 6, textView.bounds.width - size)
            button.frame = NSRect(x: x, y: row.midY - size / 2, width: size, height: size)
        }

        /// The rows of a line in the text view: the first, the last and all
        /// of them together.
        private func rows(of line: NSRange, in textView: NSTextView) -> (first: NSRect, last: NSRect, all: NSRect)? {
            guard let layoutManager = textView.textLayoutManager, let content = layoutManager.textContentManager,
                  let start = content.location(content.documentRange.location, offsetBy: line.location),
                  let end = content.location(start, offsetBy: line.length),
                  let range = NSTextRange(location: start, end: end)
            else { return nil }
            layoutManager.ensureLayout(for: range)
            let origin = textView.textContainerOrigin
            var frames: [NSRect] = []
            layoutManager.enumerateTextSegments(in: range, type: .standard, options: []) { _, frame, _, _ in
                frames.append(frame.offsetBy(dx: origin.x, dy: origin.y))
                return true
            }
            guard let first = frames.first, let last = frames.last else { return nil }
            return (first, last, frames.dropFirst().reduce(first) { $0.union($1) })
        }

        @objc private func openPopover(_ sender: LineButton) {
            guard let textView, let line = sender.line, let marks else { return }
            let text = (textView.string as NSString).substring(with: line)
            popover?.close()
            let popover = NSPopover()
            guard let content = marks.popover?(text, { [weak popover] in popover?.close() }) else { return }
            let controller = NSHostingController(rootView: content)
            controller.sizingOptions = .preferredContentSize
            popover.behavior = .transient
            popover.contentViewController = controller
            popover.delegate = self
            self.popover = popover
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
        }

        /// A right click on a line with a button adds the popover's item.
        private func menu(_ menu: NSMenu, at selection: NSRange) -> NSMenu {
            guard let line = buttonLine(at: selection.location), let title = marks?.popoverTitle else { return menu }
            let item = NSMenuItem(title: title, action: #selector(openFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = NSValue(range: line)
            menu.insertItem(item, at: 0)
            menu.insertItem(.separator(), at: 1)
            return menu
        }

        @objc private func openFromMenu(_ sender: NSMenuItem) {
            guard let line = (sender.representedObject as? NSValue)?.rangeValue else { return }
            caretLine = line
            placeButtons()
            openPopover(caretButton)
        }

        /// TextKit 2 draws the lines in views of their own, and a change of a
        /// rendering attribute redraws only the text view.
        private static func redraw(_ view: NSView) {
            view.needsDisplay = true
            view.subviews.forEach(redraw)
        }

        /// The band and the buttons of the lines go with the text view.
        func dismantle() {
            popover?.close()
            band.removeFromSuperview()
            hoverButton.removeFromSuperview()
            caretButton.removeFromSuperview()
        }

        private static func firstTextView(in view: NSView) -> NSTextView? {
            if let textView = view as? NSTextView {
                return textView
            }
            for subview in view.subviews {
                if let found = firstTextView(in: subview) {
                    return found
                }
            }
            return nil
        }
    }

    struct EditorView: View {
        @Bindable var model: Model

        var body: some View {
            NativeTextViewWrapper(
                text: Binding(get: { model.text }, set: model.typed),
                configuration: MarkdownTextEditor.configuration,
                fontSize: MarkdownTextEditor.bodyFont.pointSize,
                documentId: model.documentID,
                isEditable: model.isEditable,
                isFocused: $model.isFocused,
                onBuildContextMenu: { menu, selection in model.buildMenu(menu, selection) }
            )
        }
    }

    static let bodyFont = NSFont.preferredFont(forTextStyle: .body)

    static var configuration: MarkdownEditorConfiguration {
        var configuration = MarkdownEditorConfiguration.default
        configuration.headings = HeadingStyle(
            fontMultipliers: [1.3, 1, 1, 1, 1, 1],
            topSpacingEm: [0.6, 0.6, 0.5, 0.5, 0.5, 0.5]
        )
        configuration.lists = ListStyle(autoClosePairsEnabled: false, indentPerLevel: 12, extraLineHeight: 0)
        configuration.paragraph = ParagraphStyle(spacingFactor: 0.5, lineHeightExtraSpacing: 0)
        configuration.textInsets = TextInsets(horizontal: 0, vertical: 4)
        configuration.overscroll = OverscrollPolicy(percent: 0, maxPoints: 0, minPoints: 0)
        configuration.theme = MarkdownEditorTheme(headingMarker: .tertiaryLabelColor)
        return configuration
    }
}

/// Marks on the lines of a Markdown editor. The Markdown does not change.
struct MarkdownLineMarks {
    /// The line, as Markdown, shows lighter.
    var isLight: (String) -> Bool
    /// The name of a line's button: its help, its accessibility label and
    /// its item in the line's context menu.
    var popoverTitle = ""
    /// The popover of a light line's button, which `close` closes; nil
    /// gives the line no button.
    var popover: ((_ line: String, _ close: @escaping () -> Void) -> AnyView?)?
}

extension MarkdownTextEditor.Host: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
        guard (notification.object as? NSPopover) === popover else { return }
        popover = nil
        markLater()
    }
}

/// The band behind the line under the pointer.
private final class LineBand: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
    }

    override var wantsUpdateLayer: Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

/// The button at the end of a line.
private final class LineButton: NSButton {
    static let size: CGFloat = 18
    var line: NSRange?

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.size, height: Self.size))
        image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        imagePosition = .imageOnly
        isBordered = false
        contentTintColor = .white
        wantsLayer = true
        layer?.cornerRadius = 4
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// A layer color does not follow the appearance by itself.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        viewDidChangeEffectiveAppearance()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }
}
