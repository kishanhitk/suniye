import SuniyeTyping
import UIKit

/// Three word cells above the keys, as on iOS, with a divider after each. The cell that the
/// space key applies sits in the middle on a key-colored capsule.
final class SuggestionBar: UIView {
    var onPick: ((Suggestion) -> Void)?

    private var cells: [WordCell] = []
    private var dividers: [UIView] = []
    private var suggestions: [Suggestion] = []
    private static let dividerHeight: CGFloat = 70.0 / 3
    fileprivate static let wordFont = UIFont.systemFont(ofSize: 17)

    /// The bottom of the line that the words are drawn on.
    var wordsBottom: CGFloat { bounds.midY + Self.wordFont.lineHeight / 2 }

    override init(frame: CGRect) {
        super.init(frame: frame)
        for index in 0..<3 {
            let cell = WordCell()
            cell.addAction(UIAction { [weak self] _ in self?.pick(index) }, for: .touchUpInside)
            addSubview(cell)
            cells.append(cell)
        }
        for _ in 0..<3 {
            let divider = UIView()
            divider.backgroundColor = KeyboardTheme.divider
            divider.isUserInteractionEnabled = false
            addSubview(divider)
            dividers.append(divider)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ suggestions: [Suggestion]) {
        self.suggestions = Array(suggestions.prefix(3))
        for (index, cell) in cells.enumerated() {
            let suggestion = index < self.suggestions.count ? self.suggestions[index] : nil
            cell.show(suggestion)
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let third = bounds.width / 3
        for (index, cell) in cells.enumerated() {
            cell.frame = CGRect(x: CGFloat(index) * third, y: 0, width: third, height: bounds.height)
        }
        let highlighted = suggestions.firstIndex { $0.isDefault }
        for (index, divider) in dividers.enumerated() {
            let x = CGFloat(index + 1) * third
            divider.frame = CGRect(x: x - 0.5, y: (bounds.height - Self.dividerHeight) / 2, width: 1, height: Self.dividerHeight)
            let besideHighlight = highlighted.map { index == $0 || index + 1 == $0 } ?? false
            divider.isHidden = besideHighlight || suggestions.isEmpty
        }
    }

    private func pick(_ index: Int) {
        guard index < suggestions.count else { return }
        onPick?(suggestions[index])
    }
}

private final class WordCell: UIControl {
    private let capsule = UIView()
    private let label = UILabel()
    private var isDefault = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        capsule.isUserInteractionEnabled = false
        capsule.layer.cornerRadius = 19
        capsule.layer.cornerCurve = .continuous
        label.font = SuggestionBar.wordFont
        label.textAlignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.8
        addSubview(capsule)
        addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ suggestion: Suggestion?) {
        label.text = suggestion?.label
        isDefault = suggestion?.isDefault ?? false
        isEnabled = suggestion != nil
        accessibilityLabel = suggestion?.label
        accessibilityElementsHidden = suggestion == nil
        label.textColor = isDefault ? KeyboardTheme.ink : KeyboardTheme.word
        updateCapsule()
    }

    override var isHighlighted: Bool {
        didSet { updateCapsule() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let height = min(38, bounds.height)
        let top = (bounds.height - height) / 2
        capsule.frame = CGRect(x: 3, y: top, width: bounds.width - 6, height: height)
        label.frame = CGRect(x: 8, y: top, width: bounds.width - 16, height: height)
    }

    private func updateCapsule() {
        capsule.backgroundColor = isHighlighted ? KeyboardTheme.wordHeld : (isDefault ? KeyboardTheme.key : .clear)
    }
}
