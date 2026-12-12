import UIKit

/// One emoji of the emoji panel's grid or of the search results.
final class EmojiCell: UICollectionViewCell {
    static let reuseIdentifier = "emoji"
    private let label = UILabel()

    var emoji: String? {
        didSet {
            label.text = emoji
            accessibilityLabel = emoji
        }
    }

    var pointSize: CGFloat = 33 {
        didSet {
            if pointSize != oldValue { label.font = .systemFont(ofSize: pointSize) }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: pointSize)
        label.textAlignment = .center
        contentView.addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = contentView.bounds
    }

    override var isHighlighted: Bool {
        didSet {
            contentView.backgroundColor = isHighlighted ? KeyboardTheme.keyHeld : .clear
            contentView.layer.cornerRadius = 8
        }
    }
}
