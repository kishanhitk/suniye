import UIKit

/// The keyboard's input view: it plays the system key click when the user has
/// keyboard clicks on.
final class KeyboardInputView: UIInputView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}

/// The bar, the keys, and the layer for key pop-ups above both. The emoji search takes the bar's
/// place, and the emoji panel, the clipboard panel and the number pad cover the bar and the keys.
/// The height editor takes the bar's place and covers the keys.
final class KeyboardView: UIView {
    let bar = SuggestionBar()
    let dictationBar = DictationBar()
    let keys = KeysView()
    let preview = DictationPreviewView()
    private let overlay = UIView()
    private var emoji: EmojiPanel?
    private var clipboard: ClipboardPanel?
    private var search: EmojiSearchView?
    private var numberPad: NumberPadView?
    private var heightEditor: KeyboardHeightEditor?
    var metrics = KeyboardMetrics.initial {
        didSet {
            guard metrics != oldValue else { return }
            // Before the next layout, because VoiceOver reads the editor's value right after a step.
            heightEditor?.metrics = metrics
            setNeedsLayout()
        }
    }
    /// Set when the user presses a key, and cleared when the keyboard appears.
    var hasPressedKey = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        // iOS gives a keyboard extension no touches where its views draw nothing, such as the
        // gaps between keys. An invisible fill makes every point of the keyboard take touches.
        backgroundColor = UIColor(white: 0, alpha: 0.001)
        overlay.isUserInteractionEnabled = false
        keys.overlay = overlay
        addSubview(bar)
        addSubview(dictationBar)
        addSubview(keys)
        preview.alpha = 0
        preview.isUserInteractionEnabled = false
        preview.accessibilityElementsHidden = true
        addSubview(preview)
        addSubview(overlay)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The height for the keys, the emoji panel or the emoji search. The number pad has its own.
    /// The height editor holds the keyboard at its largest height, so that iOS resizes nothing
    /// during a drag.
    var height: CGFloat {
        guard heightEditor != nil else { return contentHeight }
        var largest = metrics
        largest.heightSetting = KeyboardMetrics.heightSettings.upperBound
        return largest.height
    }

    private var contentHeight: CGFloat {
        if search != nil { return metrics.height + metrics.searchBand }
        if emoji != nil { return metrics.height + metrics.emojiFieldBand }
        return metrics.height
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The keys sit at the bottom. The view is taller than they need under the height editor,
        // and until iOS takes a smaller height.
        let keyboardTop = max(bounds.height - contentHeight, 0)
        let top = keyboardTop + (search == nil ? 0 : metrics.searchBand)
        bar.frame = CGRect(x: 0, y: keyboardTop, width: bounds.width - DictationBar.keyWidth, height: metrics.barHeight)
        dictationBar.frame = CGRect(x: 0, y: keyboardTop, width: bounds.width, height: metrics.barHeight)
        keys.frame = CGRect(x: 0, y: top + metrics.barHeight, width: bounds.width, height: bounds.height - top - metrics.barHeight)
        // The keys put their edges on screen pixels, which depends on where they are.
        keys.setNeedsLayout()
        preview.frame = keys.frame
        preview.metrics = metrics
        overlay.frame = bounds
        search?.frame = CGRect(x: 0, y: keyboardTop, width: bounds.width, height: EmojiSearchView.height)
        emoji?.fieldBand = metrics.emojiFieldBand
        emoji?.numberRow = metrics.numberRow
        emoji?.scale = metrics.scale
        emoji?.frame = bounds
        clipboard?.frame = bounds
        numberPad?.frame = bounds
        heightEditor?.frame = bounds
    }

    /// After the first key press, a touch that the words would get below their text goes to the
    /// top row, so a high tap still types. VoiceOver keeps the words whole.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        guard hasPressedKey, !UIAccessibility.isVoiceOverRunning, hit?.isDescendant(of: bar) == true,
              point.y > bar.frame.minY + bar.wordsBottom else { return hit }
        return keys
    }

    /// Shows the emoji panel in place of the bar and the keys.
    func showEmoji(_ panel: EmojiPanel) {
        hideClipboard()
        panel.panelWillShow()
        emoji = panel
        panel.fieldBand = metrics.emojiFieldBand
        panel.numberRow = metrics.numberRow
        panel.scale = metrics.scale
        panel.frame = bounds
        insertSubview(panel, belowSubview: overlay)
        updateKeysVisibility()
    }

    func hideEmoji() {
        emoji?.panelWillHide()
        emoji?.removeFromSuperview()
        emoji = nil
        updateKeysVisibility()
    }

    var showsClipboard: Bool { clipboard != nil }

    /// Shows the clipboard history in place of the bar and the keys.
    func showClipboard(_ panel: ClipboardPanel) {
        hideEmoji()
        clipboard = panel
        panel.frame = bounds
        insertSubview(panel, belowSubview: overlay)
        updateKeysVisibility()
    }

    func hideClipboard() {
        clipboard?.endActions()
        clipboard?.removeFromSuperview()
        clipboard = nil
        updateKeysVisibility()
    }

    /// Shows the emoji search in place of the bar, above the keys, which type into it. It goes in
    /// front of the keys view, which reaches under the bottom edge of its row of results.
    func showSearch(_ view: EmojiSearchView) {
        hideEmoji()
        search = view
        insertSubview(view, aboveSubview: keys)
        updateKeysVisibility()
        setNeedsLayout()
    }

    func hideSearch() {
        search?.removeFromSuperview()
        search = nil
        updateKeysVisibility()
        setNeedsLayout()
    }

    /// Shows the number pad in place of the bar and the keys, for number-pad and decimal-pad fields.
    func showNumberPad(_ pad: NumberPadView) {
        guard numberPad == nil else { return }
        hideEmoji()
        hideClipboard()
        numberPad = pad
        pad.frame = bounds
        insertSubview(pad, belowSubview: overlay)
        updateKeysVisibility()
    }

    func hideNumberPad() {
        guard let numberPad else { return }
        numberPad.cancelPresses()
        numberPad.removeFromSuperview()
        self.numberPad = nil
        updateKeysVisibility()
    }

    var showsHeightEditor: Bool { heightEditor != nil }

    /// Shows the height editor over the keys and the bar. The emoji search must end first.
    func showHeightEditor(_ editor: KeyboardHeightEditor) {
        guard heightEditor == nil else { return }
        hideEmoji()
        hideClipboard()
        heightEditor = editor
        editor.metrics = metrics
        editor.frame = bounds
        insertSubview(editor, belowSubview: overlay)
        updateKeysVisibility()
    }

    func hideHeightEditor() {
        heightEditor?.removeFromSuperview()
        heightEditor = nil
        updateKeysVisibility()
    }

    private func updateKeysVisibility() {
        let covered = emoji != nil || clipboard != nil || numberPad != nil
        let barCovered = covered || search != nil || heightEditor != nil
        bar.isHidden = barCovered
        dictationBar.isHidden = barCovered
        keys.isHidden = covered
    }

    /// The words give way to dictation: the pill, Undo or a message.
    func showWords(_ shown: Bool) {
        let alpha: CGFloat = shown ? 1 : 0
        guard bar.alpha != alpha else { return }
        bar.isUserInteractionEnabled = shown
        DictationMotion.ease(duration: 0.18) { self.bar.alpha = alpha }.startAnimation()
    }

    /// While a dictation is busy, its preview takes the place of the keys. The side that goes
    /// fades out in half the time that the other side takes to fade in, so that the two
    /// overlap less.
    func showPreview(_ shown: Bool, duration: TimeInterval) {
        guard preview.alpha != (shown ? 1 : 0) else { return }
        preview.isUserInteractionEnabled = shown
        preview.accessibilityElementsHidden = !shown
        keys.accessibilityElementsHidden = shown
        if shown { preview.didAppear() }
        let (going, coming): (UIView, UIView) = shown ? (keys, preview) : (preview, keys)
        DictationMotion.ease(duration: duration / 2) { going.alpha = 0 }.startAnimation()
        DictationMotion.ease(duration: duration) { coming.alpha = 1 }.startAnimation()
        UIAccessibility.post(notification: .layoutChanged, argument: nil)
    }

    /// Ends held keys and the delete repeat. The keyboard can leave the screen while a finger is down.
    func cancelTouches() {
        keys.cancelPresses()
        emoji?.stopDelete()
        numberPad?.cancelPresses()
    }
}
