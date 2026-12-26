import AppKit
import SwiftUI

/// Marks on the lines of a Markdown editor. The Markdown does not change.
struct MarkdownLineMarks {
    /// The line, as Markdown, shows lighter.
    var isLight: (String) -> Bool
    /// The name of a line's button: its help, its accessibility label and
    /// its item in the line's context menu.
    var popoverTitle = ""
    /// A light line gets a button. Asked at each move of the pointer or the
    /// caret, so it must be quick.
    var hasPopover: (String) -> Bool = { _ in false }
    /// The popover of a line's button, which `close` closes.
    var popover: (_ line: String, _ close: @escaping () -> Void) -> AnyView = { _, _ in AnyView(EmptyView()) }
    /// The control at the right end of a line, light or not. Asked at each
    /// pass and each move of the pointer, so it must be quick.
    var accessory: (String) -> MarkdownLineAccessory? = { _ in nil }
}

enum MarkdownLineAccessory {
    /// Shows while the pointer is on the line or the line holds the caret,
    /// and as an item in the line's context menu.
    case button(String, action: () -> Void)
    /// Shows where the line's last row leaves room for it.
    case label(String)
}

/// Applies `MarkdownLineMarks` to the text view of a `MarkdownTextEditor`.
/// A light line with a popover gets a button at its end while the pointer is
/// on it and while it holds the caret, and an item in its context menu.
@MainActor
final class MarkdownLineMarker: NSResponder, NSPopoverDelegate {
    var marks: MarkdownLineMarks? {
        didSet { markLater() }
    }

    private weak var textView: NSTextView?
    private var trackingArea: NSTrackingArea?
    private var observers: [NSObjectProtocol] = []
    private var markScheduled = false
    /// The last pass colored lines, so a pass with no marks has work to do.
    private var colored = false
    /// The line under the pointer that has a button, and its band.
    private var hovered: NSRange?
    private let band = LineBand()
    private let hoverButton = LineButton()
    /// The button of the line that holds the caret, or that a right click
    /// chose.
    private let caretButton = LineButton()
    private var caretLine: NSRange?
    private var popover: NSPopover?
    private let accessoryButton = NSButton(title: "", target: nil, action: nil)
    /// The line of `accessoryButton`.
    private var accessoryLine: NSRange?
    /// The lines with a label, from the last pass, and the label views.
    private var labelLines: [(line: NSRange, text: String)] = []
    private var labels: [NSTextField] = []

    override init() {
        super.init()
        for button in [hoverButton, caretButton] {
            button.target = self
            button.action = #selector(openPopover(_:))
        }
        accessoryButton.bezelStyle = .push
        accessoryButton.target = self
        accessoryButton.action = #selector(runAccessory)
        accessoryButton.isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    /// Follows the edits, the caret, the size and the pointer of `textView`.
    func attach(to textView: NSTextView) {
        self.textView = textView
        textView.postsFrameChangedNotifications = true
        for name in [NSText.didChangeNotification, NSTextView.didChangeSelectionNotification, NSView.frameDidChangeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: textView, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.markLater() }
            })
        }
        let trackingArea = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        textView.addTrackingArea(trackingArea)
        self.trackingArea = trackingArea
        textView.addSubview(band, positioned: .below, relativeTo: nil)
        textView.addSubview(hoverButton)
        textView.addSubview(caretButton)
        textView.addSubview(accessoryButton)
        markLater()
    }

    /// The band and the buttons go with the text view.
    func detach() {
        popover?.close()
        if let trackingArea {
            textView?.removeTrackingArea(trackingArea)
        }
        band.removeFromSuperview()
        hoverButton.removeFromSuperview()
        caretButton.removeFromSuperview()
        accessoryButton.removeFromSuperview()
        labels.forEach { $0.removeFromSuperview() }
        labels = []
    }

    /// A right click on a line with a button adds an item for each.
    func menu(_ menu: NSMenu, at selection: NSRange) -> NSMenu {
        guard let line = markedLine(at: selection.location), let marks else { return menu }
        var items: [NSMenuItem] = []
        if hasPopover(line) {
            let item = NSMenuItem(title: marks.popoverTitle, action: #selector(openFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = NSValue(range: line)
            items.append(item)
        }
        if case let .button(title, _) = accessory(of: line) {
            let item = NSMenuItem(title: title, action: #selector(runAccessoryFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = NSValue(range: line)
            items.append(item)
        }
        guard !items.isEmpty else { return menu }
        for (index, item) in (items + [.separator()]).enumerated() {
            menu.insertItem(item, at: index)
        }
        return menu
    }

    /// Marks the lines after the engine has shown the text and styled it,
    /// once for a burst of changes.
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

    /// A rendering attribute colors a line without a change to the text, so
    /// the Markdown, the undo history and the engine's styling stay as they
    /// are. Each pass sets every line again, because an edit moves the lines.
    /// Writing Tools color the text that they hide with the same attribute,
    /// so no pass runs while they are active.
    private func markLines() {
        guard marks != nil || colored,
              let textView, let layoutManager = textView.textLayoutManager, let content = layoutManager.textContentManager
        else { return }
        if #available(macOS 15.0, *), textView.isWritingToolsActive {
            return
        }
        layoutManager.removeRenderingAttribute(.foregroundColor, for: content.documentRange)
        colored = marks != nil
        labelLines = []
        if let marks {
            let string = textView.string as NSString
            string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: .byParagraphs) { line, range, _, _ in
                guard let line else { return }
                if case let .label(text) = marks.accessory(line) {
                    self.labelLines.append((range, text))
                }
                guard marks.isLight(line) else { return }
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
            caretLine = markedLine(at: selection.location)
        } else if popover == nil {
            caretLine = nil
        }
        if let hovered, markedLine(at: hovered.location) != hovered {
            self.hovered = nil
        }
        placeButtons()
    }

    /// TextKit 2 draws the lines in views of their own, and a change of a
    /// rendering attribute redraws only the text view.
    private static func redraw(_ view: NSView) {
        view.needsDisplay = true
        view.subviews.forEach(redraw)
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
        return markedLine(at: content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location))
    }

    /// The paragraph at `location`, without its line break, when it has a
    /// popover button or an accessory button.
    private func markedLine(at location: Int) -> NSRange? {
        guard let textView else { return nil }
        let string = textView.string as NSString
        guard location <= string.length else { return nil }
        var start = 0
        var contentsEnd = 0
        string.getParagraphStart(&start, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
        let line = NSRange(location: start, length: contentsEnd - start)
        guard hasPopover(line) || hasAccessoryButton(line) else { return nil }
        return line
    }

    /// The line's text; nil when the line is from the text before the last
    /// change and runs past its end.
    private func text(of line: NSRange) -> String? {
        guard let string = textView?.string as NSString?, NSMaxRange(line) <= string.length else { return nil }
        return string.substring(with: line)
    }

    private func hasPopover(_ line: NSRange) -> Bool {
        guard let marks, let text = text(of: line) else { return false }
        return marks.isLight(text) && marks.hasPopover(text)
    }

    private func accessory(of line: NSRange) -> MarkdownLineAccessory? {
        text(of: line).flatMap { marks?.accessory($0) }
    }

    private func hasAccessoryButton(_ line: NSRange) -> Bool {
        if case .button = accessory(of: line) {
            return true
        }
        return false
    }

    /// The band behind the line under the pointer, and a button at the end
    /// of that line and of the line that holds the caret.
    private func placeButtons() {
        guard let textView else { return }
        let hoveredRows = hovered.flatMap { rows(of: $0, in: textView) }
        band.isHidden = hoveredRows == nil
        if let hoveredRows {
            let x = max(0, hoveredRows.first.minX - 6)
            let frame = hoveredRows.all
            band.frame = NSRect(x: x, y: frame.minY - 3, width: textView.bounds.width - x, height: frame.height + 6)
        }
        let popoverHovered = hovered.flatMap { hasPopover($0) ? $0 : nil }
        let popoverCaret = caretLine.flatMap { $0 != hovered && hasPopover($0) ? $0 : nil }
        place(hoverButton, after: popoverHovered.flatMap { rows(of: $0, in: textView) }?.last, in: textView)
        place(caretButton, after: popoverCaret.flatMap { rows(of: $0, in: textView) }?.last, in: textView)
        hoverButton.line = popoverHovered
        caretButton.line = popoverCaret
        for button in [hoverButton, caretButton] {
            button.setAccessibilityLabel(marks?.popoverTitle)
            button.toolTip = marks?.popoverTitle
        }
        placeAccessories(in: textView)
    }

    /// The accessory button goes on the line under the pointer, else on the
    /// line that holds the caret. A button or a label shows only where it
    /// covers no text and no popover button; the context menu keeps the
    /// button's action.
    private func placeAccessories(in textView: NSTextView) {
        accessoryLine = [hovered, caretLine].compactMap { $0 }.first(where: hasAccessoryButton)
        accessoryButton.isHidden = true
        if let accessoryLine, case let .button(title, _) = accessory(of: accessoryLine), let row = rows(of: accessoryLine, in: textView)?.last {
            accessoryButton.title = title
            accessoryButton.sizeToFit()
            if let x = accessoryX(width: accessoryButton.frame.width, after: row, of: accessoryLine, in: textView) {
                accessoryButton.frame.origin = NSPoint(x: x, y: row.midY - accessoryButton.frame.height / 2)
                accessoryButton.isHidden = false
            }
        }
        while labels.count < labelLines.count {
            let label = NSTextField(labelWithString: "")
            label.font = .preferredFont(forTextStyle: .callout)
            label.textColor = .secondaryLabelColor
            textView.addSubview(label)
            labels.append(label)
        }
        for (index, label) in labels.enumerated() {
            guard index < labelLines.count, let row = rows(of: labelLines[index].line, in: textView)?.last else {
                label.isHidden = true
                continue
            }
            label.stringValue = labelLines[index].text
            label.sizeToFit()
            let x = accessoryX(width: label.frame.width, after: row, of: labelLines[index].line, in: textView)
            label.frame.origin = NSPoint(x: x ?? 0, y: row.midY - label.frame.height / 2)
            label.isHidden = x == nil
        }
    }

    /// The x of a control at the right end of the line's last row; nil when
    /// it would cover the row's text or the line's popover button.
    private func accessoryX(width: CGFloat, after row: NSRect, of line: NSRange, in textView: NSTextView) -> CGFloat? {
        let x = textView.bounds.width - Self.accessoryInset - width
        let end = hasPopover(line) ? row.maxX + 6 + LineButton.size : row.maxX
        return end + Self.accessoryInset <= x ? x : nil
    }

    private static let accessoryInset: CGFloat = 8

    private func place(_ button: LineButton, after row: NSRect?, in textView: NSTextView) {
        button.isHidden = row == nil
        guard let row else { return }
        let size = LineButton.size
        let x = min(row.maxX + 6, textView.bounds.width - size)
        button.frame = NSRect(x: x, y: row.midY - size / 2, width: size, height: size)
    }

    /// The rows of a line in the text view: the first, the last and all of
    /// them together.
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

    /// A button's line can be from the text before the last change, until
    /// the next pass places the buttons again.
    @objc private func openPopover(_ sender: LineButton) {
        guard let textView, let line = sender.line, let marks else { return }
        let string = textView.string as NSString
        guard NSMaxRange(line) <= string.length else { return }
        popover?.close()
        let popover = NSPopover()
        let controller = NSHostingController(rootView: marks.popover(string.substring(with: line)) { [weak popover] in popover?.close() })
        controller.sizingOptions = .preferredContentSize
        popover.behavior = .transient
        popover.contentViewController = controller
        popover.delegate = self
        self.popover = popover
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
    }

    /// The action of the line as it is now: a line from the text before the
    /// last change can have another accessory.
    @objc private func runAccessory() {
        guard let accessoryLine, case let .button(_, action) = accessory(of: accessoryLine) else { return }
        action()
    }

    @objc private func runAccessoryFromMenu(_ sender: NSMenuItem) {
        guard let line = (sender.representedObject as? NSValue)?.rangeValue, case let .button(_, action) = accessory(of: line) else { return }
        action()
    }

    @objc private func openFromMenu(_ sender: NSMenuItem) {
        guard let line = (sender.representedObject as? NSValue)?.rangeValue else { return }
        caretLine = line
        placeButtons()
        openPopover(hoverButton.line == line ? hoverButton : caretButton)
    }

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
