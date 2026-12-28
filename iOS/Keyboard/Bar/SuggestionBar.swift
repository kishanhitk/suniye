import SuniyeTyping
import UIKit

/// Three word cells above the keys, as on iOS, with a divider after each. The cell that the
/// space key applies sits in the middle on a key-colored capsule. While it has no words, the bar
/// shows the button of the history panel, and the newest copy with clipboard history on.
final class SuggestionBar: UIView {
    /// What the bar shows of the history panel.
    struct History {
        /// The tab that the button opens.
        var tab: HistoryPanel.Tab
        /// The newest copy, which a tap types.
        var offer: Clip?
    }

    var onPick: ((Suggestion) -> Void)?
    var onHistory: (() -> Void)?
    var onOffer: ((Clip) -> Void)?

    private var cells: [WordCell] = []
    private var dividers: [UIView] = []
    private var suggestions: [Suggestion] = []
    private let historyButton = UIButton(type: .system)
    private var historyTab: HistoryPanel.Tab?
    private let offerButton = OfferButton()
    private var offer: Clip?
    private static let historyWidth: CGFloat = 48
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
        historyButton.tintColor = KeyboardTheme.barIcon
        historyButton.addAction(UIAction { [weak self] _ in self?.onHistory?() }, for: .touchUpInside)
        historyButton.isHidden = true
        addSubview(historyButton)
        offerButton.addAction(UIAction { [weak self] _ in
            guard let self, let offer else { return }
            onOffer?(offer)
        }, for: .touchUpInside)
        offerButton.isHidden = true
        addSubview(offerButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// - Parameter history: nil without Full Access, and in password and code fields.
    func show(_ suggestions: [Suggestion], history: History?) {
        self.suggestions = Array(suggestions.prefix(3))
        for (index, cell) in cells.enumerated() {
            let suggestion = index < self.suggestions.count ? self.suggestions[index] : nil
            cell.show(suggestion)
        }
        let shown = self.suggestions.isEmpty ? history : nil
        historyButton.isHidden = shown == nil
        if let tab = shown?.tab, tab != historyTab {
            historyTab = tab
            historyButton.setImage(UIImage(systemName: tab.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15)), for: .normal)
            historyButton.accessibilityLabel = tab.title
        }
        offer = shown?.offer
        offerButton.show(offer)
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
        historyButton.frame = CGRect(x: 0, y: 0, width: Self.historyWidth, height: bounds.height)
        let offerHeight = min(32, bounds.height - 6)
        let offerWidth = min(offerButton.width(height: offerHeight), bounds.width - Self.historyWidth - 8)
        offerButton.frame = CGRect(x: Self.historyWidth, y: (bounds.height - offerHeight) / 2, width: max(offerWidth, 0), height: offerHeight)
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

/// The newest copy on a key-colored capsule, on one line.
private final class OfferButton: UIControl {
    private let capsule = UIView()
    private let label = UILabel()
    private static let padding: CGFloat = 13

    override init(frame: CGRect) {
        super.init(frame: frame)
        capsule.isUserInteractionEnabled = false
        capsule.backgroundColor = KeyboardTheme.key
        capsule.layer.cornerCurve = .continuous
        label.font = .systemFont(ofSize: 15)
        label.textColor = KeyboardTheme.ink
        label.lineBreakMode = .byTruncatingTail
        addSubview(capsule)
        addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = String(localized: "Paste copied text")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ clip: Clip?) {
        isHidden = clip == nil
        // The start of the text is enough for one line, and a long copy would slow the layout.
        let start = clip.map { String($0.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)) } ?? ""
        label.text = start.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        accessibilityValue = label.text
    }

    func width(height: CGFloat) -> CGFloat {
        ceil(label.sizeThatFits(CGSize(width: .greatestFiniteMagnitude, height: height)).width) + 2 * Self.padding
    }

    override var isHighlighted: Bool {
        didSet { capsule.backgroundColor = isHighlighted ? KeyboardTheme.wordHeld : KeyboardTheme.key }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        capsule.frame = bounds
        capsule.layer.cornerRadius = bounds.height / 2
        label.frame = bounds.insetBy(dx: Self.padding, dy: 0)
    }
}
