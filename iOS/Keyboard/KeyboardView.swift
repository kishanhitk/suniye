import UIKit

/// The keyboard's input view: it plays the system key click when the user has
/// keyboard clicks on.
final class KeyboardInputView: UIInputView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}

/// The bar, the keys, and the layer for key pop-ups above both.
final class KeyboardView: UIView {
    let bar = SuggestionBar()
    let keys = KeysView()
    private let overlay = UIView()
    private(set) var emoji: EmojiPanel?
    var metrics = KeyboardMetrics.initial {
        didSet { if metrics != oldValue { setNeedsLayout() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        overlay.isUserInteractionEnabled = false
        keys.overlay = overlay
        addSubview(bar)
        addSubview(keys)
        addSubview(overlay)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        bar.frame = CGRect(x: 0, y: 0, width: bounds.width, height: metrics.barHeight)
        keys.frame = CGRect(x: 0, y: metrics.barHeight, width: bounds.width, height: bounds.height - metrics.barHeight)
        overlay.frame = bounds
        emoji?.frame = bounds
    }

    /// Shows the emoji panel in place of the bar and the keys.
    func showEmoji(_ panel: EmojiPanel) {
        emoji = panel
        panel.frame = bounds
        insertSubview(panel, belowSubview: overlay)
        bar.isHidden = true
        keys.isHidden = true
    }

    func hideEmoji() {
        emoji?.panelWillHide()
        emoji?.removeFromSuperview()
        emoji = nil
        bar.isHidden = false
        keys.isHidden = false
    }

    /// Ends held keys and the delete repeat. The keyboard can leave the screen while a finger is down.
    func cancelTouches() {
        keys.cancelPresses()
        emoji?.stopDelete()
    }
}
