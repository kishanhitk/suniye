import UIKit

/// Which copy the user made in the Suniye app. iOS lets the keyboard read such a copy without the
/// paste prompt, so a read of it shows nothing about the user's Paste from Other Apps setting.
nonisolated enum AppCopies {
    private static let inFrontKey = "clipboardAppInFront"
    private static let lastCopyKey = "clipboardAppLastCopy"

    /// While the app is in front, the keyboard can show only in the app.
    static func appCameToFront() {
        AppGroup.defaults?.set(true, forKey: inFrontKey)
    }

    /// - Parameter change: the clipboard's change count when the app came to the front. A different
    ///   count now means that the user made the last copy in the app.
    static func appLeftFront(changeAtFront change: Int) {
        let defaults = AppGroup.defaults
        let now = UIPasteboard.general.changeCount
        if now != change {
            defaults?.set(now, forKey: lastCopyKey)
        }
        defaults?.set(false, forKey: inFrontKey)
    }

    /// Also true while the app is in front, and when the App Group is out of reach.
    static func madeInApp(_ change: Int) -> Bool {
        guard let defaults = AppGroup.defaults else { return true }
        return defaults.bool(forKey: inFrontKey) || defaults.object(forKey: lastCopyKey) as? Int == change
    }
}
