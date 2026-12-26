import UIKit

/// What a key does.
enum KeyKind: Equatable {
    /// Types this text. Letters are lowercase here; shift is applied when typed.
    case character(String)
    case shift
    /// "#+=" in the numbers layer, "123" in the symbols layer.
    case moreSymbols
    case delete
    /// "123" or "ABC" at the bottom left.
    case layer
    case nextKeyboard
    case emoji
    case space
    case returnKey
}

/// One drawn key.
final class KeyCap: UIView {
    let kind: KeyKind
    /// The frame from the metrics, before its edges are put on screen pixels.
    var exactFrame = CGRect.zero
    private let label = UILabel()
    /// The digit in the top-right corner of a top-row letter.
    private let hint = UILabel()
    private let icon = UIImageView()
    private var labelOffset: CGFloat = 0
    private var iconOffset = CGVector.zero
    private var restingColor = KeyboardTheme.key
    private var heldColor: UIColor

    var isHeld = false {
        didSet { if isHeld != oldValue { updateColor() } }
    }

    /// Space bar cursor mode blanks the key glyphs.
    var showsGlyph = true {
        didSet {
            label.alpha = showsGlyph ? 1 : 0
            hint.alpha = showsGlyph ? 1 : 0
            icon.alpha = showsGlyph ? 1 : 0
        }
    }

    init(kind: KeyKind, heldColor: UIColor) {
        self.kind = kind
        self.heldColor = heldColor
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.cornerRadius = KeyboardTheme.keyRadius
        layer.cornerCurve = .continuous
        label.textAlignment = .center
        label.textColor = KeyboardTheme.ink
        icon.tintColor = KeyboardTheme.ink
        icon.contentMode = .center
        hint.textColor = KeyboardTheme.hint
        addSubview(label)
        addSubview(hint)
        addSubview(icon)
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
        updateColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setText(_ text: String, font: UIFont, offset: CGFloat = 0, color: UIColor = KeyboardTheme.ink) {
        label.text = text
        label.font = font
        label.textColor = color
        labelOffset = offset
        icon.image = nil
        setNeedsLayout()
    }

    /// `privateName` is one of Apple's private symbols, shown in place of the public `name` when
    /// this iOS has it. `offset` moves the symbol from the key's center; with `privateName`, it
    /// moves only the private symbol.
    func setSymbol(_ name: String, preferring privateName: String? = nil, pointSize: CGFloat = 20, weight: UIImage.SymbolWeight = .regular, offset: CGVector = .zero, color: UIColor = KeyboardTheme.ink) {
        let configuration = UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        let privateImage = privateName.flatMap { privateName in
            SystemFiles.privateSymbols.flatMap { UIImage(named: privateName, in: $0, with: configuration) }
        }
        icon.image = privateImage ?? UIImage(systemName: name, withConfiguration: configuration)
        iconOffset = privateName == nil || privateImage != nil ? offset : .zero
        icon.tintColor = color
        label.text = nil
        setNeedsLayout()
    }

    /// Shows `text` small in the top-right corner, or nothing when it is nil.
    func setHint(_ text: String?, font: UIFont) {
        hint.text = text
        hint.font = font
        setNeedsLayout()
    }

    func setColors(resting: UIColor, held: UIColor) {
        restingColor = resting
        heldColor = held
        updateColor()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutLabel()
        layoutHint()
        layoutIcon()
    }

    /// The digit's top 3 pt below the key's top and its right side 4 pt from the key's right edge.
    private func layoutHint() {
        guard hint.text != nil else { return }
        let size = hint.intrinsicContentSize
        let corner = CGPoint(x: bounds.width - 4 - size.width, y: 3 - (hint.font.ascender - hint.font.capHeight))
        hint.frame = CGRect(origin: onPixel(corner), size: size)
    }

    /// Puts the label's top on a screen pixel, so that the text stays sharp.
    private func layoutLabel() {
        label.frame = CGRect(origin: onPixel(CGPoint(x: 0, y: labelOffset)), size: bounds.size)
    }

    /// Centers the icon on the exact frame, as Apple's, and puts its corner on a screen pixel, so
    /// that its strokes stay sharp.
    private func layoutIcon() {
        let size = icon.image?.size ?? .zero
        let center = CGPoint(x: exactFrame.midX - frame.minX, y: exactFrame.midY - frame.minY)
        let corner = CGPoint(x: center.x - size.width / 2 + iconOffset.dx, y: center.y - size.height / 2 + iconOffset.dy)
        icon.frame = CGRect(origin: onPixel(corner), size: size)
    }

    /// The screen pixel corner nearest to `point`.
    private func onPixel(_ point: CGPoint) -> CGPoint {
        let scale = max(traitCollection.displayScale, 1)
        let onScreen = convert(point, to: nil)
        return convert(CGPoint(x: onScreen.x.onPixel(scale: scale), y: onScreen.y.onPixel(scale: scale)), from: nil)
    }

    private func updateColor() {
        backgroundColor = isHeld ? heldColor : restingColor
    }
}

extension CGFloat {
    /// The screen pixel line nearest to this window coordinate. As in Apple's keyboard, a value
    /// halfway between two pixels goes to the larger one. The value is cut to 1/1024 pixel
    /// first, so that float error cannot decide such a tie.
    func onPixel(scale: CGFloat) -> CGFloat {
        let pixels = (self * scale * 1024).rounded() / 1024
        return (pixels + 0.5).rounded(.down) / scale
    }
}
