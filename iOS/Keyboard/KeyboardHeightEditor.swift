import UIKit

/// The keyboard's height editor, which the app's Keyboard height screen asks for. The keyboard keeps
/// its largest height while the editor shows, and the editor draws the chosen height at the bottom.
/// Reset and Done take the bar's place. The keys dim and take no touches, and a drag anywhere moves
/// the keyboard's top edge with the finger. VoiceOver changes the height in steps.
final class KeyboardHeightEditor: UIView {
    /// A height setting for the keyboard to take. The keyboard keeps it in its range.
    var onHeightSetting: ((CGFloat) -> Void)?
    var onDone: (() -> Void)?
    var metrics = KeyboardMetrics.initial {
        didSet {
            guard metrics != oldValue else { return }
            setNeedsLayout()
            updateState()
        }
    }

    private static let step: CGFloat = 0.05
    private static let outlineInset: CGFloat = 3
    private static let veil = KeyboardTheme.dynamic(light: UIColor(rgb: 0xD1D3D9).withAlphaComponent(0.5), dark: UIColor(white: 0.08, alpha: 0.5))

    private let resetButton = button(String(localized: "Reset"), weight: .regular)
    private let doneButton = button(String(localized: "Done"), weight: .semibold)
    private let area = HeightArea()
    private let outline = UIView()
    private let grabber = UIView()
    /// The finger's height above the keyboard's bottom edge, and the setting, when the drag began.
    private var dragStart: (height: CGFloat, setting: CGFloat)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        area.backgroundColor = Self.veil
        area.onStep = { [weak self] direction in
            guard let self else { return }
            onHeightSetting?(metrics.heightSetting + direction * Self.step)
        }
        addSubview(area)
        outline.isUserInteractionEnabled = false
        outline.layer.borderWidth = 2
        outline.layer.cornerRadius = KeyboardTheme.keyRadius + Self.outlineInset
        outline.layer.cornerCurve = .continuous
        addSubview(outline)
        grabber.isUserInteractionEnabled = false
        grabber.backgroundColor = KeyboardTheme.primaryKey
        grabber.layer.cornerRadius = 2.5
        addSubview(grabber)
        resetButton.addAction(UIAction { [weak self] _ in self?.onHeightSetting?(1) }, for: .primaryActionTriggered)
        doneButton.addAction(UIAction { [weak self] _ in self?.onDone?() }, for: .primaryActionTriggered)
        addSubview(resetButton)
        addSubview(doneButton)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(drag))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        accessibilityViewIsModal = true
        accessibilityElements = [area, resetButton, doneButton]
        registerForTraitChanges([UITraitAccessibilityContrast.self]) { (self: Self, _) in self.updateOutlineColor() }
        updateOutlineColor()
        updateState()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The element that VoiceOver adjusts.
    var heightElement: UIView { area }

    override func layoutSubviews() {
        super.layoutSubviews()
        let top = max(bounds.height - metrics.height, 0)
        let band = metrics.barHeight
        let resetWidth = resetButton.intrinsicContentSize.width
        let doneWidth = doneButton.intrinsicContentSize.width
        resetButton.frame = CGRect(x: 0, y: top, width: resetWidth, height: band)
        doneButton.frame = CGRect(x: bounds.width - doneWidth, y: top, width: doneWidth, height: band)
        area.frame = CGRect(x: 0, y: top + band, width: bounds.width, height: bounds.height - top - band)
        outline.frame = area.frame.insetBy(dx: Self.outlineInset, dy: Self.outlineInset)
        grabber.bounds = CGRect(x: 0, y: 0, width: 36, height: 5)
        grabber.center = CGPoint(x: outline.frame.midX, y: outline.frame.minY)
    }

    @objc private func drag(_ pan: UIPanGestureRecognizer) {
        let height = bounds.height - pan.location(in: self).y
        switch pan.state {
        case .began:
            dragStart = (height, metrics.heightSetting)
        case .changed:
            guard let dragStart else { return }
            onHeightSetting?(dragStart.setting + (height - dragStart.height) / metrics.appleRowsHeight)
        default:
            dragStart = nil
        }
    }

    private func updateState() {
        area.accessibilityValue = Double(metrics.heightSetting).formatted(.percent.precision(.fractionLength(0)))
        resetButton.isEnabled = metrics.heightSetting != 1
    }

    private func updateOutlineColor() {
        outline.layer.borderColor = KeyboardTheme.primaryKey.resolvedColor(with: traitCollection).cgColor
    }

    private static func button(_ title: String, weight: UIFont.Weight) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        var text = AttributedString(title)
        text.uiKit.font = .systemFont(ofSize: 17, weight: weight)
        configuration.attributedTitle = text
        configuration.baseForegroundColor = KeyboardTheme.primaryKey
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16)
        return UIButton(configuration: configuration)
    }
}

/// The keys' area under the veil. VoiceOver reads the height here, and a swipe up or down changes it.
private final class HeightArea: UIView {
    /// 1 for a step taller, -1 for a step shorter.
    var onStep: ((CGFloat) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
        accessibilityLabel = String(localized: "Keyboard height")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func accessibilityIncrement() { onStep?(1) }
    override func accessibilityDecrement() { onStep?(-1) }
}
