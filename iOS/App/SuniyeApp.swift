import os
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
            Logger(subsystem: "dev.suniye.ios", category: "nano-install").error("No App Group container, so Nano does not download")
        }
        installer = store.map(NanoInstaller.init)
        dictation = AppDictation(library: library, speech: speech, nano: store.map(AppNano.init))
        recorder = RemoteRecorder(dictation: dictation)
    }
}

private struct AppRoot: View {
    let model: AppModel
    @AppStorage("setupFinished") private var setupFinished = false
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
    }
}
