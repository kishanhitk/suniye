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
    private let label = UILabel()
    private let icon = UIImageView()
    private var labelOffset: CGFloat = 0
    private var restingColor = KeyboardTheme.key
    private var heldColor = KeyboardTheme.keyHeld

    var isHeld = false {
        didSet { if isHeld != oldValue { updateColor() } }
    }

    /// Space bar cursor mode blanks the key glyphs.
    var showsGlyph = true {
        didSet {
            label.alpha = showsGlyph ? 1 : 0
            icon.alpha = showsGlyph ? 1 : 0
        }
    }

    init(kind: KeyKind) {
        self.kind = kind
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.cornerRadius = KeyboardTheme.keyRadius
        layer.cornerCurve = .continuous
        label.textAlignment = .center
        label.textColor = KeyboardTheme.ink
        icon.tintColor = KeyboardTheme.ink
        icon.contentMode = .center
        addSubview(label)
        addSubview(icon)
        switch kind {
        case .space:
            heldColor = KeyboardTheme.spaceHeld
        case .character:
            heldColor = KeyboardTheme.keyHeld
        default:
            heldColor = KeyboardTheme.functionHeld
        }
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

    func setSymbol(_ name: String, pointSize: CGFloat = 20, weight: UIImage.SymbolWeight = .regular, color: UIColor = KeyboardTheme.ink) {
        let configuration = UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        icon.image = UIImage(systemName: name, withConfiguration: configuration)
        icon.tintColor = color
        label.text = nil
        setNeedsLayout()
    }

    func setColors(resting: UIColor, held: UIColor) {
        restingColor = resting
        heldColor = held
        updateColor()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.offsetBy(dx: 0, dy: labelOffset)
        icon.frame = bounds
    }

    private func updateColor() {
        backgroundColor = isHeld ? heldColor : restingColor
    }
}
