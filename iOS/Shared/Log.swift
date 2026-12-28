import Foundation
import os

extension Logger {
    /// Logs under the bundle that runs the code, the app's or the keyboard's, for code that both
    /// share.
    nonisolated init(category: String) {
        self.init(subsystem: Bundle.main.bundleIdentifier ?? "dev.suniye.ios", category: category)
    }
}
