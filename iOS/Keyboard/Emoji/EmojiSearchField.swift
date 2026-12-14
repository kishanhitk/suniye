import UIKit

/// Apple's emoji search field, drawn. The keyboard's own keys type into it, so it is not a text
/// field. Sizes, colors and the caret's blink are Apple's on the iPhone 13 mini simulator (iOS 26.4).
final class EmojiSearchField: UIControl {
    static let height: CGFloat = 40
    /// Apple's field keeps this distance from the keyboard's sides.
    static let sideInset: CGFloat = 9

    var onClear: (() -> Void)?

    /// The query. The caret stays at its end.
    var text = "" {
        didSet {
            guard text != oldValue else { return }
            query.text = text
            update()
            restartBlink()
        }
    }

    /// While the user searches, the caret blinks, and the clear button shows when there is text.
    var isSearching = false {
        didSet {
            guard isSearching != oldValue else { return }
            update()
            restartBlink()
        }
    }

    /// Where the query and the placeholder start. The caret starts there too and covers the
    /// placeholder's first letter, as Apple's does.
    private static let textX: CGFloat = 43.4
    fileprivate static let baseline: CGFloat = 79.0 / 3
    private static let caretTop: CGFloat = 9
    private static let caretSize = CGSize(width: 2, height: 22)
    private static let magnifierCenter = CGPoint(x: 28.17, y: 20)
    /// The clear button's center, from the field's trailing edge.
    private static let clearInset: CGFloat = 15.17
    private static let clearCenterY: CGFloat = 20.5
    private static let clearTouchWidth: CGFloat = 36

    private let magnifier = UIImageView()
    private let textArea = UIView()
    private let query = TextLine(color: KeyboardTheme.ink)
    private let placeholder = TextLine(color: SearchColors.secondary)
    private let caret = UIView()
    private let clearButton = UIButton(type: .custom)
    /// VoiceOver reads the whole field as a search field and the clear button apart from it, as Apple's.
    private(set) lazy var fieldElement: UIAccessibilityElement = {
        let element = UIAccessibilityElement(accessibilityContainer: self)
        element.accessibilityLabel = String(localized: "Search Emoji")
        element.accessibilityTraits = .searchField
        return element
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = SearchColors.field
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous

        magnifier.image = UIImage(systemName: "magnifyingglass", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17))
        magnifier.tintColor = SearchColors.secondary
        addSubview(magnifier)

        textArea.clipsToBounds = true
        textArea.isUserInteractionEnabled = false
        addSubview(textArea)
        placeholder.text = String(localized: "Search Emoji")
        textArea.addSubview(placeholder)
        textArea.addSubview(query)
        caret.backgroundColor = SearchColors.caret
        caret.layer.cornerRadius = Self.caretSize.width / 2
        textArea.addSubview(caret)

        clearButton.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17)), for: .normal)
        clearButton.tintColor = SearchColors.clear
        clearButton.accessibilityLabel = String(localized: "Clear text")
        clearButton.addAction(UIAction { [weak self] _ in self?.onClear?() }, for: .touchUpInside)
        addSubview(clearButton)

        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        magnifier.sizeToFit()
        magnifier.center = Self.magnifierCenter
        let clearX = bounds.width - Self.clearInset
        clearButton.frame = CGRect(x: clearX - Self.clearTouchWidth / 2, y: Self.clearCenterY - bounds.height / 2, width: Self.clearTouchWidth, height: bounds.height)
        let areaX = Self.textX - Self.caretSize.width
        textArea.frame = CGRect(x: areaX, y: 0, width: clearButton.frame.minX - areaX, height: bounds.height)
        fieldElement.accessibilityFrameInContainerSpace = bounds
        layoutText()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        restartBlink()
    }

    private func update() {
        placeholder.isHidden = !text.isEmpty
        caret.isHidden = !isSearching
        clearButton.isHidden = !isSearching || text.isEmpty
        fieldElement.accessibilityValue = text.isEmpty ? nil : text
        accessibilityElements = clearButton.isHidden ? [fieldElement] : [fieldElement, clearButton]
        setNeedsLayout()
    }

    /// A query wider than the field moves left, so that its end and the caret stay in view. As
    /// Apple's, the caret centers on the query's end, and an empty field has it at the start.
    private func layoutText() {
        let start = Self.caretSize.width
        let width = query.width
        let room = textArea.bounds.width - Self.caretSize.width
        let x = min(start, room - width)
        query.frame = textArea.bounds
        query.x = x
        placeholder.frame = textArea.bounds
        placeholder.x = start
        let caretX = max(start, x + width - Self.caretSize.width / 2)
        caret.frame = CGRect(x: caretX, y: Self.caretTop, width: Self.caretSize.width, height: Self.caretSize.height)
    }

    /// A change of the query starts the blink again, with the caret on.
    private func restartBlink() {
        caret.layer.removeAnimation(forKey: "blink")
        guard isSearching, window != nil else { return }
        let blink = CAKeyframeAnimation(keyPath: "opacity")
        blink.values = [1, 1, 0, 0, 1]
        blink.keyTimes = [0, 0.52, 0.64, 0.87, 1]
        blink.duration = 1
        blink.repeatCount = .infinity
        caret.layer.add(blink, forKey: "blink")
    }
}

/// One line of 17 pt text in the field. Core Text puts its baseline exactly on Apple's; a UILabel
/// draws it lower than its frame says.
private final class TextLine: UIView {
    private static let font = UIFont.systemFont(ofSize: 17)

    var text = "" {
        didSet {
            guard text != oldValue else { return }
            line = Self.line(text)
            setNeedsDisplay()
        }
    }

    /// Where the line starts.
    var x: CGFloat = 0 {
        didSet {
            if x != oldValue { setNeedsDisplay() }
        }
    }

    var width: CGFloat { CTLineGetTypographicBounds(line, nil, nil, nil) }

    private let color: UIColor
    private var line = TextLine.line("")

    init(color: UIColor) {
        self.color = color
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: TextLine, _: UITraitCollection) in
            view.setNeedsDisplay()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        color.setFill()
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: x, y: EmojiSearchField.baseline)
        CTLineDraw(line, context)
    }

    private static func line(_ text: String) -> CTLine {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }
}

/// Apple's search field colors: black or white at an opacity over the field, which is white at an
/// opacity over the dark keyboard's glass.
enum SearchColors {
    static let field = KeyboardTheme.dynamic(light: UIColor(rgb: 0xEFF1F5), dark: UIColor(white: 1, alpha: 0.13))
    static let secondary = KeyboardTheme.dynamic(light: UIColor(white: 0, alpha: 0.42), dark: UIColor(white: 1, alpha: 0.56))
    static let clear = KeyboardTheme.dynamic(light: UIColor(white: 0, alpha: 0.21), dark: UIColor(white: 1, alpha: 0.31))
    static let caret = UIColor(rgb: 0x0186FC)
    static let noResults = KeyboardTheme.dynamic(light: UIColor(rgb: 0x848D99), dark: UIColor(rgb: 0xA7A7AE))
}
