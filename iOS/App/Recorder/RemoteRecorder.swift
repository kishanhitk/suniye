import Foundation

/// The open-the-app path in the app: it records when the keyboard opens
/// `RemoteDictation.recordURL`, goes on in the background after the user goes back, tells the
/// keyboard how far it is, and leaves the text for the keyboard to insert.
final class RemoteRecorder {
    private(set) var isPresented = false
    let dictation: AppDictation
    private let window = RecorderWindow()
    private var observers: [any NSObjectProtocol] = []
    private var heartbeat: Task<Void, Never>?
    /// When the dictation that runs started to listen.
    private var since = Date.now

    init(dictation: AppDictation) {
        self.dictation = dictation
    }

    /// Starts a new dictation, also over the text of the last one. A dictation that runs goes on.
    func open() {
        if isPresented {
            guard !dictation.isBusy else { return }
        } else {
            isPresented = true
            dictation.onChange = { [weak self] state in self?.report(state) }
            observers = [
                observe(.stopRecording) { $0.done() },
                observe(.cancelRecording) { $0.close() },
            ]
            window.show(self)
        }
        RemoteDictation.setWaiting(nil)
        dictation.cancel()
        Task { await dictation.start(for: .keyboard) }
    }

    func done() {
        Task { await dictation.stop() }
    }

    func close() {
        guard isPresented else { return }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        // The dictation reports its end to the keyboard before the recorder stops listening.
        dictation.cancel()
        dictation.onChange = nil
        isPresented = false
        window.hide()
    }

    private func observe(_ signal: DarwinSignal, _ action: @escaping @MainActor @Sendable (RemoteRecorder) -> Void) -> any NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: signal.notification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                action(self)
            }
        }
    }

    private func report(_ state: AppDictation.State) {
        switch state {
        case .listening(let since):
            self.since = since
            beat(RemoteDictation.Recording(phase: .recording, since: since))
        case .transcribing:
            beat(RemoteDictation.Recording(phase: .transcribing, since: since))
        case .formatting:
            beat(RemoteDictation.Recording(phase: .formatting, since: since))
        case .done(let transcript):
            stopHeartbeat()
            RemoteDictation.setWaiting(RemoteDictation.Waiting(id: transcript.id, text: transcript.text, date: transcript.date))
            RemoteDictation.setRecording(nil)
        case .ready, .starting, .failed:
            stopHeartbeat()
            RemoteDictation.setRecording(nil)
        }
    }

    /// Writes the record now and again every heartbeat, so that the keyboard can tell a working
    /// app from one that ended.
    private func beat(_ recording: RemoteDictation.Recording) {
        RemoteDictation.setRecording(recording)
        heartbeat?.cancel()
        heartbeat = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: RemoteDictation.heartbeat)
                guard !Task.isCancelled else { return }
                RemoteDictation.setRecording(recording)
            }
        }
    }

    private func stopHeartbeat() {
        heartbeat?.cancel()
        heartbeat = nil
    }
}
