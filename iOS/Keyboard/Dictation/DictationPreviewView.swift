import UIKit

/// The live text of a dictation, in place of the keys. Settled words have the text color, and
/// words that can still change have the muted color. The newest line stays in view, and older
/// lines go up under a fade at the top. A tap finishes the dictation.
final class DictationPreviewView: UIView, UIGestureRecognizerDelegate {
    /// Returns false when the dictation no longer listens.
    var onFinish: (() -> Bool)?
    /// The busy dictation. It sets the text of an empty preview, and what a tap does.
    var state = DictationState.listening {
        didSet {
            guard state != oldValue else { return }
            render()
        }
    }

    var metrics = KeyboardMetrics.initial {
        didSet {
            guard metrics != oldValue else { return }
            if metrics.landscape != oldValue.landscape { render() }
            setNeedsLayout()
        }
    }

    private let text = PreviewText()
    private let fade = CAGradientLayer()
    private var preview = DictationPreview()
    private var shownAt: CFTimeInterval = 0
    private var move: UIViewPropertyAnimator?
    /// A result came since the last layout, so the next layout moves the text instead of placing it.
    private var movesText = false
    /// Lines that go up fade out in this band. The first line starts under it.
    private static let fadeHeight: CGFloat = 18
    /// A finger that was on its way to a key when the preview came must not finish the dictation.
    private static let tapDelay: CFTimeInterval = 0.4
    private static let muted = KeyboardTheme.dynamic(light: UIColor(white: 0, alpha: 0.42), dark: UIColor(white: 1, alpha: 0.45))

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        addSubview(text)
        fade.colors = [UIColor.clear.cgColor, UIColor.black.cgColor]
        layer.mask = fade
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        let tap = UITapGestureRecognizer(target: self, action: #selector(finish))
        tap.delegate = self
        addGestureRecognizer(tap)
        render()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ next: DictationPreview) {
        guard next != preview else { return }
        preview = next
        render()
        movesText = alpha > 0 && !UIAccessibility.isReduceMotionEnabled
        setNeedsLayout()
    }

    /// The preview just took the place of the keys.
    func didAppear() {
        shownAt = CACurrentMediaTime()
    }

    /// UIKit asks when the finger lands, so the delay counts from the touch-down, not the lift.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        CACurrentMediaTime() - shownAt >= Self.tapDelay
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = bounds
        fade.endPoint = CGPoint(x: 0.5, y: Self.fadeHeight / max(bounds.height, 1))
        CATransaction.commit()
        place(animated: movesText)
        movesText = false
    }

    override func accessibilityActivate() -> Bool {
        onFinish?() ?? false
    }

    @objc private func finish() {
        _ = onFinish?()
    }

    private func render() {
        let size: CGFloat = metrics.landscape ? 19 : 22
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = (size * 1.2).rounded()
        paragraph.maximumLineHeight = paragraph.minimumLineHeight
        let string = NSMutableAttributedString()
        if preview.isEmpty {
            string.append(NSAttributedString(string: placeholder, attributes: [.foregroundColor: Self.muted]))
        } else {
            string.append(NSAttributedString(string: preview.settled, attributes: [.foregroundColor: KeyboardTheme.ink]))
            let gap = preview.settled.isEmpty || preview.tentative.isEmpty ? "" : " "
            string.append(NSAttributedString(string: gap + preview.tentative, attributes: [.foregroundColor: Self.muted]))
        }
        string.addAttributes([.font: UIFont.systemFont(ofSize: size), .paragraphStyle: paragraph], range: NSRange(location: 0, length: string.length))
        text.set(string)
        accessibilityLabel = string.string
        accessibilityHint = hint
    }

    private var placeholder: String {
        switch state {
        case .transcribing: String(localized: "Transcribing…")
        case .formatting: String(localized: "Formatting…")
        case .ready, .listening, .inserted, .message, .offer, .remote, .waiting: String(localized: "Listening…")
        }
    }

    /// What a tap does: `DictationController.finish()`.
    private var hint: String? {
        switch state {
        case .listening: String(localized: "Finishes the dictation.")
        case .formatting: String(localized: "Inserts the text without Magic Format.")
        case .ready, .transcribing, .inserted, .message, .offer, .remote, .waiting: nil
        }
    }

    /// The text starts at the left edge of the keys. While it fits, it starts under the fade band.
    /// After that the newest line stays at the bottom. The drawn lines take their new size at
    /// once, so that the text does not stretch, and only their position moves. A move starts
    /// where the text shows on screen, so a result that comes during a move cuts no line in view.
    /// Only `layoutSubviews` calls it: the presentation layer gives the frame from the start of the
    /// transaction, so a second call in the same transaction would start the move from a wrong place.
    private func place(animated: Bool) {
        let width = max(bounds.width - 2 * metrics.side, 0)
        let height = text.layOut(width: width)
        let room = bounds.height - Self.fadeHeight - metrics.bottomInset
        let next = Self.fadeHeight + min(0, room - height)
        let shown = (text.layer.presentation()?.frame.minY ?? text.frame.minY) - text.top
        move?.stopAnimation(true)
        let from = animated ? shown : next
        text.drawLines(endingBelow: -max(from, next))
        UIView.performWithoutAnimation {
            text.frame = CGRect(x: metrics.side, y: from + text.top, width: width, height: height - text.top)
        }
        guard from != next else { return }
        let y = next + text.top
        move = DictationMotion.easeOut(duration: 0.2) { self.text.frame.origin.y = y }
        move?.startAnimation()
    }
}

/// Lays out a whole text but draws only its lines from a given one on, so that its drawing does
/// not grow with the text.
private final class PreviewText: UIView {
    private let storage = NSTextStorage()
    private let layout = NSLayoutManager()
    private let container = NSTextContainer()
    private var firstGlyph = 0
    /// The top of the first drawn line, in the coordinates of the whole text.
    private(set) var top: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        isUserInteractionEnabled = false
        contentMode = .redraw
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func set(_ string: NSAttributedString) {
        storage.setAttributedString(string)
    }

    /// The height of the whole text at this width.
    func layOut(width: CGFloat) -> CGFloat {
        guard width > 0 else { return 0 }
        if container.size.width != width {
            container.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        }
        layout.ensureLayout(for: container)
        return layout.usedRect(for: container).height
    }

    /// Draws the lines that end below `y`, in the coordinates of the whole text.
    func drawLines(endingBelow y: CGFloat) {
        firstGlyph = 0
        top = 0
        if layout.numberOfGlyphs > 0 {
            var line = NSRange()
            let glyph = layout.glyphIndex(for: CGPoint(x: 0, y: max(y, 0)), in: container)
            top = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line).minY
            firstGlyph = line.location
        }
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        let glyphs = NSRange(location: firstGlyph, length: layout.numberOfGlyphs - firstGlyph)
        layout.drawGlyphs(forGlyphRange: glyphs, at: CGPoint(x: 0, y: -top))
    }
}
