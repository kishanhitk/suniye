import UIKit

/// Texts on key-colored tiles, in sections. A tap picks a tile. A hold shows the tile's actions
/// on it, and VoiceOver offers them as actions.
final class HistoryList: UIView {
    struct Action {
        let title: String
        let symbol: String
        var color = KeyboardTheme.ink
        var isEnabled = true
        let run: () -> Void
    }

    struct Tile {
        let id: UUID
        let text: String
        let actions: [Action]
    }

    /// At most one section has no title.
    struct Section {
        var title: String?
        let tiles: [Tile]
    }

    /// Gets the text of the tile.
    var onPick: ((String) -> Void)?

    private static let tileHeight: CGFloat = 72
    /// The gap and side margin of the keys when the iPhone is upright.
    private static let gap: CGFloat = 6
    private static let side: CGFloat = 6.5
    private static let minTileWidth: CGFloat = 170
    private static let headerHeight: CGFloat = 30

    private var tiles: [UUID: Tile] = [:]
    /// The tile that shows its actions.
    private var actionsTile: UUID?
    private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
    /// A section's identifier is its title, or the empty string.
    private var dataSource: UICollectionViewDiffableDataSource<String, UUID>?
    private let hint = UILabel()
    private let empty = UILabel()
    private lazy var holdHaptic = UIImpactFeedbackGenerator(style: .medium, view: self)

    /// - Parameters:
    ///   - empty: what the list says when it has no tiles.
    ///   - hint: a note above the tiles, which `show` turns on.
    init(empty emptyText: String, hint hintText: String? = nil) {
        super.init(frame: .zero)
        hint.font = .systemFont(ofSize: 13)
        hint.textColor = KeyboardTheme.word
        hint.textAlignment = .center
        hint.numberOfLines = 0
        hint.text = hintText
        hint.isHidden = true
        addSubview(hint)

        collection.backgroundColor = .clear
        collection.alwaysBounceVertical = true
        // Nothing covers the list's edges, so they get no scroll edge effect.
        collection.topEdgeEffect.isHidden = true
        collection.bottomEdgeEffect.isHidden = true
        collection.delegate = self
        addSubview(collection)
        dataSource = makeDataSource()
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held))
        hold.minimumPressDuration = 0.4
        collection.addGestureRecognizer(hold)

        empty.font = .systemFont(ofSize: 15)
        empty.textColor = KeyboardTheme.word
        empty.textAlignment = .center
        empty.numberOfLines = 0
        empty.text = emptyText
        empty.isHidden = true
        addSubview(empty)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// - Parameter loaded: false while the first read runs, so that the list does not say that
    ///   it is empty.
    func show(_ sections: [Section], showsHint: Bool = false, loaded: Bool = true) {
        let sections = sections.filter { !$0.tiles.isEmpty }
        tiles = Dictionary(uniqueKeysWithValues: sections.flatMap(\.tiles).map { ($0.id, $0) })
        if let actionsTile, tiles[actionsTile] == nil {
            self.actionsTile = nil
        }
        guard let dataSource else { return }
        let shown = Set(dataSource.snapshot().itemIdentifiers)
        var snapshot = NSDiffableDataSourceSnapshot<String, UUID>()
        for section in sections {
            let identifier = section.title ?? ""
            snapshot.appendSections([identifier])
            snapshot.appendItems(section.tiles.map(\.id), toSection: identifier)
        }
        // A tile that stays can change its actions.
        snapshot.reconfigureItems(snapshot.itemIdentifiers.filter(shown.contains))
        dataSource.apply(snapshot, animatingDifferences: window != nil)
        empty.isHidden = !tiles.isEmpty || !loaded
        hint.isHidden = !showsHint
        setNeedsLayout()
    }

    func endActions() {
        setActions(nil)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        var top: CGFloat = 8
        if !hint.isHidden {
            let width = bounds.width - 32
            let height = ceil(hint.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
            hint.frame = CGRect(x: 16, y: top, width: width, height: height)
            top = hint.frame.maxY + 8
        }
        collection.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(bounds.height - top, 0))
        empty.frame = collection.frame.insetBy(dx: 24, dy: 0)
    }

    private func makeLayout() -> UICollectionViewCompositionalLayout {
        UICollectionViewCompositionalLayout { [weak self] index, environment in
            let width = environment.container.effectiveContentSize.width - 2 * Self.side
            let columns = max(2, Int((width + Self.gap) / (Self.minTileWidth + Self.gap)))
            let tileWidth = (width - CGFloat(columns - 1) * Self.gap) / CGFloat(columns)
            let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(widthDimension: .absolute(tileWidth), heightDimension: .fractionalHeight(1)))
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(Self.tileHeight)),
                repeatingSubitem: item,
                count: columns
            )
            group.interItemSpacing = .fixed(Self.gap)
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = Self.gap
            section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: Self.side, bottom: Self.gap, trailing: Self.side)
            if self?.dataSource?.sectionIdentifier(for: index)?.isEmpty == false {
                let header = NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(Self.headerHeight)),
                    elementKind: UICollectionView.elementKindSectionHeader,
                    alignment: .top
                )
                section.boundarySupplementaryItems = [header]
            }
            return section
        }
    }

    private func makeDataSource() -> UICollectionViewDiffableDataSource<String, UUID> {
        let cells = UICollectionView.CellRegistration<TileCell, UUID> { [weak self] cell, _, id in
            guard let self, let tile = tiles[id] else { return }
            cell.show(tile, showsActions: actionsTile == id) { [weak self] action in
                self?.setActions(nil)
                action.run()
            }
        }
        let headers = UICollectionView.SupplementaryRegistration<SectionHeader>(elementKind: UICollectionView.elementKindSectionHeader) { [weak self] header, _, indexPath in
            header.show(self?.dataSource?.sectionIdentifier(for: indexPath.section) ?? "")
        }
        let dataSource = UICollectionViewDiffableDataSource<String, UUID>(collectionView: collection) { collection, indexPath, id in
            collection.dequeueConfiguredReusableCell(using: cells, for: indexPath, item: id)
        }
        dataSource.supplementaryViewProvider = { collection, _, indexPath in
            collection.dequeueConfiguredReusableSupplementary(using: headers, for: indexPath)
        }
        return dataSource
    }

    @objc private func held(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began,
              let indexPath = collection.indexPathForItem(at: gesture.location(in: collection)),
              let id = dataSource?.itemIdentifier(for: indexPath)
        else { return }
        holdHaptic.impactOccurred()
        setActions(id)
    }

    private func setActions(_ id: UUID?) {
        guard id != actionsTile, let dataSource else { return }
        let changed = [actionsTile, id].compactMap { $0 }
        actionsTile = id
        var snapshot = dataSource.snapshot()
        snapshot.reconfigureItems(changed.filter { snapshot.indexOfItem($0) != nil })
        dataSource.apply(snapshot, animatingDifferences: false)
    }
}

extension HistoryList: UICollectionViewDelegate {
    /// A tap while a tile shows its actions closes them.
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        guard actionsTile == nil else {
            setActions(nil)
            return
        }
        guard let id = dataSource?.itemIdentifier(for: indexPath), let tile = tiles[id] else { return }
        onPick?(tile.text)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        setActions(nil)
    }
}

/// A tile: the start of its text, or its actions after a hold.
private final class TileCell: UICollectionViewCell {
    private let label = UILabel()
    private let actions = UIStackView()
    private static let inset = UIEdgeInsets(top: 9, left: 11, bottom: 9, right: 11)

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = KeyboardTheme.key
        contentView.layer.cornerRadius = 10
        contentView.layer.cornerCurve = .continuous
        label.font = .systemFont(ofSize: 15)
        label.textColor = KeyboardTheme.ink
        label.numberOfLines = 3
        label.lineBreakMode = .byTruncatingTail
        contentView.addSubview(label)
        actions.distribution = .fillEqually
        contentView.addSubview(actions)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ tile: HistoryList.Tile, showsActions: Bool, run: @escaping (HistoryList.Action) -> Void) {
        // Three lines need only the start, and a long text would slow the layout.
        label.text = String(tile.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        label.isHidden = showsActions
        actions.isHidden = !showsActions
        actions.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if showsActions {
            for action in tile.actions {
                let button = UIButton(configuration: Self.configuration(action), primaryAction: UIAction { _ in run(action) })
                button.isEnabled = action.isEnabled
                actions.addArrangedSubview(button)
            }
        }
        isAccessibilityElement = !showsActions
        accessibilityLabel = label.text
        accessibilityCustomActions = tile.actions.filter(\.isEnabled).map { action in
            UIAccessibilityCustomAction(name: action.title) { _ in
                run(action)
                return true
            }
        }
    }

    override var isHighlighted: Bool {
        didSet { contentView.backgroundColor = isHighlighted && actions.isHidden ? KeyboardTheme.keyHeld : KeyboardTheme.key }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let area = contentView.bounds.inset(by: Self.inset)
        let fitted = label.sizeThatFits(area.size)
        label.frame = CGRect(x: area.minX, y: area.minY, width: area.width, height: min(fitted.height, area.height))
        actions.frame = contentView.bounds
    }

    private static func configuration(_ action: HistoryList.Action) -> UIButton.Configuration {
        var configuration = UIButton.Configuration.plain()
        configuration.title = action.title
        configuration.image = UIImage(systemName: action.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15))
        configuration.imagePlacement = .top
        configuration.imagePadding = 4
        configuration.baseForegroundColor = action.color
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = .systemFont(ofSize: 13)
            return attributes
        }
        return configuration
    }
}

private final class SectionHeader: UICollectionReusableView {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ title: String) {
        PanelControls.styleTitle(label, title)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.sizeToFit()
        label.frame.origin = CGPoint(x: 11, y: bounds.height - label.bounds.height - 7)
    }
}
