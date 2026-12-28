import AppKit

/// A text view of the meeting page. A text view that leaves its window
/// during an edit does not end the edit, so this one ends it first: the page
/// would otherwise drop what the user typed.
class MeetingTextView: NSTextView {
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, window?.firstResponder === self {
            window?.makeFirstResponder(nil)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    /// AppKit starts a blinking cursor of no size when the text or the
    /// selection of a text view without the focus changes, and it blinks
    /// until the view gets the focus. The window names the view as its first
    /// responder during the focus change in both directions.
    override func updateInsertionPointStateAndRestartTimer(_ restartFlag: Bool) {
        guard window?.firstResponder === self else { return }
        super.updateInsertionPointStateAndRestartTimer(restartFlag)
    }

    /// `textView` in a scroll view that grows down with its text, as
    /// `NSTextView.scrollableTextView()` builds it.
    static func scrollable(_ textView: MeetingTextView) -> NSScrollView {
        let scrollView = FindBarScrollView()
        scrollView.hasVerticalScroller = true
        let size = scrollView.contentSize
        textView.frame = NSRect(origin: .zero, size: size)
        textView.minSize = NSSize(width: 0, height: size.height)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: size.width, height: CGFloat.greatestFiniteMagnitude)
        scrollView.documentView = textView
        return scrollView
    }
}

/// When its find bar closes, AppKit gives the focus to the next view of the
/// window's key view loop, such as the meeting title above the text. The
/// focus goes back to the text view when the find bar opened from it.
private final class FindBarScrollView: NSScrollView {
    private var findOpenedFromText = false

    override var isFindBarVisible: Bool {
        willSet {
            if newValue, !isFindBarVisible {
                findOpenedFromText = window?.firstResponder === documentView
            }
        }
        didSet {
            guard oldValue, !isFindBarVisible, findOpenedFromText, let documentView else { return }
            findOpenedFromText = false
            window?.makeFirstResponder(documentView)
        }
    }
}
