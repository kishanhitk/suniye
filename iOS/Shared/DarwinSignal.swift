import Foundation

/// A change that the app or the keyboard tells the other process about. The signal carries no
/// data: the data is in the App Group container.
nonisolated enum DarwinSignal: String, CaseIterable, Sendable {
    /// The keyboard added or deleted a transcript.
    case transcriptsChanged = "transcripts-changed"
    /// The app started or ended a dictation of the open-the-app path, or began its text.
    case recordingChanged = "recording-changed"
    /// The app left text for the keyboard, or the keyboard took it.
    case waitingChanged = "waiting-changed"
    /// The keyboard asks the app to end its dictation and keep the text.
    case stopRecording = "stop-recording"
    /// The keyboard asks the app to end its dictation and drop the audio.
    case cancelRecording = "cancel-recording"

    /// Every process on the iPhone can get a Darwin notification. The bundle ID of the app is in
    /// the name, so that Suniye Preview and the App Store app do not get the signals of the other.
    var name: String { "\(BuildIdentity.appBundleIdentifier).\(rawValue)" }

    func post() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name as CFString), nil, nil, true)
    }

    /// The notification that each signal becomes in this process, after `listen`.
    var notification: Notification.Name { Notification.Name(name) }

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
                signal.name as CFString,
                nil,
                .deliverImmediately
            )
        }
    }()
}
