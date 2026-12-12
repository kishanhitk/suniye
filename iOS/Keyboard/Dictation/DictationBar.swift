import UIKit

/// The curves of the dictation motion.
enum DictationMotion {
    static func easeOut(duration: TimeInterval, animations: @escaping () -> Void) -> UIViewPropertyAnimator {
        UIViewPropertyAnimator(duration: duration, controlPoint1: CGPoint(x: 0.23, y: 1), controlPoint2: CGPoint(x: 0.32, y: 1), animations: animations)
    }

    /// The CSS `ease` curve.
    static func ease(duration: TimeInterval, animations: @escaping () -> Void) -> UIViewPropertyAnimator {
        UIViewPropertyAnimator(duration: duration, controlPoint1: CGPoint(x: 0.25, y: 0.1), controlPoint2: CGPoint(x: 0.25, y: 1), animations: animations)
    }

    /// The pill opens in 300 ms. It closes in 160 ms on the way back to ready, and in 200 ms when
    /// a text or a message comes. With Reduce Motion every change takes 180 ms.
    static func pillDuration(to state: DictationState, reduceMotion: Bool) -> TimeInterval {
        if reduceMotion { return 0.18 }
        return switch state {
        case .listening, .transcribing: 0.3
        case .ready: 0.16
        case .inserted, .message: 0.2
        }
    }
}

/// The dictation part of the bar: the Suniye key at the right end, and the pill, Undo or a
/// message in the place of the words.
final class DictationBar: UIView {
    var onKeyDown: (() -> Void)?
    var onKeyUp: (() -> Void)?
    var onCancel: (() -> Void)?
    var onUndo: (() -> Void)?
    let wave = DictationWaveModel()

    static let keyWidth: CGFloat = 59
    private static let pillHeight: CGFloat = 34
    private static let pillColor = UIColor(rgb: 0x141414)
    private static let pillEdge = KeyboardTheme.dynamic(light: .clear, dark: UIColor(white: 1, alpha: 0.16))
    private static let pillInk = UIColor(rgb: 0xFAF5EB)
    private static let chip = KeyboardTheme.dynamic(light: UIColor(white: 0, alpha: 0.065), dark: UIColor(white: 1, alpha: 0.11))
    private static let warning = KeyboardTheme.dynamic(light: UIColor(rgb: 0x8A4A00), dark: UIColor(rgb: 0xFFB866))
    private static let secondary = KeyboardTheme.dynamic(light: UIColor(rgb: 0x5B5E66), dark: UIColor(white: 1, alpha: 0.56))

    private let key = DictationKey()
    private let pill = UIView()
    private let pillMask = UIView()
    private var waveView: UIView?
    private let cancelButton = UIButton(type: .system)
    private let undoButton = UIButton(configuration: .plain())
    private let messageLabel = UILabel()
    private let detailLabel = UILabel()
    private var isPillOpen = false
    private var pillAnimators: [UIViewPropertyAnimator] = []
    private var cancelIn: UIViewPropertyAnimator?

    override init(frame: CGRect) {
        super.init(frame: frame)
        pill.backgroundColor = Self.pillColor
        pill.layer.cornerRadius = Self.pillHeight / 2
        pill.layer.cornerCurve = .continuous
        pill.layer.borderWidth = 1
        pill.isUserInteractionEnabled = false
        pill.alpha = 0
        pill.accessibilityElementsHidden = true
        pillMask.backgroundColor = .black
        pillMask.layer.cornerRadius = Self.pillHeight / 2
        pillMask.layer.cornerCurve = .continuous
        pill.mask = pillMask
        addSubview(pill)

        let xmark = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold))
        cancelButton.setImage(xmark, for: .normal)
        cancelButton.tintColor = Self.pillInk.withAlphaComponent(0.8)
        cancelButton.accessibilityLabel = String(localized: "Cancel")
        cancelButton.alpha = 0
        cancelButton.addAction(UIAction { [weak self] _ in self?.onCancel?() }, for: .touchUpInside)
        addSubview(cancelButton)

        var undo = UIButton.Configuration.filled()
        undo.baseBackgroundColor = Self.chip
        undo.baseForegroundColor = KeyboardTheme.ink
        undo.cornerStyle = .capsule
        undo.image = UIImage(systemName: "arrow.uturn.backward", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold))
        undo.imagePadding = 6
        undo.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 16)
        undo.attributedTitle = AttributedString(String(localized: "Undo"), attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 15, weight: .semibold)]))
        undoButton.configuration = undo
        undoButton.alpha = 0
        undoButton.addAction(UIAction { [weak self] _ in self?.onUndo?() }, for: .touchUpInside)
        addSubview(undoButton)

        messageLabel.textAlignment = .center
        messageLabel.lineBreakMode = .byTruncatingTail
        detailLabel.textAlignment = .center
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.font = .systemFont(ofSize: 13)
        detailLabel.textColor = Self.secondary
        messageLabel.alpha = 0
        detailLabel.alpha = 0
        addSubview(messageLabel)
        addSubview(detailLabel)

        key.addAction(UIAction { [weak self] _ in self?.onKeyDown?() }, for: .touchDown)
        key.addAction(UIAction { [weak self] _ in self?.onKeyUp?() }, for: [.touchUpInside, .touchUpOutside, .touchCancel])
        addSubview(key)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (bar: DictationBar, _: UITraitCollection) in bar.updateEdge() }
        updateEdge()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The SwiftUI view that draws `wave`.
    func setWaveView(_ view: UIView) {
        waveView?.removeFromSuperview()
        view.backgroundColor = .clear
        pill.addSubview(view)
        waveView = view
        setNeedsLayout()
    }

    /// Touches outside the key and the shown buttons fall through to the words.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let midY = bounds.midY
        let keyX = bounds.width - Self.keyWidth
        key.frame = CGRect(x: keyX, y: 0, width: Self.keyWidth, height: bounds.height)
        let pillFrame = CGRect(x: 6.5, y: midY - Self.pillHeight / 2, width: keyX + 6 - 6.5, height: Self.pillHeight)
        if pill.frame != pillFrame {
            pill.frame = pillFrame
            pillMask.frame = isPillOpen ? pill.bounds : closedMaskFrame
        }
        waveView?.frame = CGRect(x: 40, y: 0, width: pillFrame.width - 50, height: Self.pillHeight)
        cancelButton.frame = CGRect(x: pillFrame.minX + 19 - 22, y: 0, width: 44, height: bounds.height)

        let words = CGRect(x: 0, y: 0, width: keyX, height: bounds.height)
        let undoSize = undoButton.systemLayoutSizeFitting(CGSize(width: words.width, height: Self.pillHeight))
        undoButton.frame = CGRect(x: words.midX - undoSize.width / 2, y: midY - Self.pillHeight / 2, width: undoSize.width, height: Self.pillHeight)
        let textWidth = words.width - 24
        if detailLabel.text == nil {
            messageLabel.frame = CGRect(x: 12, y: midY - 10, width: textWidth, height: 20)
        } else {
            messageLabel.frame = CGRect(x: 12, y: midY - 17, width: textWidth, height: 18)
            detailLabel.frame = CGRect(x: 12, y: midY + 1, width: textWidth, height: 16)
        }
    }

    func apply(_ next: DictationState, fullAccess: Bool) {
        let listening = next == .listening
        let onPill = listening || next == .transcribing
        let reduceMotion = UIAccessibility.isReduceMotionEnabled

        key.mode = listening ? .done : .dictate
        key.accessibilityLabel = if listening {
            String(localized: "Done")
        } else if fullAccess {
            String(localized: "Dictate")
        } else {
            String(localized: "Dictate. Full Access is off.")
        }
        key.isEnabled = next != .transcribing
        cancelButton.isUserInteractionEnabled = listening
        undoButton.isUserInteractionEnabled = isInserted(next)
        cancelButton.accessibilityElementsHidden = !listening
        undoButton.accessibilityElementsHidden = !isInserted(next)

        if case .message(let message) = next {
            messageLabel.text = message.text
            detailLabel.text = message.detail
            messageLabel.font = .systemFont(ofSize: 15, weight: message.detail == nil ? .regular : .medium)
            messageLabel.textColor = message.isWarning ? Self.warning : KeyboardTheme.ink
            setNeedsLayout()
            layoutIfNeeded()
        }

        let keyAlpha: CGFloat = next == .transcribing || !fullAccess ? 0.35 : 1
        cancelIn?.stopAnimation(true)
        cancelIn = nil
        let fade = DictationMotion.ease(duration: 0.18) { [self] in
            key.setFaces(alpha: keyAlpha)
            undoButton.alpha = isInserted(next) ? 1 : 0
            let showsMessage = if case .message = next { true } else { false }
            messageLabel.alpha = showsMessage ? 1 : 0
            detailLabel.alpha = showsMessage ? 1 : 0
            if !listening { cancelButton.alpha = 0 }
        }
        fade.startAnimation()
        let swap = DictationMotion.easeOut(duration: 0.2) { [self] in
            key.setScales(reduceMotion: reduceMotion)
        }
        swap.startAnimation()
        if listening {
            let cancelIn = DictationMotion.ease(duration: 0.18) { self.cancelButton.alpha = 1 }
            cancelIn.startAnimation(afterDelay: 0.12)
            self.cancelIn = cancelIn
        }

        if onPill, !isPillOpen {
            wave.begin(width: pill.bounds.width - 50)
            setPill(open: true, duration: DictationMotion.pillDuration(to: next, reduceMotion: reduceMotion), reduceMotion: reduceMotion)
        } else if !onPill, isPillOpen {
            setPill(open: false, duration: DictationMotion.pillDuration(to: next, reduceMotion: reduceMotion), reduceMotion: reduceMotion)
        }
        if next == .transcribing {
            wave.stage = .working
        }
    }

    /// The pill fades with the CSS `ease` curve while its mask grows or shrinks with the ease-out
    /// curve. With Reduce Motion it only fades.
    private func setPill(open: Bool, duration: TimeInterval, reduceMotion: Bool) {
        isPillOpen = open
        pillAnimators.forEach { $0.stopAnimation(true) }
        if reduceMotion {
            pillMask.frame = pill.bounds
        }
        let fade = DictationMotion.ease(duration: duration) { [self] in
            pill.alpha = open ? 1 : 0
        }
        fade.addCompletion { [weak self] position in
            guard let self, position == .end, !open else { return }
            wave.stage = nil
        }
        pillAnimators = [fade]
        if !reduceMotion {
            pillAnimators.append(DictationMotion.easeOut(duration: duration) { [self] in
                pillMask.frame = open ? pill.bounds : closedMaskFrame
            })
        }
        pillAnimators.forEach { $0.startAnimation() }
    }

    /// The pill grows out of the key and goes back into it.
    private var closedMaskFrame: CGRect {
        CGRect(x: pill.bounds.width, y: 0, width: 0, height: pill.bounds.height)
    }

    private func isInserted(_ state: DictationState) -> Bool {
        if case .inserted = state { true } else { false }
    }

    private func updateEdge() {
        let edge = Self.pillEdge.resolvedColor(with: traitCollection).cgColor
        pill.layer.borderColor = edge
        key.setEdge(edge)
    }
}

/// The Suniye key. While a dictation listens, a check mark takes its place and stops it.
private final class DictationKey: UIControl {
    enum Mode { case dictate, done }

    var mode: Mode = .dictate

    private let cap = UIView()
    private let wave = UIImageView(image: DictationKey.waveImage)
    private let check = UIView()
    private let checkMark = UIImageView(image: UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .bold)))

    override init(frame: CGRect) {
        super.init(frame: frame)
        cap.isUserInteractionEnabled = false
        cap.layer.cornerRadius = 17
        cap.layer.cornerCurve = .continuous
        wave.tintColor = KeyboardTheme.ink
        wave.contentMode = .center
        cap.addSubview(wave)
        addSubview(cap)
        check.isUserInteractionEnabled = false
        check.backgroundColor = UIColor(rgb: 0x141414)
        check.layer.cornerRadius = 17
        check.layer.borderWidth = 1
        check.alpha = 0
        check.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
        checkMark.tintColor = UIColor(rgb: 0xFAF5EB)
        checkMark.contentMode = .center
        check.addSubview(checkMark)
        addSubview(check)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isHighlighted: Bool {
        didSet { cap.backgroundColor = isHighlighted && mode == .dictate ? KeyboardTheme.wordHeld : .clear }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let midY = bounds.midY
        cap.bounds = CGRect(x: 0, y: 0, width: 48, height: 34)
        cap.center = CGPoint(x: 5.5 + 24, y: midY)
        wave.frame = cap.bounds
        check.bounds = CGRect(x: 0, y: 0, width: 34, height: 34)
        check.center = CGPoint(x: 12.5 + 17, y: midY)
        checkMark.frame = check.bounds
    }

    /// Fades between the key and the check mark; `alpha` is the key's when it shows.
    func setFaces(alpha: CGFloat) {
        let done = mode == .done
        cap.alpha = done ? 0 : alpha
        check.alpha = done ? 1 : 0
        if done { cap.backgroundColor = .clear }
    }

    /// The face that goes away shrinks to 90 %, and the face that comes grows from 90 %.
    func setScales(reduceMotion: Bool) {
        let done = mode == .done
        let small = reduceMotion ? .identity : CGAffineTransform(scaleX: 0.9, y: 0.9)
        cap.transform = done ? small : .identity
        check.transform = done ? .identity : small
    }

    /// The check mark's circle has the pill's edge.
    func setEdge(_ color: CGColor) {
        check.layer.borderColor = color
    }

    /// The Suniye mark: a zigzag 28 points wide, drawn as a template so that it takes the ink color.
    private static let waveImage: UIImage = {
        let points: [CGPoint] = [(36, 127), (67, 103), (100, 143), (128, 92), (157, 152), (189, 106), (220, 126)].map {
            CGPoint(x: (CGFloat($0.0) - 28) * 0.14, y: (CGFloat($0.1) - 84) * 0.14)
        }
        let size = CGSize(width: 28, height: 10.64)
        return UIGraphicsImageRenderer(size: size).image { context in
            let path = UIBezierPath()
            path.move(to: points[0])
            points.dropFirst().forEach(path.addLine)
            path.lineWidth = 1.96
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            UIColor.black.setStroke()
            path.stroke()
        }.withRenderingMode(.alwaysTemplate)
    }()
}
