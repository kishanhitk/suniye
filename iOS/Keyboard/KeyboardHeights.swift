import Foundation

/// Where the keyboard keeps the user's height setting: in its own defaults, because without Full
/// Access it cannot write the App Group.
struct KeyboardHeights {
    private static let key = "keyboard.height.portrait"

    let store: UserDefaults

    var setting: CGFloat {
        guard let stored = store.object(forKey: Self.key) as? Double else { return 1 }
        return KeyboardMetrics.heightSetting(nearest: stored)
    }

    func save(_ setting: CGFloat) {
        store.set(Double(setting), forKey: Self.key)
    }
}
