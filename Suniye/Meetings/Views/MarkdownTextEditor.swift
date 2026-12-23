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
    /// Marks words that the spelling and grammar check does not know. Read
    /// once, when the editor opens.
    var checksSpelling = true
    var marks: MarkdownLineMarks?
    var edited: Edited = { _, _, _ in }

    func makeNSView(context: Context) -> Host {
        let model = Model(markdown: markdown, documentID: documentID, checksSpelling: checksSpelling)
        model.isEditable = isEditable
        return Host(model: model, focusesOnOpen: focusesOnOpen)
    }

    static func dismantleNSView(_ host: Host, coordinator: ()) {
        host.lineMarker.detach()
    }

    func updateNSView(_ host: Host, context: Context) {
        host.model.edited = edited
        host.model.isEditable = isEditable
        // The engine skips its own update while Writing Tools run.
        host.editorTextView?.isEditable = isEditable
        host.model.documentID = documentID
        host.model.load(markdown)
        host.lineMarker.marks = marks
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
        let checksSpelling: Bool
        @ObservationIgnored var edited: Edited = { _, _, _ in }
        /// The Markdown that the page gave last; an edit that comes back from
        /// the page is no new text.
        @ObservationIgnored private var source: String
        /// The user changed the text since the edit began.
        @ObservationIgnored private var changed = false

        init(markdown: String, documentID: String, checksSpelling: Bool) {
            text = markdown
            source = markdown
            self.documentID = documentID
            self.checksSpelling = checksSpelling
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
        let lineMarker = MarkdownLineMarker()
        private var focusesOnOpen: Bool
        private let hosting: NSHostingView<EditorView>
        private weak var textView: NSTextView?
        private var undoObservers: [NSObjectProtocol] = []
        private var heightObservation: NSKeyValueObservation?

        init(model: Model, focusesOnOpen: Bool = false) {
            self.model = model
            self.focusesOnOpen = focusesOnOpen
            hosting = NSHostingView(rootView: EditorView(model: model))
            super.init(frame: .zero)
            model.buildMenu = { [lineMarker] menu, selection in lineMarker.menu(menu, at: selection) }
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
            lineMarker.attach(to: found)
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
                configuration: MarkdownTextEditor.configuration(checksSpelling: model.checksSpelling),
                fontSize: MarkdownTextEditor.bodyFont.pointSize,
                documentId: model.documentID,
                isEditable: model.isEditable,
                isFocused: $model.isFocused,
                onBuildContextMenu: { menu, selection in model.buildMenu(menu, selection) }
            )
        }
    }

    static let bodyFont = NSFont.preferredFont(forTextStyle: .body)

    static func configuration(checksSpelling: Bool) -> MarkdownEditorConfiguration {
        var configuration = MarkdownEditorConfiguration.default
        configuration.spellChecking.continuousSpellChecking = checksSpelling
        configuration.spellChecking.grammarChecking = checksSpelling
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
