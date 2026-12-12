import UIKit

/// The emoji keyboard: categories side by side in a sideways-scrolling grid, each under its
/// title, with a tab for each category below. Sizes and colors are Apple's on the iPhone 13 mini
/// simulator (iOS 26.4). Apple's emoji search field is not offered.
final class EmojiPanel: UIView {
    var onEmoji: ((String) -> Void)?
    var onDelete: ((_ wholeWord: Bool) -> Void)?
    var onLetters: (() -> Void)?

    private struct Category {
        let title: String
        let tab: TabIcon
        var emoji: [String]
    }

    private struct TabIcon {
        let outline: UIImage?
        /// Apple's dark tabs fill some icons that its light tabs draw as outlines.
        var darkFill: UIImage?

        func image(for traits: UITraitCollection) -> UIImage? {
            traits.userInterfaceStyle == .dark ? darkFill ?? outline : outline
        }
    }

    private static let recentsKey = "emoji.recents"
    /// The top item of the first whole column when the grid last stopped. As Apple's, the emoji
    /// keyboard opens there, also after a restart, and the grid shows it again when the phone
    /// turns. An item, not an offset, because the columns are narrower when the phone is turned.
    private static let columnKey = "emoji.column"
    /// Apple's frequently used emoji before the user picks any, in its order.
    private static let defaultFrequent = [
        "😂", "❤️", "😍", "😒", "👌", "☺️", "😊", "😘", "😭", "😩", "💕", "😔", "😏", "😁", "😳",
        "👍", "✌️", "😉", "😌", "💁", "🙈", "😎", "🎶", "👀", "😑", "😴", "😄", "😜", "😋", "👏",
    ]
    private static let frequentCount = 30

    /// Space before a section's first column.
    private static let sectionInset: CGFloat = 2.85
    /// A title keeps this distance from its section's columns: from the first column's left edge,
    /// and from the last column's right edge when the section's end pushes the title out.
    private static let titleOffset: CGFloat = 9
    /// After a swipe, the grid comes to rest with a column's left edge this far from the left
    /// edge. While its section scrolls, a title stays where it sits when its section rests at its
    /// start; the first section rests at the grid's start.
    private static let restInset: CGFloat = 6.83
    private static let titleBaseline: CGFloat = 21.9
    private static let gridTop: CGFloat = 28.65
    private static let barHeight: CGFloat = 41.5
    private static let tabPitch: CGFloat = 31
    private static let selectionDiameter: CGFloat = 30

    private var categories: [Category] = []
    private let collection: UICollectionView
    private let layout = UICollectionViewFlowLayout()
    private var titles: [UILabel] = []
    private let lettersButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .custom)
    private var tabButtons: [UIButton] = []
    private let selection = UIView()
    private var deleteRepeat: Task<Void, Never>?
    private let store: UserDefaults
    /// The grid takes new recent emoji when the panel hides, so it does not move under the finger.
    private var recentsChanged = false
    private var restoredColumn = false

    init(store: UserDefaults = .standard) {
        self.store = store
        layout.scrollDirection = .horizontal
        layout.minimumInteritemSpacing = 0
        layout.minimumLineSpacing = 0
        layout.sectionInset = UIEdgeInsets(top: 0, left: Self.sectionInset, bottom: 0, right: 11.15)
        collection = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: .zero)
        categories = Self.loadCategories(recents: store.stringArray(forKey: Self.recentsKey) ?? [])

        collection.backgroundColor = .clear
        collection.showsHorizontalScrollIndicator = false
        collection.dataSource = self
        collection.delegate = self
        collection.register(EmojiCell.self, forCellWithReuseIdentifier: EmojiCell.reuseIdentifier)
        addSubview(collection)

        var letters = UIButton.Configuration.plain()
        var title = AttributedString("ABC")
        title.uiKit.font = .systemFont(ofSize: 15)
        letters.attributedTitle = title
        letters.baseForegroundColor = EmojiColors.letters
        letters.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 10.9, bottom: 0, trailing: 0)
        lettersButton.configuration = letters
        lettersButton.contentHorizontalAlignment = .leading
        lettersButton.accessibilityLabel = String(localized: "Letters")
        lettersButton.addAction(UIAction { [weak self] _ in self?.onLetters?() }, for: .touchUpInside)
        addSubview(lettersButton)

        let deleteImage = UIImage(systemName: "delete.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20))
        deleteButton.setImage(deleteImage, for: .normal)
        deleteButton.tintColor = EmojiColors.delete
        deleteButton.accessibilityLabel = String(localized: "Delete")
        deleteButton.addAction(UIAction { [weak self] _ in self?.startDelete() }, for: .touchDown)
        deleteButton.addAction(UIAction { [weak self] _ in self?.stopDelete() }, for: [.touchUpInside, .touchUpOutside, .touchCancel])
        addSubview(deleteButton)

        selection.backgroundColor = EmojiColors.selection
        selection.layer.cornerRadius = Self.selectionDiameter / 2
        selection.isUserInteractionEnabled = false
        addSubview(selection)
        rebuildSections()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (panel: Self, _) in panel.applyTabImages() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let gridHeight = bounds.height - Self.gridTop - Self.barHeight
        // Apple's emoji keyboard: upright, 5 rows with columns 46 pt apart; turned, 3 rows with columns 40 pt apart.
        let turned = traitCollection.verticalSizeClass == .compact
        let rows: CGFloat = turned ? 3 : 5
        // Rounded down so that float error cannot push the last row into a new column.
        let itemSize = CGSize(width: turned ? 40 : 46, height: (gridHeight / rows * 1000).rounded(.down) / 1000)
        let resized = layout.itemSize != itemSize
        if resized { settleFling() }
        collection.frame = CGRect(x: 0, y: Self.gridTop, width: bounds.width, height: gridHeight)
        if resized { layout.itemSize = itemSize }

        let barMidY = bounds.height - Self.barHeight / 2
        let sideWidth = bounds.midX - (CGFloat(tabButtons.count) / 2) * Self.tabPitch
        lettersButton.frame = CGRect(x: 0, y: barMidY - Self.barHeight / 2, width: sideWidth, height: Self.barHeight)
        deleteButton.frame = CGRect(x: bounds.width - sideWidth, y: barMidY - Self.barHeight / 2, width: sideWidth, height: Self.barHeight)
        for (index, button) in tabButtons.enumerated() {
            let midX = bounds.midX + (CGFloat(index) - CGFloat(tabButtons.count - 1) / 2) * Self.tabPitch
            button.frame = CGRect(x: midX - Self.tabPitch / 2, y: barMidY - Self.barHeight / 2, width: Self.tabPitch, height: Self.barHeight)
        }
        collection.layoutIfNeeded()
        if collection.contentSize.width > 0, !restoredColumn || resized {
            restoredColumn = true
            savedItem().map(show)
        }
        layoutTitles()
    }

    func panelWillHide() {
        settleFling()
        stopDelete()
        guard recentsChanged else { return }
        recentsChanged = false
        categories = Self.loadCategories(recents: store.stringArray(forKey: Self.recentsKey) ?? [])
        collection.reloadData()
        rebuildSections()
    }

    func stopDelete() {
        deleteRepeat?.cancel()
        deleteRepeat = nil
    }

    private func remember(_ emoji: String) {
        var recents = store.stringArray(forKey: Self.recentsKey) ?? []
        recents.removeAll { $0 == emoji }
        recents.insert(emoji, at: 0)
        store.set(Array(recents.prefix(Self.frequentCount)), forKey: Self.recentsKey)
        recentsChanged = true
    }

    private func rebuildSections() {
        titles.forEach { $0.removeFromSuperview() }
        titles = categories.map { category in
            let label = UILabel()
            label.font = .systemFont(ofSize: 12, weight: .semibold)
            label.textColor = EmojiColors.title
            label.text = category.title.localizedUppercase
            label.accessibilityTraits = .header
            label.sizeToFit()
            addSubview(label)
            return label
        }
        tabButtons.forEach { $0.removeFromSuperview() }
        tabButtons = categories.enumerated().map { index, category in
            let button = UIButton(type: .custom)
            button.setImage(category.tab.image(for: traitCollection), for: .normal)
            button.accessibilityLabel = category.title
            button.addAction(UIAction { [weak self] _ in self?.scroll(to: index) }, for: .touchUpInside)
            addSubview(button)
            return button
        }
        setNeedsLayout()
    }

    private func applyTabImages() {
        for (button, category) in zip(tabButtons, categories) {
            button.setImage(category.tab.image(for: traitCollection), for: .normal)
        }
    }

    private func scroll(to section: Int) {
        guard section < collection.numberOfSections, collection.numberOfItems(inSection: section) > 0 else { return }
        show(IndexPath(item: 0, section: section))
        saveLeadingItem()
    }

    /// Puts the item's column where a swipe would rest it; the first column stays at the start.
    private func show(_ item: IndexPath) {
        guard let frame = layout.layoutAttributesForItem(at: item)?.frame else { return }
        // Unlike the contentOffset setter, this also stops a fling that is still running.
        collection.setContentOffset(CGPoint(x: clampedOffset(frame.minX - Self.restInset), y: 0), animated: false)
    }

    /// Stops a fling and saves the column on screen. Call it while the layout still matches the offset:
    /// before a turn changes the item size, and before the panel hides.
    private func settleFling() {
        guard collection.isDecelerating else { return }
        collection.setContentOffset(collection.contentOffset, animated: false)
        saveLeadingItem()
    }

    private func leadingItem() -> IndexPath? {
        let offset = collection.contentOffset.x
        let visible = CGRect(origin: CGPoint(x: offset, y: 0), size: collection.bounds.size)
        return layout.layoutAttributesForElements(in: visible)?
            .filter { $0.frame.minX >= offset }
            .min { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }?
            .indexPath
    }

    private func saveLeadingItem() {
        guard let item = leadingItem() else { return }
        store.set([item.section, item.item], forKey: Self.columnKey)
    }

    private func savedItem() -> IndexPath? {
        guard let saved = store.array(forKey: Self.columnKey) as? [Int], saved.count == 2,
              (0..<collection.numberOfSections).contains(saved[0]),
              (0..<collection.numberOfItems(inSection: saved[0])).contains(saved[1])
        else { return nil }
        return IndexPath(item: saved[1], section: saved[0])
    }

    private func clampedOffset(_ x: CGFloat) -> CGFloat {
        min(max(x, 0), max(collection.contentSize.width - collection.bounds.width, 0))
    }

    /// The offset nearest `x` at which a column rests `restInset` from the left edge.
    private func restingOffset(near x: CGFloat) -> CGFloat {
        let width = layout.itemSize.width
        let area = CGRect(x: x + Self.restInset - 2 * width, y: 0, width: 4 * width, height: collection.contentSize.height)
        let lefts = Set((layout.layoutAttributesForElements(in: area) ?? []).map(\.frame.minX))
        let nearest = lefts.map { $0 - Self.restInset }.min { abs($0 - x) < abs($1 - x) }
        return clampedOffset(nearest ?? x)
    }

    /// The section's columns, from the first one's left edge to the last one's right edge, in the
    /// grid's content coordinates.
    private func columnRange(_ section: Int) -> ClosedRange<CGFloat>? {
        let count = section < collection.numberOfSections ? collection.numberOfItems(inSection: section) : 0
        guard count > 0,
              let first = layout.layoutAttributesForItem(at: IndexPath(item: 0, section: section)),
              let last = layout.layoutAttributesForItem(at: IndexPath(item: count - 1, section: section))
        else { return nil }
        return first.frame.minX...last.frame.maxX
    }

    private func layoutTitles() {
        let offset = collection.contentOffset.x
        var selected: Int?
        for (section, label) in titles.enumerated() {
            guard let columns = columnRange(section) else {
                label.isHidden = true
                continue
            }
            let pin = (section == 0 ? Self.sectionInset : Self.restInset) + Self.titleOffset
            let start = columns.lowerBound - offset + Self.titleOffset
            let pushed = columns.upperBound - offset - Self.titleOffset - label.bounds.width
            let x = min(max(start, pin), pushed)
            label.isHidden = x + label.bounds.width < 0 || x > bounds.width
            label.frame.origin = CGPoint(x: x, y: Self.titleBaseline - label.font.ascender)
            // Apple's tab changes when the section's title starts to leave the screen.
            if selected == nil, x >= 0 { selected = section }
        }
        select(selected ?? 0)
    }

    private func select(_ tab: Int) {
        for (index, button) in tabButtons.enumerated() {
            let isSelected = index == tab
            button.tintColor = isSelected ? EmojiColors.selectedTab : EmojiColors.tab
            button.accessibilityTraits = isSelected ? [.button, .selected] : .button
        }
        guard tabButtons.indices.contains(tab) else { return }
        let center = tabButtons[tab].center
        selection.frame = CGRect(x: center.x - Self.selectionDiameter / 2, y: center.y - Self.selectionDiameter / 2, width: Self.selectionDiameter, height: Self.selectionDiameter)
    }

    private func startDelete() {
        stopDelete()
        onDelete?(false)
        deleteRepeat = DeleteRepeat.start { [weak self] wholeWord in self?.onDelete?(wholeWord) }
    }

    private static func tabIcon(for title: String) -> TabIcon {
        switch title {
        case "Smileys & People": symbol("face.smiling", size: 16, dark: "face.smiling.inverse")
        case "Animals & Nature": symbol("teddybear", size: 13, dark: "teddybear.fill")
        case "Food & Drink": symbol("takeoutbag.and.cup.and.straw", size: 13)
        case "Activity": symbol("soccerball", size: 16)
        case "Travel & Places": symbol("car", size: 14)
        case "Objects": symbol("lightbulb", size: 14.5, dark: "lightbulb.fill")
        case "Symbols": TabIcon(outline: symbolsTabImage())
        case "Flags": symbol("flag", size: 15, dark: "flag.fill")
        default: TabIcon(outline: nil)
        }
    }

    private static func symbol(_ name: String, size: CGFloat, dark darkName: String? = nil) -> TabIcon {
        let configuration = UIImage.SymbolConfiguration(pointSize: size)
        var icon = TabIcon(outline: UIImage(systemName: name, withConfiguration: configuration))
        icon.darkFill = darkName.flatMap { UIImage(systemName: $0, withConfiguration: configuration) }
        return icon
    }

    /// Apple's symbols tab shows "〒♪" above "&%", which no SF Symbol has.
    private static func symbolsTabImage() -> UIImage {
        let side: CGFloat = 16
        let lines = [("〒♪", 10.5, -2.5), ("&%", 9.5, 5.8)].map { text, size, top in
            (NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: size), .foregroundColor: UIColor.black]), top)
        }
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            for (line, top) in lines {
                line.draw(at: CGPoint(x: (side - line.size().width) / 2, y: top))
            }
        }
        return image.withRenderingMode(.alwaysTemplate)
    }

    private static func loadCategories(recents: [String]) -> [Category] {
        let frequent = Array((recents + defaultFrequent.filter { !recents.contains($0) }).prefix(frequentCount))
        var result = [Category(title: String(localized: "Frequently used"), tab: symbol("clock", size: 16), emoji: frequent)]
        guard let url = Bundle.main.url(forResource: "emoji", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return result }
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let title = String(parts[0])
            result.append(Category(title: title, tab: tabIcon(for: title), emoji: parts[1].split(separator: " ").map(String.init)))
        }
        return result
    }
}

/// Apple's emoji keyboard colors over the keyboard's glass: black or white at an opacity, except
/// the titles, which are one gray in both modes. Apple blends the tab icons and the selection
/// circle with the glass; the dark values give its colors over a dark app.
private enum EmojiColors {
    static let title = UIColor(rgb: 0xA5A6A9)
    static let tab = KeyboardTheme.dynamic(light: UIColor(white: 0, alpha: 0.5), dark: UIColor(white: 1, alpha: 0.28))
    static let selectedTab = KeyboardTheme.dynamic(light: UIColor(white: 0, alpha: 1), dark: UIColor(white: 1, alpha: 0.47))
    static let selection = KeyboardTheme.dynamic(light: UIColor(rgb: 0xBDC1CA), dark: UIColor(white: 1, alpha: 0.06))
    static let letters = KeyboardTheme.dynamic(light: UIColor(white: 0, alpha: 0.9), dark: UIColor(white: 1, alpha: 0.85))
    static let delete = KeyboardTheme.dynamic(light: UIColor(white: 0, alpha: 0.81), dark: UIColor(white: 1, alpha: 0.72))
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
        layoutTitles()
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        targetContentOffset.pointee.x = restingOffset(near: targetContentOffset.pointee.x)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { saveLeadingItem() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        saveLeadingItem()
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
        label.font = .systemFont(ofSize: 33)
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
