import UIKit
import UIKit.UIGestureRecognizerSubclass

/// The keyboard's height editor, which the app's Keyboard height screen asks for. Reset and Done
/// take the bar's place. The keys dim and take no touches, and a drag anywhere moves the keyboard's
/// top edge with the finger. VoiceOver changes the height in steps.
final class KeyboardHeightEditor: UIView {
    /// The user changed the height setting.
    var onHeightSettingChange: (() -> Void)?
    var onDone: (() -> Void)?
    /// The keyboard's metrics, which follow the height that iOS gives the keyboard.
    var metrics = KeyboardMetrics.initial {
        didSet { if metrics != oldValue { setNeedsLayout() } }
    }
    /// The setting that the keyboard has, or gets when iOS resizes it: in the range, in steps of 1
    /// percent.
    var heightSetting: CGFloat = 1 {
        didSet { updateState() }
    }

    private static let step: CGFloat = 0.05
    private static let outlineInset: CGFloat = 3
    private static let veil = KeyboardTheme.dynamic(light: UIColor(rgb: 0xD1D3D9).withAlphaComponent(0.5), dark: UIColor(white: 0.08, alpha: 0.5))

    private let resetButton = button(String(localized: "Reset"), weight: .regular)
    private let doneButton = button(String(localized: "Done"), weight: .semibold)
    private let area = HeightArea()
    private let outline = UIView()
    private let grabber = UIView()
    private var currentDrag: HeightDrag?

    override init(frame: CGRect) {
        super.init(frame: frame)
        area.backgroundColor = Self.veil
        area.onStep = { [weak self] direction in
            guard let self else { return }
            ask(heightSetting + direction * Self.step)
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
        resetButton.addAction(UIAction { [weak self] _ in self?.ask(1) }, for: .primaryActionTriggered)
        doneButton.addAction(UIAction { [weak self] _ in self?.onDone?() }, for: .primaryActionTriggered)
        addSubview(resetButton)
        addSubview(doneButton)
        let pan = SampledPan(target: self, action: #selector(drag))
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

    /// iOS gave the keyboard this height. A drag measures the finger from it once the touches use it.
    func keyboardHeightChanged(to height: CGFloat) {
        currentDrag?.keyboardHeightChanged(to: height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let band = metrics.barHeight
        let resetWidth = resetButton.intrinsicContentSize.width
        let doneWidth = doneButton.intrinsicContentSize.width
        resetButton.frame = CGRect(x: 0, y: 0, width: resetWidth, height: band)
        doneButton.frame = CGRect(x: bounds.width - doneWidth, y: 0, width: doneWidth, height: band)
        area.frame = CGRect(x: 0, y: band, width: bounds.width, height: bounds.height - band)
        outline.frame = area.frame.insetBy(dx: Self.outlineInset, dy: Self.outlineInset)
        grabber.bounds = CGRect(x: 0, y: 0, width: 36, height: 5)
        grabber.center = CGPoint(x: outline.frame.midX, y: outline.frame.minY)
    }

    @objc private func drag(_ pan: SampledPan) {
        switch pan.state {
        case .began:
            // The translation starts where UIKit began the pan, which a fast finger has already passed.
            currentDrag = HeightDrag(
                startY: pan.location(in: self).y - pan.translation(in: self).y,
                keyboardHeight: bounds.height,
                setting: metrics.heightSetting,
                rowsHeight: metrics.appleRowsHeight
            )
            fallthrough
        case .changed:
            if let setting = currentDrag?.setting(after: pan.samples) { ask(setting) }
        default:
            currentDrag = nil
        }
    }

    private func ask(_ value: CGFloat) {
        let setting = KeyboardMetrics.heightSetting(nearest: value)
        guard setting != heightSetting else { return }
        heightSetting = setting
        onHeightSettingChange?()
    }

    private func updateState() {
        area.accessibilityValue = Double(heightSetting).formatted(.percent.precision(.fractionLength(0)))
        resetButton.isEnabled = heightSetting != 1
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

/// A touch's position below the editor's top edge, and its time.
private typealias TouchSample = (y: CGFloat, time: TimeInterval)

/// A drag that moves the keyboard's top edge with the finger.
///
/// A touch is measured from the keyboard's top edge, and iOS moves that edge in the touches later
/// than in the keyboard's bounds: in a fast drag, often not until the finger stops. Then the
/// touches move to one of the heights that the keyboard took, not always the latest. So the drag
/// keeps the heights that the keyboard took since the touches' height, and measures each touch
/// sample from the one that puts the finger nearest to where its speed was taking it.
private struct HeightDrag {
    /// A moving finger gives touch samples closer together than this, so a longer gap is a rest.
    private static let restGap: TimeInterval = 0.025
    /// How much nearer a later height must put the finger before the drag measures from it.
    private static let moveMargin: CGFloat = 0.5

    /// The keyboard height that the last sample was measured from, then the later ones, oldest first.
    private var keyboardHeights: [CGFloat]
    /// The finger's height above the keyboard's bottom edge, and the setting, when the drag began.
    private let start: (finger: CGFloat, setting: CGFloat)
    /// The finger's height and speed at the last touch sample, and the sample's time.
    private var last: (finger: CGFloat, speed: CGFloat, time: TimeInterval)?
    /// The key rows' height at Apple's size, which a setting multiplies.
    private let rowsHeight: CGFloat

    init(startY: CGFloat, keyboardHeight: CGFloat, setting: CGFloat, rowsHeight: CGFloat) {
        keyboardHeights = [keyboardHeight]
        start = (keyboardHeight - startY, setting)
        self.rowsHeight = rowsHeight
    }

    mutating func keyboardHeightChanged(to height: CGFloat) {
        if keyboardHeights.last != height { keyboardHeights.append(height) }
    }

    /// The setting that puts the keyboard's top edge where the finger moved it.
    mutating func setting(after samples: [TouchSample]) -> CGFloat {
        samples.forEach { measure($0) }
        let finger = last?.finger ?? start.finger
        return start.setting + (finger - start.finger) / rowsHeight
    }

    private mutating func measure(_ sample: TouchSample) {
        guard let last else {
            last = (keyboardHeights[0] - sample.y, 0, sample.time)
            return
        }
        let elapsed = sample.time - last.time
        guard elapsed > 0 else { return }
        let moving = elapsed <= Self.restGap
        let expected = moving ? last.finger + last.speed * elapsed : last.finger
        var errors = keyboardHeights.map { abs($0 - sample.y - expected) }
        errors[0] -= Self.moveMargin
        keyboardHeights.removeFirst(errors.indices.min { errors[$0] < errors[$1] } ?? 0)
        let finger = keyboardHeights[0] - sample.y
        self.last = (finger, moving ? (finger - last.finger) / elapsed : 0, sample.time)
    }
}

/// A pan that keeps the samples of its latest touch event, with the ones that iOS coalesced into it.
private final class SampledPan: UIPanGestureRecognizer {
    private(set) var samples: [TouchSample] = []

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch = touches.first {
            samples = (event.coalescedTouches(for: touch) ?? [touch]).map { ($0.location(in: view).y, $0.timestamp) }
        }
        super.touchesMoved(touches, with: event)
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
