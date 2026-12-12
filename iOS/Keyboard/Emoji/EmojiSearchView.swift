import UIKit

/// Apple's emoji search above the letter keys: the field, and below it one row of results that
/// scrolls sideways. With an empty query, the row shows the frequently used emoji.
final class EmojiSearchView: UIView {
    var onPick: ((String) -> Void)?
    let field = EmojiSearchField()

    static let resultsTop: CGFloat = 46
    static let resultsHeight: CGFloat = 41
    static var height: CGFloat { resultsTop + resultsHeight }
    private static let cellWidth: CGFloat = 43
    private static let cellGap: CGFloat = 10
    private static let rowInset: CGFloat = 8
    /// Apple's results show larger emoji than its panel's grid.
    private static let emojiSize: CGFloat = 38

    private let layout = UICollectionViewFlowLayout()
    private let results: UICollectionView
    private let noResults = UILabel()
    private var emoji: [String] = []

    override init(frame: CGRect) {
        layout.scrollDirection = .horizontal
        layout.itemSize = CGSize(width: Self.cellWidth, height: Self.resultsHeight)
        layout.minimumLineSpacing = Self.cellGap
        layout.minimumInteritemSpacing = 0
        layout.sectionInset = UIEdgeInsets(top: 0, left: Self.rowInset, bottom: 0, right: Self.rowInset)
        results = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: frame)
        field.isSearching = true
        addSubview(field)
        results.backgroundColor = .clear
        results.showsHorizontalScrollIndicator = false
        results.dataSource = self
        results.delegate = self
        results.register(EmojiCell.self, forCellWithReuseIdentifier: EmojiCell.reuseIdentifier)
        addSubview(results)
        noResults.text = String(localized: "No Results")
        noResults.font = .systemFont(ofSize: 20)
        noResults.textColor = SearchColors.noResults
        noResults.textAlignment = .center
        noResults.isHidden = true
        addSubview(noResults)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        field.frame = CGRect(x: EmojiSearchField.sideInset, y: 0, width: bounds.width - 2 * EmojiSearchField.sideInset, height: EmojiSearchField.height)
        let row = CGRect(x: 0, y: Self.resultsTop, width: bounds.width, height: Self.resultsHeight)
        results.frame = row
        noResults.frame = row
    }

    /// Shows the query and its results, from the first result.
    func show(query: String, results emoji: [String]) {
        field.text = query
        self.emoji = emoji
        results.reloadData()
        results.setContentOffset(.zero, animated: false)
        noResults.isHidden = !emoji.isEmpty
    }
}

extension EmojiSearchView: UICollectionViewDataSource, UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        emoji.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: EmojiCell.reuseIdentifier, for: indexPath)
        if let cell = cell as? EmojiCell {
            cell.pointSize = Self.emojiSize
            cell.emoji = emoji[indexPath.item]
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        onPick?(emoji[indexPath.item])
    }
}
