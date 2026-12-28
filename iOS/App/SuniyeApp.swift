import os
import SuniyeAnalytics
import SwiftUI

@main
struct SuniyeApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            AppRoot(model: model)
        }
        .backgroundTask(.urlSession(NanoInstaller.sessionIdentifier)) { [installer = model.installer] in
            await installer?.handleBackgroundEvents()
        }
    }
}

/// What the app's screens share. Built once, at launch.
final class AppModel {
    let analytics: any Analytics
    /// Whether the app runs for the first time. Nil after `recordLaunch()` sent it.
    private var firstLaunch: Bool?
    let library = TranscriptLibrary()
    let speech = SpeechAssets()
    /// Nil only in a build without the App Group.
    let installer: NanoInstaller?
    let dictation: AppDictation
    let recorder: RemoteRecorder

    init() {
        // Before the first view, so that no signal from the keyboard is lost at launch.
        DarwinSignal.listen()
        let store = NanoStore()
        if store == nil {
            Logger(category: "nano-install").error("No App Group container, so Nano does not download")
        }
        let (analytics, firstLaunch) = AppAnalytics.start(setupFinished: UserDefaults.standard.bool(forKey: AppRoot.setupFinishedKey))
        self.analytics = analytics
        self.firstLaunch = firstLaunch
        installer = store.map { NanoInstaller(store: $0, analytics: analytics) }
        dictation = AppDictation(library: library, speech: speech, nano: store.map(AppNano.init), analytics: analytics)
        recorder = RemoteRecorder(dictation: dictation)
    }

    /// Records `app_launch` the first time this process comes to the front. iOS also launches the
    /// app in the background for the model download, and that is not a use of the app.
    func recordLaunch() {
        guard let firstLaunch else { return }
        self.firstLaunch = nil
        analytics.track(AppAnalytics.launch(firstLaunch: firstLaunch, nanoReady: installer?.state == .ready))
    }
}

private struct AppRoot: View {
    static let setupFinishedKey = "setupFinished"

    let model: AppModel
    @AppStorage(AppRoot.setupFinishedKey) private var setupFinished = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var clipboardChangeAtFront = 0

    var body: some View {
        Group {
            if setupFinished {
                TranscriptsView(library: model.library, installer: model.installer)
            } else {
                SetupFlow(library: model.library, installer: model.installer, dictation: model.dictation) {
                    withAnimation(.smooth(duration: 0.35)) { setupFinished = true }
                }
                .transition(.opacity)
            }
        }
        .environment(\.analytics, model.analytics)
        .onOpenURL { url in
            if url == RemoteDictation.recordURL {
                model.recorder.open()
            }
        }
        .task { await model.library.reload() }
        .task { await model.speech.install() }
        .task { await model.installer?.start() }
        .onReceive(NotificationCenter.default.publisher(for: DarwinSignal.transcriptsChanged.notification)) { _ in
            Task { await model.library.reload() }
        }
        .onChange(of: scenePhase, initial: true) { old, phase in
            if phase == .active {
                clipboardChangeAtFront = UIPasteboard.general.changeCount
                AppCopies.appCameToFront()
                Task { await ClipboardStore.removeExpired() }
            } else if old == .active {
                AppCopies.appLeftFront(changeAtFront: clipboardChangeAtFront)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, !model.recorder.isPresented {
                // Only the recorder that the keyboard opens records in the background.
                model.dictation.cancelListening()
            }
            guard phase == .active else { return }
            Task { await model.library.reload() }
            if model.speech.status == .failed {
                Task { await model.speech.install() }
            }
            if let installer = model.installer, case .failed = installer.state {
                Task { await installer.start() }
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active:
                // No send here. The first send waits for the timer or the background, so that Turn
                // off on the first setup screen can still stop it.
                model.recordLaunch()
            case .background:
                let work = BackgroundWork(name: "Analytics")
                Task {
                    await model.analytics.flush()
                    work.end()
                }
            default:
                break
            }
        }
    }
}
