import AppKit
import OSLog
import SuniyeAnalytics
import SuniyeControl
import SwiftUI

@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    static let shared = MainWindowController()
    private let logger = Logger(subsystem: "dev.suniye.app", category: "window")

    private var window: NSWindow?
    private weak var appState: AppState?

    var hasAttachedSheet: Bool {
        window?.attachedSheet != nil
    }

    private override init() {}

    func show(appState: AppState) {
        self.appState = appState
        NSApp.setActivationPolicy(.regular)

        if let window {
            logger.notice("show existing main window")
            AppLogger.shared.log(.info, "show existing main window")
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
            return
        }
        logger.notice("create main window")
        AppLogger.shared.log(.info, "create main window")

        let content = MainWindowRootView(appState: appState)
            .frame(minWidth: 780, minHeight: 620)

        let host = NSHostingView(rootView: content)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = AppIdentity.current.displayName
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = MainWindowPalette.windowBackgroundNSColor
        window.center()
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = false
        window.delegate = self
        window.contentView = host

        self.window = window

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        AppLogger.shared.log(.info, "main window became key; refreshing permission status")
        appState?.refreshPermissionStatus()
    }

    func windowWillClose(_ notification: Notification) {
        guard appState?.mainWindowWillClose() ?? true else {
            return
        }
        AppLogger.shared.log(.info, "main window closing; reverting activation policy")
        NSApp.setActivationPolicy(.accessory)
    }
}

struct MainWindowRootView: View {
    @Bindable var appState: AppState

    var body: some View {
        Group {
            if appState.activeOnboardingStep != nil {
                OnboardingView(appState: appState)
            } else {
                MainWindowView(appState: appState)
            }
        }
        .background(MainWindowPalette.windowBackground)
    }
}

@MainActor
final class AppLaunchDelegate: NSObject, NSApplicationDelegate {
    private var statusItemController: StatusItemController?
    private var workspaceObservers: [NSObjectProtocol] = []
    /// Serves the suniye command line tool; nil when another copy of this
    /// variant serves it, or it could not start.
    private var controlServer: ControlServer?

    deinit {
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Logger(subsystem: "dev.suniye.app", category: "window").notice("applicationDidFinishLaunching")
        AppLogger.shared.log(.info, "applicationDidFinishLaunching")
        if let helperURL = LlamaServer.locateExecutable() {
            let orphans = LlamaServerChildren.terminateOrphans(of: helperURL)
            if orphans > 0 {
                AppLogger.shared.log(.warning, "stopped \(orphans) llama-server helper(s) left running by an earlier session")
            }
        }
        observeWorkspaceLifecycle()
        if ProcessInfo.processInfo.shouldStartRuntimeServices {
            KeychainService.removePlainTextKeyFiles()
            startControlServer()
        }
        if !ProcessInfo.processInfo.isRunningUnderXCTest {
            sharedAppState.applyAppearance()
            statusItemController = StatusItemController(appState: sharedAppState)
            // The command line tool starts the app in the background.
            if !CommandLine.arguments.contains(ControlProtocol.launchedByToolArgument) {
                MainWindowController.shared.show(appState: sharedAppState)
            }
        }
        if ProcessInfo.processInfo.shouldStartUpdateController {
            sharedAppState.startUpdateController()
        }
        if CommandLine.arguments.contains("--e2e-indicator-smoke") {
            sharedAppState.runIndicatorE2ESmoke()
        }
        if CommandLine.arguments.contains("--e2e-llm-success") || CommandLine.arguments.contains("--e2e-llm-fallback") {
            sharedAppState.runLLME2ESmoke()
        }
        let meetingLive = "--e2e-meeting-live="
        if let argument = CommandLine.arguments.first(where: { $0.hasPrefix(meetingLive) }), let seconds = Int(argument.dropFirst(meetingLive.count)) {
            sharedAppState.runMeetingLiveE2E(seconds: seconds)
        }
        let dictation = "--e2e-dictation="
        if let argument = CommandLine.arguments.first(where: { $0.hasPrefix(dictation) }) {
            let idle = "--e2e-dictation-idle="
            let idleSeconds = CommandLine.arguments.first(where: { $0.hasPrefix(idle) }).flatMap { Int($0.dropFirst(idle.count)) }
            sharedAppState.runDictationE2E(model: String(argument.dropFirst(dictation.count)), idleSeconds: idleSeconds ?? 0)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Logger(subsystem: "dev.suniye.app", category: "window").notice("applicationShouldHandleReopen")
        AppLogger.shared.log(.info, "applicationShouldHandleReopen")
        MainWindowController.shared.show(appState: sharedAppState)
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        AppLogger.shared.log(.info, "applicationDidBecomeActive; refreshing permission status")
        sharedAppState.applicationDidBecomeActive()
        sharedAppState.refreshPermissionStatus()
        sharedAppState.microphone.refreshInputDevices()
        sharedAppState.refreshSystemGlobeKeyAction()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let reply = sharedAppState.terminateReplyForMeeting()
        if reply == .terminateCancel {
            sharedAppState.quitWasCancelled()
        }
        return reply
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Durably enqueue session_end. We do NOT await a flush here — the process
        // may exit first; the atomic on-disk queue means the event (and any
        // unsent events) ship on the next launch.
        sharedAppState.recordAnalyticsSessionEnd()
        // Stats are different: their write is asynchronous with no on-disk
        // queue behind it, so quitting right after a dictation would drop the
        // session the dashboard has already counted.
        sharedAppState.flushDictationStats()
        // The helpers would otherwise outlive the app, models loaded.
        LlamaServerChildren.terminateAll()
        controlServer?.stop()
        // Log lines are written on the logger's queue, and the process exits
        // when this returns: the last ones, such as an E2E result, would be lost.
        AppLogger.shared.flush()
    }

    /// Off under XCTest: a flow test serves its own socket in a temporary folder.
    private func startControlServer() {
        guard let runDirectory = ControlVariant.runDirectory() else {
            AppLogger.shared.log(.error, "command line server not started: no Application Support folder")
            return
        }
        let setup = CommandLineSetup.app
        let router = ControlRouter(appState: sharedAppState, toolPath: setup.toolURL.path)
        let server = ControlServer(
            socketURL: setup.variant.socketURL(in: runDirectory),
            lockURL: setup.variant.lockURL(in: runDirectory)
        ) { line in
            await router.handle(line)
        }
        do {
            switch try server.start() {
            case .serving:
                controlServer = server
                AppLogger.shared.log(.info, "command line server serving")
                setup.refreshStubs()
            case .notOwner:
                AppLogger.shared.log(.warning, "command line server not started: another copy of this app serves it")
            }
        } catch {
            AppLogger.shared.log(.error, "command line server not started: \(error)")
        }
    }

    private func observeWorkspaceLifecycle() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in
                    AppLogger.shared.log(.info, "system will sleep")
                    await sharedAppState.handleSystemWillSleep()
                    await sharedAppState.flushAnalytics()
                }
            },
            center.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in
                    AppLogger.shared.log(.info, "system will power off")
                    sharedAppState.recordAnalyticsSessionEnd()
                    await sharedAppState.flushAnalytics()
                }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in
                    AppLogger.shared.log(.info, "system did wake")
                    sharedAppState.handleSystemDidWake()
                }
            },
        ]
    }
}
