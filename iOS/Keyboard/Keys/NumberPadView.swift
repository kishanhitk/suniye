import UIKit

/// Apple's number pad on the iPhone 13 mini simulator (iOS 26.4): three columns 124 pt apart from
/// 1.67 pt, keys 50 pt tall, and a 6.33 pt gap above each row and right of each key. Turned, the
/// four rows share the height of the letters keyboard without its number row; Apple's turned pad
/// is not measured. The keyboard height setting scales the keys' height and the gap above each row.
struct NumberPadMetrics: Equatable {
    static let gap: CGFloat = 19.0 / 3
    static let side: CGFloat = 5.0 / 3

    let width: CGFloat
    let keyHeight: CGFloat
    let rowGap: CGFloat
    let glyphScale: CGFloat

    init(keyboard: KeyboardMetrics) {
        var letters = keyboard
        letters.numberRow = false
        width = keyboard.width
        rowGap = Self.gap * keyboard.scale
        keyHeight = keyboard.landscape ? letters.height / 4 - rowGap : 50 * keyboard.scale
        glyphScale = keyboard.glyphScale
    }

    var height: CGFloat { 4 * (keyHeight + rowGap) }
    var pitch: CGFloat { (width - 2 * Self.side) / 3 }

    func keyFrame(row: Int, column: Int) -> CGRect {
        CGRect(
            x: Self.side + CGFloat(column) * pitch,
            y: rowGap + CGFloat(row) * (keyHeight + rowGap),
            width: pitch - Self.gap,
            height: keyHeight
        )
    }
}

/// The keys for number-pad and decimal-pad fields: digits with their phone letters, delete, and
/// the decimal separator in decimal-pad fields. On iPhones with a Home button the globe takes the
/// bottom-left cell, beside the decimal separator, and gets its touches in its own view. A second
/// finger types the first finger's key, and a finger can slide between digits before it lifts, as
/// on the letter keys.
final class NumberPadView: UIView {
    enum Kind: Equatable {
        /// A digit or the decimal separator.
        case character(String)
        case delete
        case nextKeyboard
    }

    var onAction: ((KeyAction) -> Void)?
    /// Every key press, for the key click and tap.
    var onKeyDown: (() -> Void)?

    private struct Configuration: Equatable {
        var metrics: NumberPadMetrics
        var decimalSeparator: String?
        var needsGlobe: Bool
    }

    private var configuration: Configuration?
    private var keys: [PadKey] = []
    private var presses: [Press] = []
    private let globeTouches = GlobeTouchView()

    /// One finger on the pad.
    private final class Press {
        let touch: UITouch
        var key: PadKey?
        /// The finger went down on a digit, so the digit under it on release is typed.
        var slides = false
        var committed = false
        var deleteRepeat: Task<Void, Never>?

        init(touch: UITouch) {
            self.touch = touch
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        globeTouches.onEvent = { [weak self] view, event in self?.onAction?(.nextKeyboard(view, event)) }
        globeTouches.onHeld = { [weak self] held in
            guard let self else { return }
            if held {
                presses.forEach(commit)
                onKeyDown?()
            }
            globe?.isHeld = held
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let globe, let metrics = configuration?.metrics else { return }
        // The area that `key(at:)` gives the globe.
        let top = 3 * (metrics.keyHeight + metrics.rowGap)
        let separator = keys.first { $0.row == 3 && $0.column == 0 && $0 !== globe }
        let right = separator.map { (globe.frame.midX + $0.frame.midX) / 2 } ?? NumberPadMetrics.side + metrics.pitch
        globeTouches.frame = CGRect(x: 0, y: top, width: right, height: max(bounds.height - top, 0))
    }

    private var globe: PadKey? {
        keys.first { $0.kind == .nextKeyboard }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// - Parameter decimalSeparator: the bottom-left key of a decimal-pad field, or nil for a number pad.
    func update(metrics: NumberPadMetrics, decimalSeparator: String?, needsGlobe: Bool) {
        let configuration = Configuration(metrics: metrics, decimalSeparator: decimalSeparator, needsGlobe: needsGlobe)
        guard configuration != self.configuration else { return }
        self.configuration = configuration
        cancelPresses()
        keys.forEach { $0.removeFromSuperview() }
        keys = Self.keys(for: configuration)
        keys.forEach(addSubview)
        if globe == nil {
            globeTouches.removeFromSuperview()
        } else {
            addSubview(globeTouches)
        }
        setNeedsLayout()
    }

    private static let letters = ["", "ABC", "DEF", "GHI", "JKL", "MNO", "PQRS", "TUV", "WXYZ"]

    private static func keys(for configuration: Configuration) -> [PadKey] {
        let metrics = configuration.metrics
        var keys = (1...9).map { digit in
            let row = (digit - 1) / 3, column = (digit - 1) % 3
            return PadKey(.character(String(digit)), letters: letters[digit - 1], frame: metrics.keyFrame(row: row, column: column), row: row, column: column, metrics: metrics)
        }
        keys.append(PadKey(.character("0"), frame: metrics.keyFrame(row: 3, column: 1), row: 3, column: 1, metrics: metrics))
        keys.append(PadKey(.delete, frame: metrics.keyFrame(row: 3, column: 2), row: 3, column: 2, metrics: metrics))
        let corner = metrics.keyFrame(row: 3, column: 0)
        switch (configuration.needsGlobe, configuration.decimalSeparator) {
        case (true, let separator?):
            let half = (corner.width - NumberPadMetrics.gap) / 2
            let globe = CGRect(x: corner.minX, y: corner.minY, width: half, height: corner.height)
            keys.append(PadKey(.nextKeyboard, frame: globe, row: 3, column: 0, metrics: metrics))
            keys.append(PadKey(.character(separator), frame: globe.offsetBy(dx: half + NumberPadMetrics.gap, dy: 0), row: 3, column: 0, metrics: metrics))
        case (true, nil):
            keys.append(PadKey(.nextKeyboard, frame: corner, row: 3, column: 0, metrics: metrics))
        case (false, let separator?):
            keys.append(PadKey(.character(separator), frame: corner, row: 3, column: 0, metrics: metrics))
        case (false, nil):
            break
        }
        return keys
    }

    /// The key in the cell under the point. The bottom-left cell of a number pad has no key.
    private func key(at point: CGPoint) -> PadKey? {
        guard let metrics = configuration?.metrics else { return nil }
        let column = min(max(Int(((point.x - NumberPadMetrics.side) / metrics.pitch).rounded(.down)), 0), 2)
        let row = min(max(Int((point.y / (metrics.keyHeight + metrics.rowGap)).rounded(.down)), 0), 3)
        return keys
            .filter { $0.row == row && $0.column == column }
            .min { abs(point.x - $0.frame.midX) < abs(point.x - $1.frame.midX) }
    }

    // MARK: - Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            presses.forEach(commit)
            guard let key = key(at: touch.location(in: self)) else { continue }
            let press = Press(touch: touch)
            press.key = key
            presses.append(press)
            onKeyDown?()
            key.isHeld = true
            switch key.kind {
            case .character:
                press.slides = true
            case .delete:
                onAction?(.delete)
                press.deleteRepeat = DeleteRepeat.start { [weak self] wholeWord in
                    self?.onKeyDown?()
                    self?.onAction?(wholeWord ? .deleteWord : .delete)
                }
            case .nextKeyboard:
                break
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let press = press(for: touch) else { continue }
            if press.slides {
                let under = key(at: touch.location(in: self)).flatMap { key -> PadKey? in
                    guard case .character = key.kind else { return nil }
                    return key
                }
                guard under !== press.key else { continue }
                press.key?.isHeld = false
                press.key = under
                under?.isHeld = true
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let press = press(for: touch) else { continue }
            remove(press)
            press.deleteRepeat?.cancel()
            switch press.key?.kind {
            case .character(let text)?:
                if !press.committed {
                    onAction?(.type(text))
                }
            case .delete?, .nextKeyboard?, nil:
                break
            }
            press.key?.isHeld = false
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let press = press(for: touch) else { continue }
            remove(press)
            end(press)
        }
    }

    /// Ends every press without typing, for a keyboard that leaves the screen with fingers down.
    func cancelPresses() {
        presses.forEach(end)
        presses = []
        globe?.isHeld = false
    }

    private func commit(_ press: Press) {
        guard !press.committed, case .character(let text)? = press.key?.kind else { return }
        press.committed = true
        press.slides = false
        press.key?.isHeld = false
        onAction?(.type(text))
    }

    private func end(_ press: Press) {
        press.deleteRepeat?.cancel()
        press.key?.isHeld = false
    }

    private func press(for touch: UITouch) -> Press? {
        presses.first { $0.touch === touch }
    }

    private func remove(_ press: Press) {
        presses.removeAll { $0 === press }
    }
}

/// One key of the pad. Digits have a key face; delete, the decimal separator and the globe show
/// one only while held. Glyph sizes and baselines are Apple's on the 13 mini simulator.
private final class PadKey: UIView {
    let kind: NumberPadView.Kind
    let row: Int
    let column: Int
    private let hasFace: Bool

    var isHeld = false {
        didSet { if isHeld != oldValue { updateColor() } }
    }

    init(_ kind: NumberPadView.Kind, letters: String = "", frame: CGRect, row: Int, column: Int, metrics: NumberPadMetrics) {
        self.kind = kind
        self.row = row
        self.column = column
        if case .character(let text) = kind, text.first?.isNumber == true {
            hasFace = true
        } else {
            hasFace = false
        }
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.cornerRadius = 10
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey

        // Vertical positions follow the key's height, measured on 50 pt keys.
        let scale = metrics.glyphScale
        let down = frame.height / 50
        switch kind {
        case .character(let text):
            let font = KeyboardTheme.keycap(size: 23.5 * scale, caseForms: false)
            addLabel(text, font: font, baseline: (hasFace ? 27.7 : 30.6) * down)
            if !letters.isEmpty {
                let small = KeyboardTheme.keycapMedium(size: 10 * scale)
                addLabel(letters, font: small, kern: 2.4 * scale, baseline: 43.3 * down)
            }
            accessibilityLabel = text
        case .delete:
            addIcon("delete.left", pointSize: 23 * scale)
            accessibilityLabel = String(localized: "Delete")
        case .nextKeyboard:
            addIcon("globe", pointSize: 19 * scale)
            accessibilityLabel = String(localized: "Next keyboard")
        }
        updateColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func addLabel(_ text: String, font: UIFont, kern: CGFloat = 0, baseline: CGFloat) {
        let label = UILabel()
        let attributed = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: KeyboardTheme.ink])
        // Tracking goes between letters only, so the letters stay centered.
        if kern > 0, text.count > 1 {
            attributed.addAttribute(.kern, value: kern, range: NSRange(location: 0, length: (text as NSString).length - 1))
        }
        label.attributedText = attributed
        label.textAlignment = .center
        label.frame = CGRect(x: 0, y: baseline - font.ascender, width: bounds.width, height: font.lineHeight)
        addSubview(label)
    }

    private func addIcon(_ name: String, pointSize: CGFloat) {
        let icon = UIImageView(image: UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize)))
        icon.tintColor = KeyboardTheme.ink
        icon.contentMode = .center
        icon.frame = bounds
        addSubview(icon)
    }

    private func updateColor() {
        if isHeld {
            backgroundColor = KeyboardTheme.functionHeld
        } else {
            backgroundColor = hasFace ? KeyboardTheme.key : .clear
        }
    }
}
