import UIKit

/// The balloon above a pressed key: a bubble with the character, joined to the key.
/// It shows on touch-down with no animation, as on iOS.
final class KeyPopup: UIView {
    private let shape = CAShapeLayer()
    private let label = UILabel()

    /// The layer colors come from the overlay's traits: a field can ask for a dark keyboard in light mode.
    init(text: String, font: UIFont, key: CGRect, in overlay: UIView) {
        let traits = overlay.traitCollection
        let bounds = overlay.bounds
        super.init(frame: bounds)
        isUserInteractionEnabled = false
        shape.fillColor = KeyboardTheme.bubble.resolvedColor(with: traits).cgColor
        shape.strokeColor = KeyboardTheme.bubbleEdge
        shape.lineWidth = 0.5
        KeyboardTheme.applyBubbleShadow(to: shape, traits: traits)
        layer.addSublayer(shape)

        let bubble = Self.bubbleRect(for: key, in: bounds)
        let path = Self.balloon(bubble: bubble, key: key).cgPath
        shape.path = path
        shape.shadowPath = path

        label.text = text
        label.font = font
        label.textColor = KeyboardTheme.ink
        label.textAlignment = .center
        label.frame = bubble.offsetBy(dx: 0, dy: -2)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The bubble: 23 pt wider than the key and 46 pt tall, its bottom 4 pt above the key.
    static func bubbleRect(for key: CGRect, in bounds: CGRect) -> CGRect {
        let width = key.width + 23.33
        let bottom = key.minY - 4
        let top = max(bounds.minY + 1, bottom - 46)
        let x = min(max(key.midX - width / 2, bounds.minX + 2), bounds.maxX - 2 - width)
        return CGRect(x: x, y: top, width: width, height: bottom - top)
    }

    static func balloon(bubble: CGRect, key: CGRect) -> UIBezierPath {
        let r = KeyboardTheme.bubbleRadius
        let kr = KeyboardTheme.keyRadius
        let neckEnd = key.minY + 8
        let drop = neckEnd - bubble.maxY
        let path = UIBezierPath()
        path.move(to: CGPoint(x: bubble.minX, y: bubble.minY + r))
        path.addArc(withCenter: CGPoint(x: bubble.minX + r, y: bubble.minY + r), radius: r, startAngle: .pi, endAngle: 1.5 * .pi, clockwise: true)
        path.addLine(to: CGPoint(x: bubble.maxX - r, y: bubble.minY))
        path.addArc(withCenter: CGPoint(x: bubble.maxX - r, y: bubble.minY + r), radius: r, startAngle: 1.5 * .pi, endAngle: 0, clockwise: true)
        path.addLine(to: CGPoint(x: bubble.maxX, y: bubble.maxY))
        path.addCurve(
            to: CGPoint(x: key.maxX, y: neckEnd),
            controlPoint1: CGPoint(x: bubble.maxX, y: bubble.maxY + drop * 0.6),
            controlPoint2: CGPoint(x: key.maxX, y: bubble.maxY + drop * 0.4)
        )
        path.addLine(to: CGPoint(x: key.maxX, y: key.maxY - kr))
        path.addArc(withCenter: CGPoint(x: key.maxX - kr, y: key.maxY - kr), radius: kr, startAngle: 0, endAngle: 0.5 * .pi, clockwise: true)
        path.addLine(to: CGPoint(x: key.minX + kr, y: key.maxY))
        path.addArc(withCenter: CGPoint(x: key.minX + kr, y: key.maxY - kr), radius: kr, startAngle: 0.5 * .pi, endAngle: .pi, clockwise: true)
        path.addLine(to: CGPoint(x: key.minX, y: neckEnd))
        path.addCurve(
            to: CGPoint(x: bubble.minX, y: bubble.maxY),
            controlPoint1: CGPoint(x: key.minX, y: bubble.maxY + drop * 0.4),
            controlPoint2: CGPoint(x: bubble.minX, y: bubble.maxY + drop * 0.6)
        )
        path.close()
        return path
    }
}

/// The row of accented characters that a long press shows. The finger picks one by sliding.
final class AccentPanel: UIView {
    private let options: [String]
    private var cells: [UILabel] = []
    private let highlight = UIView()
    private let cellWidth: CGFloat
    private(set) var selected: Int

    var selectedText: String { options[selected] }

    init(options: [String], font: UIFont, key: CGRect, in overlay: UIView) {
        let area = overlay.bounds
        let leftToRight = key.midX < area.midX
        self.options = leftToRight ? options : options.reversed()
        cellWidth = max(key.width, 30)
        selected = leftToRight ? 0 : options.count - 1
        let width = cellWidth * CGFloat(options.count) + 8
        let height: CGFloat = 46
        let bottom = key.minY - 4
        let top = max(area.minY + 1, bottom - height)
        let preferredX = leftToRight ? key.minX - 4 : key.maxX + 4 - width
        let x = min(max(preferredX, area.minX + 2), area.maxX - 2 - width)
        super.init(frame: CGRect(x: x, y: top, width: width, height: bottom - top))
        isUserInteractionEnabled = false
        backgroundColor = KeyboardTheme.bubble
        layer.cornerRadius = KeyboardTheme.bubbleRadius
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.5
        layer.borderColor = KeyboardTheme.bubbleEdge
        KeyboardTheme.applyBubbleShadow(to: layer, traits: overlay.traitCollection)

        highlight.backgroundColor = .systemBlue
        highlight.layer.cornerRadius = 6
        highlight.layer.cornerCurve = .continuous
        addSubview(highlight)
        for option in self.options {
            let cell = UILabel()
            cell.text = option
            cell.font = font
            cell.textAlignment = .center
            addSubview(cell)
            cells.append(cell)
        }
        updateSelection()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        for (index, cell) in cells.enumerated() {
            cell.frame = CGRect(x: 4 + CGFloat(index) * cellWidth, y: 0, width: cellWidth, height: bounds.height)
        }
        highlight.frame = cells[selected].frame.insetBy(dx: 1, dy: 5)
    }

    /// Selects the cell under `x`, in the coordinates of the panel's superview.
    func select(x: CGFloat) {
        let local = x - frame.minX - 4
        let index = min(max(Int(local / cellWidth), 0), options.count - 1)
        guard index != selected else { return }
        selected = index
        updateSelection()
    }

    private func updateSelection() {
        for (index, cell) in cells.enumerated() {
            cell.textColor = index == selected ? .white : KeyboardTheme.ink
        }
        setNeedsLayout()
    }
}
