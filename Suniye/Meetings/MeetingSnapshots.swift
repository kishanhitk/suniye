import CoreGraphics
import Foundation
import Observation

/// A window of another app, as the screen capture lists it.
struct MeetingWindow: Equatable, Sendable {
    let id: UInt32
    let bundleID: String
    let title: String
    let layer: Int
    let frame: CGRect
    let isOnScreen: Bool
}

/// Screen Recording access, the window list, window captures and the text
/// recognition that reads a capture.
@MainActor
protocol MeetingScreenCapturing: AnyObject {
    func hasAccess() -> Bool
    /// macOS shows its prompt only the first time an app asks.
    func requestAccess()
    func windows() async throws -> [MeetingWindow]
    /// The window as it shows now, at most `maxSize` pixels on its long side.
    func capture(_ windowID: UInt32, maxSize: Int) async throws -> CGImage?
    /// The lines of text in `image`, top to bottom, joined with " / ";
    /// empty when none is read.
    func text(in image: CGImage) async -> String
}

/// A still of the call window, kept with its meeting.
struct MeetingSnapshot: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    /// The audio position of the capture: recorded time, as transcript
    /// lines count it.
    let position: Int
    /// The recognized lines, joined with " / ".
    let text: String
    let width: Int
    let height: Int
}

/// Which windows a snapshot can take, and when a capture is kept.
enum MeetingSnapshotRule {
    static let minimumWords = 25
    static let similarity = 0.8
    static let maximumKept = 200
    static let maximumSize = 1920
    static let minimumWindowSize = CGSize(width: 480, height: 270)
    static let zoomBundleID = "us.zoom.xos"

    /// Only calls whose window title is known to name the call.
    static func supports(_ app: MeetingCallApp) -> Bool {
        app.isBrowser || app.bundleID == zoomBundleID
    }

    /// The one window of `app` that shows its call; nil when no window or
    /// more than one passes.
    static func callWindow(of app: MeetingCallApp, in windows: [MeetingWindow]) -> MeetingWindow? {
        let passing = windows.filter { window in
            window.bundleID == app.bundleID && window.layer == 0 && window.isOnScreen
                && window.frame.width >= minimumWindowSize.width && window.frame.height >= minimumWindowSize.height
                && titleShowsCall(window.title, of: app)
        }
        return passing.count == 1 ? passing[0] : nil
    }

    static func titleShowsCall(_ title: String, of app: MeetingCallApp) -> Bool {
        if app.isBrowser {
            return title.hasPrefix("Meet - ") || title.hasPrefix("Meet – ")
        }
        return app.bundleID == zoomBundleID && (title.hasPrefix("Zoom Meeting") || title.hasPrefix("Zoom Webinar"))
    }

    static func isSimilar(_ first: Set<String>, _ second: Set<String>) -> Bool {
        let (smaller, larger) = first.count < second.count ? (first, second) : (second, first)
        let shared = smaller.count(where: larger.contains)
        let union = first.count + second.count - shared
        return union > 0 && Double(shared) / Double(union) >= similarity
    }
}

/// Takes the snapshots of one recording: a capture of the call window each
/// interval, kept when its text stayed for two captures in a row and is not
/// like a snapshot that the meeting has.
@MainActor
@Observable
final class MeetingSnapshotTaker {
    /// The recording as a capture needs it.
    struct Moment {
        /// The audio position now: recorded time, as transcript lines count it.
        let position: Int
        let pauses: Int
    }

    /// The last capture found the call window and captured it.
    private(set) var isActive = false

    @ObservationIgnored private let meetingID: UUID
    @ObservationIgnored private let app: MeetingCallApp
    @ObservationIgnored private let screen: MeetingScreenCapturing
    @ObservationIgnored private let store: MeetingStore
    @ObservationIgnored private let interval: Duration
    /// Nil while the setting is off or the recording does not record the
    /// call now. Read first at each step, so nothing else runs while the
    /// setting is off.
    @ObservationIgnored private let moment: () -> Moment?
    @ObservationIgnored private let saved: () -> Void
    @ObservationIgnored private var previous: (windowID: UInt32, words: Set<String>)?
    /// The words of each snapshot of the meeting, read at the first capture.
    @ObservationIgnored private var kept: [UUID: Set<String>]?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Error>?
    @ObservationIgnored private var loggedCaptureFailure = false
    @ObservationIgnored private var loggedFullMeeting = false

    init(
        meetingID: UUID,
        app: MeetingCallApp,
        screen: MeetingScreenCapturing,
        store: MeetingStore,
        interval: Duration,
        moment: @escaping () -> Moment?,
        saved: @escaping () -> Void
    ) {
        self.meetingID = meetingID
        self.app = app
        self.screen = screen
        self.store = store
        self.interval = interval
        self.moment = moment
        self.saved = saved
    }

    func start() {
        task = Task { [weak self] in
            while let self, !Task.isCancelled {
                await takeOne()
                try? await Task.sleep(for: interval)
            }
        }
    }

    func cancel() {
        task?.cancel()
        reset()
    }

    /// Waits for a save that runs to end. A text recognition that runs is
    /// not waited for: after the cancel, it saves nothing.
    func finish() async {
        _ = await saving?.result
    }

    /// A pause: the next capture starts again with no previous text.
    func clear() {
        reset()
    }

    func forget(_ snapshotID: UUID) {
        kept?[snapshotID] = nil
    }

    /// Each await can end in a pause, a stop or a change of the setting, so
    /// every check runs again after it.
    private func takeOne() async {
        guard allowed() != nil, await loadKept(), allowed() != nil, let window = await callWindow(), let moment = allowed() else { return reset() }
        let image: CGImage
        do {
            guard let captured = try await screen.capture(window.id, maxSize: MeetingSnapshotRule.maximumSize) else {
                return failedCapture(nil)
            }
            image = captured
        } catch {
            return failedCapture(error)
        }
        // A tab change or a pause during the capture drops the image. The
        // window was checked before the text recognition, so only a pause
        // during it drops the text.
        guard allowed()?.pauses == moment.pauses, await callWindow()?.id == window.id, allowed()?.pauses == moment.pauses else { return reset() }
        isActive = true
        let text = await screen.text(in: image)
        guard allowed()?.pauses == moment.pauses else { return reset() }
        let words = MeetingTranscript.words(in: text)
        guard words.count >= MeetingSnapshotRule.minimumWords else {
            previous = nil
            return
        }
        let distinct = Set(words)
        let stayed = previous.map { $0.windowID == window.id && MeetingSnapshotRule.isSimilar($0.words, distinct) } ?? false
        previous = (window.id, distinct)
        guard stayed, !(kept ?? [:]).values.contains(where: { MeetingSnapshotRule.isSimilar($0, distinct) }) else { return }
        await save(MeetingSnapshot(id: UUID(), position: moment.position, text: text, width: image.width, height: image.height), image: image, words: distinct)
    }

    /// The save runs in its own task, so a stop waits for it and not for a
    /// text recognition.
    private func save(_ snapshot: MeetingSnapshot, image: CGImage, words: Set<String>) async {
        let store = store, meetingID = meetingID
        let save = Task { try await store.saveSnapshot(snapshot, image: image, for: meetingID) }
        saving = save
        do {
            try await save.value
        } catch {
            AppLogger.shared.log(.error, "meeting snapshot not saved id=\(meetingID.uuidString) error=\(error.localizedDescription)")
            return
        }
        kept?[snapshot.id] = words
        saved()
    }

    /// The words of the meeting's snapshots, read once. A failed read is
    /// tried again at the next capture, so the limit and the duplicate check
    /// never run on a list that is not complete.
    private func loadKept() async -> Bool {
        guard kept == nil else { return true }
        do {
            kept = try await Self.words(of: store.savedSnapshots(of: meetingID))
            return true
        } catch {
            failedCapture(error)
            return false
        }
    }

    private func allowed() -> Moment? {
        guard !Task.isCancelled, let moment = moment() else { return nil }
        guard (kept?.count ?? 0) < MeetingSnapshotRule.maximumKept else {
            if !loggedFullMeeting {
                loggedFullMeeting = true
                AppLogger.shared.log(.info, "meeting snapshots stopped at the limit id=\(meetingID.uuidString)")
            }
            return nil
        }
        return screen.hasAccess() ? moment : nil
    }

    private func callWindow() async -> MeetingWindow? {
        do {
            return MeetingSnapshotRule.callWindow(of: app, in: try await screen.windows())
        } catch {
            failedCapture(error)
            return nil
        }
    }

    private func failedCapture(_ error: Error?) {
        if !loggedCaptureFailure {
            loggedCaptureFailure = true
            AppLogger.shared.log(.error, "meeting snapshot not captured id=\(meetingID.uuidString) error=\(error?.localizedDescription ?? "no image")")
        }
        reset()
    }

    private func reset() {
        previous = nil
        isActive = false
    }

    @concurrent
    private static func words(of snapshots: [MeetingSnapshot]) async -> [UUID: Set<String>] {
        Dictionary(uniqueKeysWithValues: snapshots.map { ($0.id, Set(MeetingTranscript.words(in: $0.text))) })
    }
}
