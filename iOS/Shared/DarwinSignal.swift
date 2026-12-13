import Foundation

/// A change that the app or the keyboard tells the other process about. The signal carries no
/// data: the data is in the App Group container.
nonisolated enum DarwinSignal: String, CaseIterable, Sendable {
    /// The keyboard added a transcript.
    case transcriptsChanged = "dev.suniye.ios.transcripts-changed"
    /// The app started or ended a dictation of the open-the-app path, or began its text.
    case recordingChanged = "dev.suniye.ios.recording-changed"
    /// The app left text for the keyboard, or the keyboard took it.
    case waitingChanged = "dev.suniye.ios.waiting-changed"
    /// The keyboard asks the app to end its dictation and keep the text.
    case stopRecording = "dev.suniye.ios.stop-recording"
    /// The keyboard asks the app to end its dictation and drop the audio.
    case cancelRecording = "dev.suniye.ios.cancel-recording"

    func post() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(rawValue as CFString), nil, nil, true)
    }

    /// The notification that each signal becomes in this process, after `listen`.
    var notification: Notification.Name { Notification.Name(rawValue) }

    /// Turns every signal into its notification in this process, on the main queue. Only the
    /// first call registers.
    static func listen() {
        _ = registration
    }

    private static let registration: Void = {
        for signal in allCases {
            CFNotificationCenterAddObserver(
                CFNotificationCenterGetDarwinNotifyCenter(),
                nil,
                { _, _, name, _, _ in
                    guard let name else { return }
                    let notification = Notification.Name(name.rawValue as String)
                    DispatchQueue.main.async {
                        NotificationCenter.default.post(name: notification, object: nil)
                    }
                },
                signal.rawValue as CFString,
                nil,
                .deliverImmediately
            )
        }
    }()
}
