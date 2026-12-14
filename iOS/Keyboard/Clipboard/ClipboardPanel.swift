import UIKit

/// The clipboard history in place of the bar and the keys: the recent copies, newest first, then
/// the pinned clips. A tap types a clip. A hold shows Pin and Delete on it, and VoiceOver offers
/// them as actions.
final class ClipboardPanel: UIView {
    var onPick: ((Clip) -> Void)?
    var onPin: ((Clip) -> Void)?
    var onUnpin: ((Clip) -> Void)?
    var onDelete: ((Clip) -> Void)?
    var onLetters: (() -> Void)?

    private nonisolated enum Section: Hashable {
        case recent, pinned
    }

    private static let tileHeight: CGFloat = 72
    /// The gap and side margin of the keys when the iPhone is upright.
    private static let gap: CGFloat = 6
    private static let side: CGFloat = 6.5
    private static let minTileWidth: CGFloat = 170
    private static let headerHeight: CGFloat = 30

    private var clips: [Clip.ID: Clip] = [:]
    private var canPin = true
    /// The clip that shows Pin and Delete.
    private var actionsClip: Clip.ID?
    private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
    private var dataSource: UICollectionViewDiffableDataSource<Section, Clip.ID>?
    private let hint = UILabel()
    private let empty = UILabel()
    private let lettersButton = PanelControls.lettersButton()
    private lazy var holdHaptic = UIImpactFeedbackGenerator(style: .medium, view: self)

    override init(frame: CGRect) {
        super.init(frame: frame)
        hint.font = .systemFont(ofSize: 13)
        hint.textColor = KeyboardTheme.word
        hint.textAlignment = .center
        hint.numberOfLines = 0
        hint.text = String(localized: "To save copies without the paste prompt, set Settings > Apps > Suniye > Paste from Other Apps to Allow.")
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
        empty.text = String(localized: "Text you copy shows here for 1 hour.\nHold an item to pin it.")
        addSubview(empty)

        lettersButton.addAction(UIAction { [weak self] _ in self?.onLetters?() }, for: .touchUpInside)
        addSubview(lettersButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ history: ClipboardHistory) {
        let recent = history.recent
        let pinned = history.pinned
        clips = Dictionary(uniqueKeysWithValues: (recent + pinned).map { ($0.id, $0) })
        canPin = history.canPin
        if let actionsClip, clips[actionsClip] == nil {
            self.actionsClip = nil
        }
        guard let dataSource else { return }
        let shown = Set(dataSource.snapshot().itemIdentifiers)
        var snapshot = NSDiffableDataSourceSnapshot<Section, Clip.ID>()
        for (section, list) in [(Section.recent, recent), (.pinned, pinned)] where !list.isEmpty {
            snapshot.appendSections([section])
            snapshot.appendItems(list.map(\.id), toSection: section)
        }
        // A clip that stays can change: pinned, or unpinned.
        snapshot.reconfigureItems(snapshot.itemIdentifiers.filter(shown.contains))
        dataSource.apply(snapshot, animatingDifferences: window != nil)
        empty.isHidden = !clips.isEmpty
        hint.isHidden = history.access != .asks
        setNeedsLayout()
    }

    func endActions() {
        setActions(nil)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let barTop = bounds.height - PanelControls.barHeight
        var top: CGFloat = 8
        if !hint.isHidden {
            let width = bounds.width - 32
            let height = ceil(hint.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
            hint.frame = CGRect(x: 16, y: top, width: width, height: height)
            top = hint.frame.maxY + 8
        }
        collection.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(barTop - top, 0))
        empty.frame = collection.frame.insetBy(dx: 24, dy: 0)
        lettersButton.frame = CGRect(x: 0, y: barTop, width: 88, height: PanelControls.barHeight)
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
            if self?.dataSource?.sectionIdentifier(for: index) == .pinned {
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

    private func makeDataSource() -> UICollectionViewDiffableDataSource<Section, Clip.ID> {
        let cells = UICollectionView.CellRegistration<ClipCell, Clip.ID> { [weak self] cell, _, id in
            guard let self, let clip = clips[id] else { return }
            cell.show(clip, actions: actionsClip == id, canPin: canPin)
            cell.onPin = { [weak self] in
                self?.setActions(nil)
                if clip.pinned == nil { self?.onPin?(clip) } else { self?.onUnpin?(clip) }
            }
            cell.onDelete = { [weak self] in
                self?.setActions(nil)
                self?.onDelete?(clip)
            }
        }
        let headers = UICollectionView.SupplementaryRegistration<PinnedHeader>(elementKind: UICollectionView.elementKindSectionHeader) { _, _, _ in }
        let dataSource = UICollectionViewDiffableDataSource<Section, Clip.ID>(collectionView: collection) { collection, indexPath, id in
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

    private func setActions(_ id: Clip.ID?) {
        guard id != actionsClip, let dataSource else { return }
        let changed = [actionsClip, id].compactMap { $0 }
        actionsClip = id
        var snapshot = dataSource.snapshot()
        snapshot.reconfigureItems(changed.filter { snapshot.indexOfItem($0) != nil })
        dataSource.apply(snapshot, animatingDifferences: false)
    }
}

extension ClipboardPanel: UICollectionViewDelegate {
    /// A tap while Pin and Delete show closes them.
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        guard actionsClip == nil else {
            setActions(nil)
            return
        }
        guard let id = dataSource?.itemIdentifier(for: indexPath), let clip = clips[id] else { return }
        onPick?(clip)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        setActions(nil)
    }
}

/// A clip: the start of its text on a key-colored tile, or Pin and Delete after a hold.
private final class ClipCell: UICollectionViewCell {
    var onPin: (() -> Void)?
    var onDelete: (() -> Void)?
    private let label = UILabel()
    private let actions = UIStackView()
    private let pinButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)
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

        pinButton.addAction(UIAction { [weak self] _ in self?.onPin?() }, for: .touchUpInside)
        deleteButton.configuration = Self.action(String(localized: "Delete"), symbol: "trash", color: .systemRed)
        deleteButton.addAction(UIAction { [weak self] _ in self?.onDelete?() }, for: .touchUpInside)
        actions.addArrangedSubview(pinButton)
        actions.addArrangedSubview(deleteButton)
        actions.distribution = .fillEqually
        contentView.addSubview(actions)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ clip: Clip, actions showsActions: Bool, canPin: Bool) {
        // Three lines need only the start, and a long copy would slow the layout.
        label.text = String(clip.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        label.isHidden = showsActions
        actions.isHidden = !showsActions
        let pinned = clip.pinned != nil
        let pinTitle = pinned ? String(localized: "Unpin") : String(localized: "Pin")
        pinButton.configuration = Self.action(pinTitle, symbol: pinned ? "pin.slash" : "pin", color: KeyboardTheme.ink)
        pinButton.isEnabled = pinned || canPin
        isAccessibilityElement = !showsActions
        accessibilityLabel = label.text
        var custom = [UIAccessibilityCustomAction(name: String(localized: "Delete")) { [weak self] _ in
            self?.onDelete?()
            return true
        }]
        if pinned || canPin {
            custom.insert(UIAccessibilityCustomAction(name: pinTitle) { [weak self] _ in
                self?.onPin?()
                return true
            }, at: 0)
        }
        accessibilityCustomActions = custom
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

    private static func action(_ title: String, symbol: String, color: UIColor) -> UIButton.Configuration {
        var configuration = UIButton.Configuration.plain()
        configuration.title = title
        configuration.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15))
        configuration.imagePlacement = .top
        configuration.imagePadding = 4
        configuration.baseForegroundColor = color
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = .systemFont(ofSize: 13)
            return attributes
        }
        return configuration
    }
}

private final class PinnedHeader: UICollectionReusableView {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        PanelControls.styleTitle(label, String(localized: "Pinned"))
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.sizeToFit()
        label.frame.origin = CGPoint(x: 11, y: bounds.height - label.bounds.height - 7)
    }
}
