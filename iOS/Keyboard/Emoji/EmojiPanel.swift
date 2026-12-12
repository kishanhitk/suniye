import UIKit

/// The emoji keyboard: a sideways-scrolling grid by category, with recent emoji first.
final class EmojiPanel: UIView {
    var onEmoji: ((String) -> Void)?
    var onDelete: ((_ wholeWord: Bool) -> Void)?
    var onLetters: (() -> Void)?

    private struct Category {
        let title: String
        let symbol: String
        var emoji: [String]
    }

    private static let recentsKey = "emoji.recents"
    private static let recentsLimit = 32

    private var categories: [Category] = []
    private let titleLabel = UILabel()
    private let collection: UICollectionView
    private let layout = UICollectionViewFlowLayout()
    private let tabs = UIStackView()
    private var tabButtons: [UIButton] = []
    private let lettersButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)
    private var deleteRepeat: Task<Void, Never>?
    private let store: UserDefaults
    /// The grid takes new recent emoji when the panel hides, so it does not move under the finger.
    private var recentsChanged = false

    init(store: UserDefaults = .standard) {
        self.store = store
        layout.scrollDirection = .horizontal
        layout.minimumInteritemSpacing = 0
        layout.minimumLineSpacing = 0
        layout.sectionInset = UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 12)
        collection = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: .zero)
        categories = Self.loadCategories(recents: store.stringArray(forKey: Self.recentsKey) ?? [])

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = KeyboardTheme.secondary
        addSubview(titleLabel)

        collection.backgroundColor = .clear
        collection.showsHorizontalScrollIndicator = false
        collection.dataSource = self
        collection.delegate = self
        collection.register(EmojiCell.self, forCellWithReuseIdentifier: EmojiCell.reuseIdentifier)
        addSubview(collection)

        lettersButton.setTitle("ABC", for: .normal)
        lettersButton.titleLabel?.font = KeyboardTheme.font(size: 16, cssWeight: 450)
        lettersButton.tintColor = KeyboardTheme.ink
        lettersButton.accessibilityLabel = String(localized: "Letters")
        lettersButton.addAction(UIAction { [weak self] _ in self?.onLetters?() }, for: .touchUpInside)
        addSubview(lettersButton)

        let deleteImage = UIImage(systemName: "delete.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18))
        deleteButton.setImage(deleteImage, for: .normal)
        deleteButton.tintColor = KeyboardTheme.ink
        deleteButton.accessibilityLabel = String(localized: "Delete")
        deleteButton.addAction(UIAction { [weak self] _ in self?.startDelete() }, for: .touchDown)
        deleteButton.addAction(UIAction { [weak self] _ in self?.stopDelete() }, for: [.touchUpInside, .touchUpOutside, .touchCancel])
        addSubview(deleteButton)

        tabs.axis = .horizontal
        tabs.distribution = .fillEqually
        addSubview(tabs)
        rebuildTabs()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bottomBar: CGFloat = 40
        titleLabel.frame = CGRect(x: 12, y: 8, width: bounds.width - 24, height: 18)
        let gridTop: CGFloat = 30
        let gridHeight = bounds.height - gridTop - bottomBar
        collection.frame = CGRect(x: 0, y: gridTop, width: bounds.width, height: gridHeight)
        // Apple's emoji keyboard: upright, 5 rows with columns 46 pt apart; turned, 3 rows with columns 40 pt apart.
        let turned = traitCollection.verticalSizeClass == .compact
        layout.itemSize = CGSize(width: turned ? 40 : 46, height: floor(gridHeight / (turned ? 3 : 5)))
        lettersButton.frame = CGRect(x: 4, y: bounds.height - bottomBar, width: 52, height: bottomBar)
        deleteButton.frame = CGRect(x: bounds.width - 52, y: bounds.height - bottomBar, width: 48, height: bottomBar)
        tabs.frame = CGRect(x: 56, y: bounds.height - bottomBar, width: bounds.width - 112, height: bottomBar)
        updateTitle()
    }

    func panelWillHide() {
        stopDelete()
        guard recentsChanged else { return }
        recentsChanged = false
        categories = Self.loadCategories(recents: store.stringArray(forKey: Self.recentsKey) ?? [])
        collection.reloadData()
        collection.layoutIfNeeded()
        rebuildTabs()
    }

    private func remember(_ emoji: String) {
        var recents = store.stringArray(forKey: Self.recentsKey) ?? []
        recents.removeAll { $0 == emoji }
        recents.insert(emoji, at: 0)
        store.set(Array(recents.prefix(Self.recentsLimit)), forKey: Self.recentsKey)
        recentsChanged = true
    }

    private func rebuildTabs() {
        tabButtons.forEach { $0.removeFromSuperview() }
        tabButtons = categories.enumerated().map { index, category in
            let button = UIButton(type: .system)
            button.setImage(UIImage(systemName: category.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15)), for: .normal)
            button.tintColor = KeyboardTheme.secondary
            button.accessibilityLabel = category.title
            button.addAction(UIAction { [weak self] _ in self?.scroll(to: index) }, for: .touchUpInside)
            tabs.addArrangedSubview(button)
            return button
        }
        updateTitle()
    }

    private func scroll(to section: Int) {
        guard collection.numberOfSections > section, collection.numberOfItems(inSection: section) > 0 else { return }
        collection.scrollToItem(at: IndexPath(item: 0, section: section), at: .left, animated: false)
        updateTitle()
    }

    private func currentSection() -> Int {
        let probe = CGPoint(x: collection.contentOffset.x + 20, y: collection.bounds.height / 2)
        if let path = collection.indexPathForItem(at: probe) { return path.section }
        return collection.indexPathsForVisibleItems.map(\.section).min() ?? 0
    }

    private func updateTitle() {
        guard !categories.isEmpty else { return }
        let section = currentSection()
        titleLabel.text = categories[section].title
        for (index, button) in tabButtons.enumerated() {
            button.tintColor = index == section ? KeyboardTheme.ink : KeyboardTheme.secondary
        }
    }

    private func startDelete() {
        stopDelete()
        onDelete?(false)
        deleteRepeat = DeleteRepeat.start { [weak self] wholeWord in self?.onDelete?(wholeWord) }
    }

    func stopDelete() {
        deleteRepeat?.cancel()
        deleteRepeat = nil
    }

    private static let symbols = [
        "Smileys & People": "face.smiling", "Animals & Nature": "pawprint", "Food & Drink": "fork.knife",
        "Activity": "basketball", "Travel & Places": "car", "Objects": "lightbulb", "Symbols": "heart", "Flags": "flag",
    ]

    private static func loadCategories(recents: [String]) -> [Category] {
        var result: [Category] = []
        if !recents.isEmpty {
            result.append(Category(title: String(localized: "Frequently used"), symbol: "clock", emoji: recents))
        }
        guard let url = Bundle.main.url(forResource: "emoji", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return result }
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let title = String(parts[0])
            result.append(Category(title: title, symbol: symbols[title] ?? "circle", emoji: parts[1].split(separator: " ").map(String.init)))
        }
        return result
    }
}

extension EmojiPanel: UICollectionViewDataSource, UICollectionViewDelegate {
    func numberOfSections(in collectionView: UICollectionView) -> Int {
        categories.count
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        categories[section].emoji.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: EmojiCell.reuseIdentifier, for: indexPath)
        (cell as? EmojiCell)?.emoji = categories[indexPath.section].emoji[indexPath.item]
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let emoji = categories[indexPath.section].emoji[indexPath.item]
        remember(emoji)
        onEmoji?(emoji)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateTitle()
    }
}

private final class EmojiCell: UICollectionViewCell {
    static let reuseIdentifier = "emoji"
    private let label = UILabel()

    var emoji: String? {
        didSet {
            label.text = emoji
            accessibilityLabel = emoji
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 31.5)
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
