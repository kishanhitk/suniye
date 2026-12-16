import SuniyeTyping
import UIKit

/// Three word cells above the keys, as on iOS, with a divider after each. The cell that the
/// space key applies sits in the middle on a key-colored capsule. A hold on a word that the
/// keyboard can forget shows Remove in its place. With clipboard history on, the bar shows the
/// clipboard button and the newest copy while it has no words.
final class SuggestionBar: UIView {
    /// What the bar shows of the clipboard history.
    struct Clipboard {
        /// The newest copy, which a tap types.
        var offer: Clip?
    }

    var onPick: ((Suggestion) -> Void)?
    var onRemove: ((Suggestion) -> Void)?
    var onClipboard: (() -> Void)?
    var onOffer: ((Clip) -> Void)?

    private var cells: [WordCell] = []
    private var dividers: [UIView] = []
    private var suggestions: [Suggestion] = []
    /// The cell that shows Remove.
    private var removing: Int?
    private lazy var holdHaptic = UIImpactFeedbackGenerator(style: .medium, view: self)
    private let clipboardButton = UIButton(type: .system)
    private let offerButton = OfferButton()
    private var offer: Clip?
    private static let clipboardWidth: CGFloat = 48
    private static let dividerHeight: CGFloat = 70.0 / 3
    fileprivate static let wordFont = UIFont.systemFont(ofSize: 17)

    /// The bottom of the line that the words are drawn on.
    var wordsBottom: CGFloat { bounds.midY + Self.wordFont.lineHeight / 2 }

    override init(frame: CGRect) {
        super.init(frame: frame)
        for index in 0..<3 {
            let cell = WordCell()
            cell.addAction(UIAction { [weak self] _ in self?.tap(index) }, for: .touchUpInside)
            cell.onHold = { [weak self] in self?.hold(index) }
            cell.onRemove = { [weak self] in self?.remove(index) }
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
        clipboardButton.setImage(UIImage(systemName: "clipboard", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15)), for: .normal)
        clipboardButton.tintColor = KeyboardTheme.barIcon
        clipboardButton.accessibilityLabel = String(localized: "Clipboard")
        clipboardButton.addAction(UIAction { [weak self] _ in self?.onClipboard?() }, for: .touchUpInside)
        clipboardButton.isHidden = true
        addSubview(clipboardButton)
        offerButton.addAction(UIAction { [weak self] _ in
            guard let self, let offer else { return }
            onOffer?(offer)
        }, for: .touchUpInside)
        offerButton.isHidden = true
        addSubview(offerButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// - Parameter clipboard: nil while clipboard history is off, and in password and code fields.
    func show(_ suggestions: [Suggestion], clipboard: Clipboard?) {
        let words = Array(suggestions.prefix(3))
        if words != self.suggestions { removing = nil }
        self.suggestions = words
        showWords()
        let shown = words.isEmpty ? clipboard : nil
        clipboardButton.isHidden = shown == nil
        offer = shown?.offer
        offerButton.show(offer)
    }

    /// Puts the word back in place of Remove. A key that goes down calls it.
    func endRemoving() {
        guard removing != nil else { return }
        removing = nil
        showWords()
    }

    private func showWords() {
        for (index, cell) in cells.enumerated() {
            cell.show(index < suggestions.count ? suggestions[index] : nil, removing: index == removing)
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let third = bounds.width / 3
        for (index, cell) in cells.enumerated() {
            cell.frame = CGRect(x: CGFloat(index) * third, y: 0, width: third, height: bounds.height)
        }
        let capsules = Set(suggestions.indices.filter { suggestions[$0].isDefault || $0 == removing })
        for (index, divider) in dividers.enumerated() {
            let x = CGFloat(index + 1) * third
            divider.frame = CGRect(x: x - 0.5, y: (bounds.height - Self.dividerHeight) / 2, width: 1, height: Self.dividerHeight)
            divider.isHidden = capsules.contains(index) || capsules.contains(index + 1) || suggestions.isEmpty
        }
        clipboardButton.frame = CGRect(x: 0, y: 0, width: Self.clipboardWidth, height: bounds.height)
        let offerHeight = min(32, bounds.height - 6)
        let offerWidth = min(offerButton.width(height: offerHeight), bounds.width - Self.clipboardWidth - 8)
        offerButton.frame = CGRect(x: Self.clipboardWidth, y: (bounds.height - offerHeight) / 2, width: max(offerWidth, 0), height: offerHeight)
    }

    /// While Remove shows, a tap on it removes the word, and a tap on another word hides it.
    private func tap(_ index: Int) {
        guard index < suggestions.count else { return }
        guard let removing else {
            onPick?(suggestions[index])
            return
        }
        if index == removing {
            remove(index)
        } else {
            endRemoving()
        }
    }

    private func hold(_ index: Int) {
        guard index < suggestions.count, suggestions[index].canRemove else { return }
        holdHaptic.impactOccurred()
        removing = index
        showWords()
    }

    private func remove(_ index: Int) {
        guard index < suggestions.count, suggestions[index].canRemove else { return }
        let suggestion = suggestions[index]
        endRemoving()
        onRemove?(suggestion)
        UIAccessibility.post(notification: .announcement, argument: String(localized: "Suggestion removed"))
    }
}

private final class WordCell: UIControl {
    var onHold: (() -> Void)?
    /// VoiceOver's action to remove the word.
    var onRemove: (() -> Void)?
    private let capsule = UIView()
    private let label = UILabel()
    private let trash = UIImageView(image: UIImage(systemName: "trash", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15)))
    private let hold = UILongPressGestureRecognizer()
    private var isDefault = false
    private var removing = false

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
        trash.tintColor = .systemRed
        trash.isHidden = true
        addSubview(capsule)
        addSubview(label)
        addSubview(trash)
        hold.addTarget(self, action: #selector(held))
        addGestureRecognizer(hold)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// - Parameter removing: the cell shows Remove in place of the word.
    func show(_ suggestion: Suggestion?, removing: Bool) {
        self.removing = removing
        isDefault = suggestion?.isDefault ?? false
        isEnabled = suggestion != nil
        let canRemove = suggestion?.canRemove == true && !removing
        hold.isEnabled = canRemove
        trash.isHidden = !removing
        if removing {
            label.text = String(localized: "Remove")
            label.textColor = .systemRed
            accessibilityLabel = label.text
            accessibilityValue = suggestion?.text
        } else {
            label.text = suggestion?.label
            label.textColor = isDefault ? KeyboardTheme.ink : KeyboardTheme.word
            accessibilityLabel = suggestion?.label
            accessibilityValue = nil
        }
        accessibilityElementsHidden = suggestion == nil
        accessibilityCustomActions = canRemove ? [UIAccessibilityCustomAction(name: String(localized: "Remove suggestion")) { [weak self] _ in
            self?.onRemove?()
            return true
        }] : nil
        updateCapsule()
        setNeedsLayout()
    }

    @objc private func held() {
        if hold.state == .began { onHold?() }
    }

    override var isHighlighted: Bool {
        didSet { updateCapsule() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let height = min(38, bounds.height)
        let top = (bounds.height - height) / 2
        capsule.frame = CGRect(x: 3, y: top, width: bounds.width - 6, height: height)
        guard removing else {
            label.frame = CGRect(x: 8, y: top, width: bounds.width - 16, height: height)
            return
        }
        let icon = trash.intrinsicContentSize
        let gap: CGFloat = 5
        let width = min(ceil(label.sizeThatFits(CGSize(width: .greatestFiniteMagnitude, height: height)).width), bounds.width - 16 - icon.width - gap)
        let left = (bounds.width - icon.width - gap - width) / 2
        trash.frame = CGRect(x: left, y: top + (height - icon.height) / 2, width: icon.width, height: icon.height)
        label.frame = CGRect(x: left + icon.width + gap, y: top, width: width, height: height)
    }

    private func updateCapsule() {
        capsule.backgroundColor = isHighlighted ? KeyboardTheme.wordHeld : (isDefault || removing ? KeyboardTheme.key : .clear)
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
