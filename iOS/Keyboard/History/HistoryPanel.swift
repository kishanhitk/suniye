import UIKit

/// The last dictations and the clipboard history in place of the bar and the keys, each on its
/// own tab. The tabs show only when the panel has both.
final class HistoryPanel: UIView {
    enum Tab: String {
        case dictations, clipboard

        var title: String {
            switch self {
            case .dictations: String(localized: "Dictations")
            case .clipboard: String(localized: "Clipboard")
            }
        }

        var symbol: String {
            switch self {
            case .dictations: "clock.arrow.circlepath"
            case .clipboard: "clipboard"
            }
        }
    }

    let dictations = HistoryList(empty: String(localized: "Your dictations show here.\nHold an item to delete it."))
    let clipboard = HistoryList(
        empty: String(localized: "Text you copy shows here for 1 hour.\nHold an item to pin it."),
        hint: String(localized: "To save copies without the paste prompt, set Settings > Apps > Suniye > Paste from Other Apps to Allow.")
    )
    var onLetters: (() -> Void)?
    /// The user changed the tab.
    var onSelect: ((Tab) -> Void)?

    private var tabs: [Tab] = []
    private let lettersButton = PanelControls.lettersButton()
    private let switcher = UISegmentedControl()

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(dictations)
        addSubview(clipboard)
        lettersButton.addAction(UIAction { [weak self] _ in self?.onLetters?() }, for: .touchUpInside)
        addSubview(lettersButton)
        switcher.addAction(UIAction { [weak self] _ in
            guard let self, tabs.indices.contains(switcher.selectedSegmentIndex) else { return }
            onSelect?(tabs[switcher.selectedSegmentIndex])
        }, for: .valueChanged)
        addSubview(switcher)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(tabs: [Tab], selected: Tab) {
        if tabs != self.tabs {
            self.tabs = tabs
            switcher.removeAllSegments()
            for (index, tab) in tabs.enumerated() {
                switcher.insertSegment(withTitle: tab.title, at: index, animated: false)
            }
            switcher.isHidden = tabs.count < 2
            setNeedsLayout()
        }
        switcher.selectedSegmentIndex = tabs.firstIndex(of: selected) ?? UISegmentedControl.noSegment
        endActions()
        dictations.isHidden = selected != .dictations
        clipboard.isHidden = selected != .clipboard
    }

    func endActions() {
        dictations.endActions()
        clipboard.endActions()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let barTop = bounds.height - PanelControls.barHeight
        let list = CGRect(x: 0, y: 0, width: bounds.width, height: max(barTop, 0))
        dictations.frame = list
        clipboard.frame = list
        lettersButton.frame = CGRect(x: 0, y: barTop, width: 88, height: PanelControls.barHeight)
        let size = switcher.sizeThatFits(CGSize(width: bounds.width - 2 * lettersButton.frame.maxX, height: PanelControls.barHeight))
        let width = min(size.width, bounds.width - lettersButton.frame.maxX - 8)
        let height = min(size.height, PanelControls.barHeight - 6)
        let centered = (bounds.width - width) / 2
        switcher.frame = CGRect(x: max(centered, lettersButton.frame.maxX), y: barTop + (PanelControls.barHeight - height) / 2, width: width, height: height)
    }
}

/// The tab that the user opened last, in the keyboard's own defaults.
struct LastHistoryTab {
    private static let key = "history.tab"

    let store: UserDefaults

    var tab: HistoryPanel.Tab? {
        store.string(forKey: Self.key).flatMap(HistoryPanel.Tab.init)
    }

    func save(_ tab: HistoryPanel.Tab) {
        store.set(tab.rawValue, forKey: Self.key)
    }
}
