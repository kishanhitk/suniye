import AppKit
import Foundation
import SuniyeAnalytics
@testable import Suniye

/// Keeps the events the app tracks.
final class SpyAnalytics: Analytics, @unchecked Sendable {
    private(set) var trackedEvents: [AnalyticsEvent] = []

    func track(_ event: AnalyticsEvent) { trackedEvents.append(event) }
    func setEnabled(_ enabled: Bool) {}
    func flush() async {}
    func start() {}
    func stop() {}
    func recordSessionEnd(cleanExit: Bool) {}
    func endSession(cleanExit: Bool) async {}
}

/// A Keychain item in memory: no test reads or writes the login Keychain.
final class MemorySecretItem: SecretItem, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Data?

    var data: Data? {
        lock.withLock { stored }
    }

    func read() throws -> Data? {
        lock.withLock { stored }
    }

    func write(_ data: Data) throws {
        lock.withLock { stored = data }
    }

    func delete() throws {
        lock.withLock { stored = nil }
    }
}

/// Sparkle: it reports the update steps that a test gives it.
@MainActor
final class StubAppUpdateController: AppUpdateControllerProtocol {
    let isEnabled = true
    let canCheckForUpdates = true
    var automaticallyChecksForUpdates = false
    var updateChannel: UpdateChannel = .stable
    var onStateChange: (() -> Void)?
    var onEvent: ((AppUpdateEvent) -> Void)?
    private(set) var quietCheckCount = 0
    private(set) var windowCheckCount = 0
    private(set) var installUpdateAndRelaunchCallCount = 0

    func start() {}

    func checkForUpdates() {
        windowCheckCount += 1
    }

    func checkForUpdateInformation() -> Bool {
        quietCheckCount += 1
        return true
    }

    func installUpdateAndRelaunch() {
        installUpdateAndRelaunchCallCount += 1
    }

    func report(_ events: AppUpdateEvent...) {
        events.forEach { onEvent?($0) }
    }
}

/// A speech engine that hears what the test sets: each decode takes the next
/// of `answers`, and `transcribeResult` when none is left.
@MainActor
final class StubTranscriptionService: TranscriptionServiceProtocol {
    var transcribeResult: Result<String, Error> = .success("")
    var answers: [String] = []
    private(set) var loadedConfigs: [RecognizerConfig] = []
    /// The purpose of each decode, oldest first.
    private(set) var decodes: [TranscriptionPurpose] = []
    /// The seconds of audio of each decode, oldest first.
    private(set) var decodedSeconds: [Double] = []
    /// The sample rate of each decode, oldest first.
    private(set) var decodedSampleRates: [Int] = []
    private(set) var keepWarmCount = 0
    /// The last term list that the app sent.
    private(set) var vocabulary: [String] = []
    /// When set, each `.final` decode waits until the gate opens.
    var finalDecodeGate: AsyncGate?

    nonisolated init() {}

    func loadModel(config: RecognizerConfig) async throws {
        loadedConfigs.append(config)
    }

    func transcribe(
        samples: [Float],
        sampleRate: Int,
        purpose: TranscriptionPurpose,
        onProgress: @escaping @Sendable (TranscriptionProgress) -> Void
    ) async throws -> String {
        decodes.append(purpose)
        decodedSeconds.append(Double(samples.count) / Double(sampleRate))
        decodedSampleRates.append(sampleRate)
        if purpose == .final, let finalDecodeGate {
            await finalDecodeGate.wait()
        }
        guard answers.isEmpty else {
            return answers.removeFirst()
        }
        return try transcribeResult.get()
    }

    func unloadModel() async {}

    func keepWarm() async {
        keepWarmCount += 1
    }

    func setVocabulary(_ terms: [String]) async {
        vocabulary = terms
    }
}

/// The microphone: it records what the test puts in `stopCaptureResult`,
/// a tenth of a second of sound unless the test sets other audio. A read
/// during the recording gets the audio that `stopCaptureResult` holds then.
final class StubAudioCaptureService: AudioCaptureServiceProtocol {
    var onEvent: ((AudioCaptureEvent) -> Void)?
    var stopCaptureResult = CapturedAudio(samples: Array(repeating: 0.2, count: 4_800), sampleRate: 48_000)
    private(set) var startCaptureCallCount = 0
    /// For each stop, whether it kept recording for the release tail.
    private(set) var releaseTails: [Bool] = []
    private let route = AudioRouteSnapshot(
        preferredInputDeviceID: nil,
        effectiveInputDeviceID: "built-in",
        effectiveInputName: "MacBook Pro Microphone",
        inputTransport: .builtIn,
        outputTransport: .builtIn,
        inputSampleRate: 48_000,
        inputChannelCount: 1,
        requestedEchoCancellation: false,
        effectiveEchoCancellation: false,
        backend: .inputOnlyHAL,
        fallbackReason: nil,
        rung: 0,
        standIn: nil
    )

    func startCapture(sessionID: UUID, preferredInputDeviceID: String?, echoCancellationEnabled: Bool) async throws -> AudioCaptureSession {
        startCaptureCallCount += 1
        return AudioCaptureSession(id: sessionID, route: route)
    }

    func stopCapture(sessionID: UUID, keepsReleaseTail: Bool) async -> CapturedAudio {
        releaseTails.append(keepsReleaseTail)
        return stopCaptureResult
    }

    func snapshotSamples(sessionID: UUID, maxDurationSeconds: Double) async -> AudioSampleSnapshot? {
        nil
    }

    /// The tests set `stopCaptureResult` on the main actor.
    func samples(sessionID: UUID, from offset: Int) async -> AudioSampleSnapshot? {
        await MainActor.run {
            let recorded = stopCaptureResult
            return AudioSampleSnapshot(
                samples: offset < recorded.samples.count ? Array(recorded.samples[offset...]) : [],
                sampleRate: recorded.sampleRate
            )
        }
    }

    func cancelCapture(sessionID: UUID, reason: AudioCaptureInterruption?) async {}

    func availableInputDevices() -> [AudioInputDevice] {
        []
    }

    func routeSnapshot(preferredInputDeviceID: String?, echoCancellationEnabled: Bool) throws -> AudioRouteSnapshot {
        route
    }

    func handleSystemSleep() async {}
    func handleSystemWake() {}
}

/// The global shortcut taps: a test presses and releases through the callbacks.
final class StubHotkeyService: HotkeyServiceProtocol {
    var onHotkeyDown: (() -> Void)?
    var onHotkeyUp: (() -> Void)?
    var onHotkeyChord: (() -> Void)?
    var onEditModeHotkeyDown: (() -> Void)?
    var onEditModeHotkeyUp: (() -> Void)?
    var onPasteLastTranscript: (() -> Void)?
    var onCancel: (() -> Void)?
    private(set) var isCancelShortcutEnabled = false

    func startMonitoring(
        configuration: HotkeyConfiguration,
        editModeConfiguration: HotkeyConfiguration?,
        pasteLastTranscriptConfiguration: HotkeyConfiguration
    ) {}

    func stopMonitoring() {}

    func setCancelShortcutEnabled(_ enabled: Bool) {
        isCancelShortcutEnabled = enabled
    }
}

final class SilentSpeaker: SoundFeedbackServiceProtocol {
    func play(_ event: SoundFeedbackEvent) {}
}

final class StubLaunchAtLoginService: LaunchAtLoginServiceProtocol {
    func currentStatus() -> LaunchAtLoginStatus {
        .disabled
    }

    func setEnabled(_ enabled: Bool) throws -> LaunchAtLoginStatus {
        enabled ? .enabled : .disabled
    }
}

/// The toast window and the System Settings overlay show nothing in tests.
@MainActor
final class HiddenWindows: LearningToastPresenting, AccessibilityOnboardingPresenting {
    let isPresenting = false

    func showLearnedTerms(_ terms: [String], onUndo: @escaping () -> Void) {}
    func show(message: String, detail: String?, actionTitle: String?, action: (() -> Void)?) {}
    func present(onGranted: @escaping () -> Void, onEnded: @escaping (AccessibilityOnboardingEnd) -> Void) {}
    func dismiss() {}
}

struct FakeError: LocalizedError, Equatable {
    let message: String

    var errorDescription: String? {
        message
    }
}

/// Meetings in `root`, with no audio source and no call app, so an app in a
/// flow test never reads, recovers or records the real meetings.
@MainActor
func makeTestMeetingCoordinator(engine: TranscriptionServiceProtocol, root: URL, defaults: UserDefaults) -> MeetingCoordinator {
    MeetingCoordinator(
        store: MeetingStore(rootDirectory: root.appendingPathComponent("meetings", isDirectory: true)),
        templates: MeetingTemplateStore(fileURL: root.appendingPathComponent("templates.json")),
        settingsStore: MeetingSettingsStore(userDefaults: defaults),
        engine: engine,
        makeTranscriptEngine: { _ in engine },
        environment: MeetingEnvironment(
            canRecordCallAudio: false,
            makeSources: { _ in [:] },
            freeDiskBytes: { nil },
            callPlaysOnSpeakers: { false },
            makeMicrophoneUsers: { FakeMicrophoneUsers() },
            makeCalendar: { FakeCalendar() },
            makeReminders: { FakeReminders() },
            openURL: { _ in true },
            copyText: { _ in },
            screenCapture: FakeScreenCapture(),
            now: Date.init
        ),
        summaryAvailability: { _ in .unavailable },
        makeSummaryModel: { _ in nil },
        analytics: SpyAnalytics()
    )
}

/// The screen of a flow test: Screen Recording access, the open windows, and
/// the image of each capture. It counts every call, so a test can show that
/// nothing reads the screen.
@MainActor
final class FakeScreenCapture: MeetingScreenCapturing {
    var access = true
    var windows: [MeetingWindow] = []
    /// The text in the call window: a capture shows it, and the text
    /// recognition reads it back from that capture. Nil fails the capture.
    var shown: String?
    /// Runs inside each capture, before it reads `shown`.
    var onCapture: (() async -> Void)?
    /// Runs inside each window list, before it returns.
    var onWindows: (() async -> Void)?
    /// Runs inside each text recognition, before it returns.
    var onText: (() async -> Void)?
    private var captured: [(image: CGImage, text: String)] = []
    private(set) var accessChecks = 0
    private(set) var accessRequests = 0
    private(set) var windowReads = 0
    private(set) var captures = 0

    var calls: Int {
        accessChecks + accessRequests + windowReads + captures
    }

    func hasAccess() -> Bool {
        accessChecks += 1
        return access
    }

    func requestAccess() {
        accessRequests += 1
    }

    func windows() async throws -> [MeetingWindow] {
        windowReads += 1
        await onWindows?()
        return windows
    }

    func capture(_ windowID: UInt32, maxSize: Int) async throws -> CGImage? {
        captures += 1
        await onCapture?()
        guard let shown, let image = Self.blankImage() else { return nil }
        captured.append((image, shown))
        return image
    }

    func text(in image: CGImage) async -> String {
        await onText?()
        return captured.first { $0.image === image }?.text ?? ""
    }

    static func window(_ title: String, of bundleID: String = MeetingSnapshotRule.zoomBundleID, id: UInt32 = 7) -> MeetingWindow {
        MeetingWindow(id: id, bundleID: bundleID, title: title, layer: 0, frame: CGRect(x: 0, y: 0, width: 1280, height: 800), isOnScreen: true)
    }

    /// A new image for each capture, so `text(in:)` finds its text.
    private static func blankImage() -> CGImage? {
        let context = CGContext(
            data: nil, width: 16, height: 9, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        return context?.makeImage()
    }
}

/// The apps that hold the microphone, as Core Audio reports them.
@MainActor
final class FakeMicrophoneUsers: MicrophoneUserReading {
    var anyInputRunning = false
    var users: [MicrophoneUser] = []
    var onInputActivityChanged: (() -> Void)?
    var onRead: (() -> Void)?
    /// Bundle IDs of the browsers with a window title that names a call.
    var meetingBrowsers: Set<String> = []

    func startListening() {}
    func stopListening() {}

    func read() -> [MicrophoneUser] {
        onRead?()
        return users
    }

    func showsMeeting(_ browser: MeetingCallApp) -> Bool {
        meetingBrowsers.contains(browser.bundleID)
    }

    /// Input device UIDs by bundle ID; a missing app reads as unknown.
    var inputDevices: [String: [String]] = [:]

    func inputDevices(of app: MeetingCallApp) -> [String]? {
        inputDevices[app.bundleID]
    }

    /// What a Core Audio listener does when an input device starts or stops.
    func inputActivityChanged() {
        onInputActivityChanged?()
    }
}

/// The calendars of the Mac, as EventKit reports them.
@MainActor
final class FakeCalendar: MeetingCalendarReading {
    var access = MeetingCalendarAccess.notAsked
    /// The answer to the macOS prompt.
    var grants = true
    var onChange: (() -> Void)?
    var calendarList = [MeetingCalendarInfo(id: "work", title: "Work", account: "Google", red: 1, green: 0.6, blue: 0)]
    var events: [MeetingEvent] = []

    func requestAccess() async -> Bool {
        if access == .notAsked {
            access = grants ? .granted : .denied
        }
        return access == .granted
    }

    func calendars() async -> [MeetingCalendarInfo] {
        calendarList
    }

    func events(from start: Date, to end: Date, in calendarIDs: [String]) async -> [MeetingEvent] {
        events.filter { calendarIDs.contains($0.calendarID) && $0.start < end && start < $0.end }
    }

    /// An event or a calendar changed.
    func change() {
        onChange?()
    }
}

/// Reminders as EventKit gives them. `complete` and `delete` are changes
/// that the user makes in Reminders, on the Mac or on another device.
@MainActor
final class FakeReminders: MeetingReminders {
    struct Reminder: Equatable {
        let title: String
        let notes: String
        var isDone: Bool
    }

    var access = MeetingRemindersAccess.notAsked
    /// The answer to the macOS prompt.
    var grants = true
    var onChange: (() -> Void)?
    var failsReads = false
    private(set) var reminders: [String: Reminder] = [:]
    /// The local IDs, in the order of the adds.
    private(set) var ids: [String] = []
    private(set) var reads = 0

    func requestAccess() async -> Bool {
        if access == .notAsked {
            access = grants ? .granted : .denied
        }
        return access == .granted
    }

    func add(title: String, notes: String) async throws -> MeetingReminderID {
        let id = "reminder-\(ids.count + 1)"
        ids.append(id)
        reminders[id] = Reminder(title: title, notes: notes, isDone: false)
        return MeetingReminderID(local: id, external: "external-\(id)")
    }

    func setCompleted(_ id: MeetingReminderID, _ done: Bool) async throws -> MeetingReminderID {
        guard reminders[id.local] != nil else { throw CocoaError(.fileNoSuchFile) }
        reminders[id.local]?.isDone = done
        return id
    }

    func states(of ids: [MeetingReminderID]) async throws -> [MeetingReminderID: MeetingReminderRead] {
        reads += 1
        if failsReads {
            throw CocoaError(.fileReadUnknown)
        }
        return Dictionary(uniqueKeysWithValues: ids.map { id in
            (id, MeetingReminderRead(state: reminders[id.local].map { .done($0.isDone) } ?? .gone, resolved: id))
        })
    }

    func complete(_ id: String, _ done: Bool) {
        reminders[id]?.isDone = done
        change()
    }

    func delete(_ id: String) {
        reminders[id] = nil
        change()
    }

    func change() {
        onChange?()
    }
}

/// The meeting audio player, which plays nothing.
@MainActor
final class SilentMeetingAudioPlayer: MeetingAudioPlayer {
    let duration: TimeInterval
    private(set) var currentTime: TimeInterval = 0
    private(set) var isPlaying = false
    var onEnd: () -> Void = {}

    init(duration: TimeInterval) {
        self.duration = duration
    }

    func play(from time: TimeInterval) -> Bool {
        currentTime = time
        isPlaying = true
        return true
    }

    func pause() {
        isPlaying = false
    }
}
