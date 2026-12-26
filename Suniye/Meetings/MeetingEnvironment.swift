import Foundation

/// What the coordinator asks of the app.
@MainActor
protocol MeetingHost: AnyObject {
    /// The microphone that the user picked for dictation; nil for the default.
    var meetingInputDeviceID: String? { get }
    func requestMeetingMicrophoneAccess() async -> Bool
    /// A summary stopped using the model, so Magic Format can load its own
    /// prompt into the model's cache again.
    func meetingSummaryModelIsIdle()
    /// The user asked for a summary again. A hosted model that stopped its
    /// requests after a plan limit can send one again.
    func meetingSummaryAskedAgain() async
    /// A recording that a call card or call detection asked for did not start.
    func meetingCouldNotStart(_ error: Error)
    /// Ends the edit of every text field, so that its save is queued: before
    /// a recording continues a meeting whose page can be open.
    func endMeetingTextEditing()
}

/// What the coordinator needs from the Mac, so that tests can replace it.
struct MeetingEnvironment {
    /// The Mac can record the sound of the other apps.
    var canRecordCallAudio: Bool
    var makeSources: @MainActor (_ preferredInputDeviceID: String?) -> [MeetingTrack: MeetingAudioSource]
    var freeDiskBytes: () -> Int64?
    var callPlaysOnSpeakers: () -> Bool
    var makeMicrophoneUsers: @MainActor () -> MicrophoneUserReading
    var makeCalendar: @MainActor () -> MeetingCalendarReading
    var makeReminders: @MainActor () -> MeetingReminders
    /// Opens a call link in the call app or the browser, or a `mailto:` in
    /// the email app; false when no app opened it.
    var openURL: @MainActor (URL) -> Bool
    /// Puts plain text on the clipboard.
    var copyText: @MainActor (String) -> Void
    var now: () -> Date
    /// A clock that does not jump, for call detection and the recorder.
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var liveCheckInterval: Duration = .seconds(5)
    /// The lock screen shows. After a wake, the meetings wait for the unlock.
    var screenIsLocked: () -> Bool = { false }
    var screenLockCheckInterval: Duration = .seconds(1)
    /// The calendar is read again this often, and when it changes.
    var calendarRefreshInterval: Duration = .seconds(30)
    /// A recording stops after this much recorded time with no speech.
    var speechlessLimit: TimeInterval = 15 * 60
    var makeSpeechDetector: @Sendable () throws -> SpeechDetecting = { try SpeechDetector.bundled() }
    var callCardDurations = MeetingCallCard.Durations()
    /// A meeting's Markdown copy is saved this long after the last change.
    var markdownCopyDelay: Duration = .seconds(2)
    var makePlayer: @MainActor (_ audioFiles: [URL]) throws -> MeetingAudioPlayer = { try MeetingTrackPlayers(urls: $0) }
}

/// Where the call plays, for the echo filter.
enum MeetingCallOutput {
    /// 'hdpn': the headphone jack of a built-in output device.
    static let headphonesDataSource: UInt32 = 0x6864_706E

    /// Bluetooth output, and the headphone jack, count as headphones. Built-in
    /// speakers, displays and USB devices count as speakers: a USB device can
    /// be a headset or a speaker, and a wrong "speakers" only lets the filter
    /// drop a line that repeats the call.
    static func playsOnSpeakers(transport: AudioDeviceTransport, dataSource: UInt32?) -> Bool {
        if transport.isBluetooth {
            return false
        }
        if transport == .builtIn {
            return dataSource != headphonesDataSource
        }
        return true
    }
}
