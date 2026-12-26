import Foundation
import SuniyeTyping

/// Apple's long-press lists for the English keyboard in the user's region, read from the
/// iOS keyboard files.
struct SystemAccents {
    static let current = SystemAccents(region: Locale.current.region?.identifier)

    /// Most specific first: the region's file, the English file, then UIKit's file, which has
    /// the symbol keys.
    private let files: [NSDictionary]

    init(region: String?) {
        let english = "\(SystemFiles.root)/System/Library/TextInput/TextInput_en.bundle"
        let paths = (region.map { ["\(english)/Keyboard-en_\($0).plist"] } ?? []) + [
            "\(english)/Keyboard-en.plist",
            "\(SystemFiles.root)/System/Library/PrivateFrameworks/UIKitCore.framework/Keyboard-default.plist",
        ]
        files = paths.compactMap { NSDictionary(contentsOfFile: $0) }
    }

    /// Lists that Apple's keyboard shows but keeps outside these files, copied from its panels
    /// on iOS 26.4.
    private static let outsideFiles: [String: AccentList] = [
        "=": AccentList(key: "=", strings: "≠ ≈", direction: "left"),
    ]

    /// The characters a long press on `key` offers, or nil for a key without a panel.
    /// `currency` marks the numbers page's currency key. Without the files, the lists are
    /// iOS 26.4's US lists.
    func list(for key: String, currency: Bool) -> AccentList? {
        if !currency, let list = Self.outsideFiles[key] { return list }
        guard !files.isEmpty else { return AccentList.unitedStates[key] }
        let name = (currency ? "UI-Currency-" : "Roman-Accent-") + key
        guard let entry = files.lazy.compactMap({ $0[name] as? [String: Any] }).first,
              let strings = entry["Strings"] as? String, let direction = entry["Direction"] as? String
        else { return nil }
        let list = AccentList(key: key, strings: strings, direction: direction)
        return list.characters.count > 1 ? list : nil
    }
}
