import SwiftUI

@MainActor
let sharedAppState = AppState(startServices: ProcessInfo.processInfo.shouldStartRuntimeServices)

@main
struct SuniyeApp: App {
    @NSApplicationDelegateAdaptor(AppLaunchDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
        .commands {
            TextEditingCommands()

            // Replaces the item of the empty Settings scene above: Settings is
            // part of the main window.
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    sharedAppState.openMainWindow(at: .settings())
                }
                .keyboardShortcut(",", modifiers: .command)

                Button("Search Settings") {
                    sharedAppState.openMainWindow(at: .settingsSearch)
                }
                .keyboardShortcut("k", modifiers: .command)
            }

            CommandGroup(after: .appInfo) {
                if sharedAppState.isUpdateReadyToInstall {
                    Button("Restart to Update") {
                        sharedAppState.restartToUpdate()
                    }
                    .disabled(!sharedAppState.canRestartToUpdate)
                } else if sharedAppState.updatesEnabled {
                    Button("Check for Updates…") {
                        sharedAppState.checkForUpdates()
                    }
                    .disabled(!sharedAppState.canCheckForUpdates)
                }
            }

            CommandGroup(after: .help) {
                Button("Report a Problem…") {
                    sharedAppState.openIssueReportWindow()
                }
                .keyboardShortcut("/", modifiers: [.command, .shift])
            }
        }
    }
}

extension ProcessInfo {
    var isRunningUnderXCTest: Bool {
        environment["XCTestConfigurationFilePath"] != nil
    }

    /// Started by one of the `scripts/e2e_*.sh` scripts.
    var isRunningEndToEndScript: Bool {
        CommandLine.arguments.contains { $0.hasPrefix("--e2e-") }
    }

    var shouldStartUpdateController: Bool {
        if isRunningUnderXCTest {
            return false
        }

        return !isRunningEndToEndScript
    }

    var shouldStartRuntimeServices: Bool {
        if isRunningUnderXCTest {
            return false
        }

        let args = Set(CommandLine.arguments)
        if args.contains("--e2e-llm-success") || args.contains("--e2e-llm-fallback") {
            return false
        }

        return true
    }
}
