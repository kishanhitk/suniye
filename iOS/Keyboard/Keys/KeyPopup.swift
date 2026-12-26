import CoreText
import SuniyeTyping
import UIKit

/// How close Apple lets a popup come to the keyboard's sides.
private struct PopupMargins {
    let left: CGFloat
    let right: CGFloat

    static let balloon = PopupMargins(left: 5.2, right: 3)
    static let panel = PopupMargins(left: 4.5, right: 2.3)

    /// Where a popup's left and right edges may go.
    func limits(in area: CGRect) -> ClosedRange<CGFloat> { (area.minX + left)...(area.maxX - right) }
}

/// The balloon above a pressed key, as Apple's on the iPhone 13 mini simulator (iOS 26.4): a
/// bubble 23.4 pt wider than the key with its top 69.2 pt above the key's top, whose sides curve
/// into the key's sides from 17 pt above the key's top to 6 pt below it. It has no outline and no
/// shadow, and it shows on touch-down with no animation. iOS does not show a keyboard extension's
/// drawing above its view, so a row-1 bubble starts at the view's top and its glyph moves down to fit.
/// The keyboard height setting scales the heights.
final class KeyPopup: UIView {
    private static let extraWidth: CGFloat = 23.4
    private static let rise: CGFloat = 69.2
    private static let neckTop: CGFloat = 17
    private static let neckBottom: CGFloat = 6
    /// Control-point distances of the curve into the key, fitted to Apple's outline.
    private static let neckHandles: (top: CGFloat, bottom: CGFloat) = (11, 10)
    private static let baselineAboveKey: CGFloat = 20.3
    /// Space above the glyph in a bubble that the top of the drawing area cuts short.
    private static let cutGlyphMargin: CGFloat = 3

    /// The bubble above the neck. At the keyboard's ends Apple moves the bubble inward to the
    /// limits and starts it at the key's outer side, with the glyph on the moved bubble's center.
    struct Bubble: Equatable {
        var frame: CGRect
        var curvesLeft: Bool
        var curvesRight: Bool
        var glyphX: CGFloat
    }

    /// The layer colors come from the overlay's traits: a field can ask for a dark keyboard in light mode.
    init(text: String, font: UIFont, key: CGRect, scale: CGFloat, in overlay: UIView) {
        let area = overlay.bounds
        super.init(frame: area)
        isUserInteractionEnabled = false
        let bubble = Self.bubble(for: key, in: area, scale: scale)
        let shape = CAShapeLayer()
        shape.fillColor = KeyboardTheme.bubble.resolvedColor(with: overlay.traitCollection).cgColor
        shape.path = Self.outline(of: bubble, key: key, scale: scale)
        layer.addSublayer(shape)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (popup: KeyPopup, _: UITraitCollection) in
            shape.fillColor = KeyboardTheme.bubble.resolvedColor(with: popup.traitCollection).cgColor
        }

        let glyph = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: KeyboardTheme.ink])
        let ink = CTLineGetBoundsWithOptions(CTLineCreateWithAttributedString(glyph), .useGlyphPathBounds)
        let baseline = max(key.minY - Self.baselineAboveKey * scale, bubble.frame.minY + Self.cutGlyphMargin * scale + ink.maxY)
        let label = UILabel()
        label.attributedText = glyph
        label.sizeToFit()
        label.frame.origin = CGPoint(x: bubble.glyphX - label.frame.width / 2, y: baseline - font.ascender)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    static func bubble(for key: CGRect, in area: CGRect, scale: CGFloat) -> Bubble {
        let width = key.width + extraWidth
        let centered = key.midX - width / 2
        let margins = PopupMargins.balloon
        let limits = margins.limits(in: area)
        let minX = min(max(centered, limits.lowerBound), limits.upperBound - width)
        let top = max(area.minY, key.minY - rise * scale)
        let movedRight = minX > centered, movedLeft = minX < centered
        let left = movedRight ? key.minX : minX
        let right = movedLeft ? key.maxX : minX + width
        let frame = CGRect(x: left, y: top, width: right - left, height: key.minY - neckTop * scale - top)
        return Bubble(frame: frame, curvesLeft: !movedRight, curvesRight: !movedLeft, glyphX: minX + width / 2)
    }

    static func outline(of bubble: Bubble, key: CGRect, scale: CGFloat) -> CGPath {
        let r = KeyboardTheme.bubbleRadius
        let kr = KeyboardTheme.keyRadius
        let b = bubble.frame
        let neckStart = key.minY - neckTop * scale
        let neckEnd = key.minY + neckBottom * scale
        let handles = (top: neckHandles.top * scale, bottom: neckHandles.bottom * scale)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: b.minX, y: b.minY + r))
        path.addArc(tangent1End: CGPoint(x: b.minX, y: b.minY), tangent2End: CGPoint(x: b.minX + r, y: b.minY), radius: r)
        path.addArc(tangent1End: CGPoint(x: b.maxX, y: b.minY), tangent2End: CGPoint(x: b.maxX, y: b.minY + r), radius: r)
        if bubble.curvesRight {
            path.addLine(to: CGPoint(x: b.maxX, y: neckStart))
            path.addCurve(
                to: CGPoint(x: key.maxX, y: neckEnd),
                control1: CGPoint(x: b.maxX, y: neckStart + handles.top),
                control2: CGPoint(x: key.maxX, y: neckEnd - handles.bottom)
            )
        }
        path.addArc(tangent1End: CGPoint(x: key.maxX, y: key.maxY), tangent2End: CGPoint(x: key.maxX - kr, y: key.maxY), radius: kr)
        path.addArc(tangent1End: CGPoint(x: key.minX, y: key.maxY), tangent2End: CGPoint(x: key.minX, y: key.maxY - kr), radius: kr)
        if bubble.curvesLeft {
            path.addLine(to: CGPoint(x: key.minX, y: neckEnd))
            path.addCurve(
                to: CGPoint(x: b.minX, y: neckStart),
                control1: CGPoint(x: key.minX, y: neckEnd - handles.bottom),
                control2: CGPoint(x: b.minX, y: neckStart + handles.top)
            )
        }
        path.closeSubpath()
        return path
    }
}

/// The row of characters that a long press offers. The finger picks one by sliding.
/// Sizes are Apple's on iOS 26.4. iOS does not show a keyboard extension's drawing above its
/// view, so a row-1 panel starts at the view's top and covers the top of the key. The keyboard
/// height setting scales the heights.
final class AccentPanel: UIView {
    private static let appleInset: CGFloat = 10
    private static let radius: CGFloat = 10

    private let inset: CGFloat
    private let layout: AccentLayout
    private var cells: [UILabel] = []
    private let highlight = UIView()
    private(set) var selected: Int

    var selectedText: String { layout.characters[selected] }

    init(list: AccentList, font: UIFont, key: CGRect, scale: CGFloat, in overlay: UIView) {
        let area = overlay.bounds
        let limits = PopupMargins.panel.limits(in: area)
        layout = AccentLayout(list: list, keyMidX: key.midX, keyWidth: key.width, limits: Double(limits.lowerBound)...Double(limits.upperBound))
        selected = layout.baseIndex
        inset = Self.appleInset * scale
        let height = key.height + 2.5 * scale + 2 * inset
        let top = max(area.minY, key.minY - 5.2 * scale - height)
        super.init(frame: CGRect(x: layout.minX, y: top, width: layout.width, height: height))
        isUserInteractionEnabled = false
        backgroundColor = KeyboardTheme.bubble
        layer.cornerRadius = Self.radius

        highlight.backgroundColor = .systemBlue
        highlight.layer.cornerRadius = Self.radius
        addSubview(highlight)
        for character in layout.characters {
            let cell = UILabel()
            cell.text = character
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
            let frame = cellFrame(index)
            cell.frame = frame.offsetBy(dx: 0, dy: -1)
            if index == selected { highlight.frame = frame }
        }
    }

    private func cellFrame(_ index: Int) -> CGRect {
        CGRect(
            x: AccentLayout.padding + CGFloat(index) * layout.cellWidth, y: inset,
            width: layout.cellWidth, height: bounds.height - 2 * inset
        )
    }

    /// Selects the cell under `x`, in the coordinates of the panel's superview.
    func select(x: CGFloat) {
        let index = layout.cell(at: x)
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
