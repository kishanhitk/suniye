import os
import SwiftUI

@main
struct SuniyeApp: App {
    /// Nil only in a build without the App Group.
    private let installer: NanoInstaller? = {
        guard let store = NanoStore() else {
            Logger(subsystem: "dev.suniye.ios", category: "nano-install").error("No App Group container, so Nano does not download")
            return nil
        }
        return NanoInstaller(store: store)
    }()

    var body: some Scene {
        WindowGroup {
            KeyboardSetupView(installer: installer)
        }
        .backgroundTask(.urlSession(NanoInstaller.sessionIdentifier)) { [installer] in
            await installer?.handleBackgroundEvents()
        }
    }
}
