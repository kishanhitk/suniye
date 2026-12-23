import UIKit

/// What the keyboard's panels share, as Apple's emoji keyboard draws them.
enum PanelControls {
    /// The row along the bottom, with the ABC button.
    static let barHeight: CGFloat = 41.5
    /// Section titles: one gray in both modes.
    private static let titleColor = UIColor(rgb: 0xA5A6A9)

    /// The ABC button, which goes back to the letters.
    static func lettersButton() -> UIButton {
        let button = UIButton(type: .system)
        var configuration = UIButton.Configuration.plain()
        var title = AttributedString("ABC")
        title.uiKit.font = .systemFont(ofSize: 15)
        configuration.attributedTitle = title
        configuration.baseForegroundColor = KeyboardTheme.dynamic(light: UIColor(white: 0, alpha: 0.9), dark: UIColor(white: 1, alpha: 0.85))
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 10.9, bottom: 0, trailing: 0)
        button.configuration = configuration
        button.contentHorizontalAlignment = .leading
        button.accessibilityLabel = String(localized: "Letters")
        return button
    }

    /// A section title, in capitals as Apple's.
    static func styleTitle(_ label: UILabel, _ title: String) {
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = titleColor
        label.text = title.localizedUppercase
        label.accessibilityTraits = .header
    }
}
