import Foundation
import SuniyeAnalytics

/// The card about a call or a recording at the top right of the screen.
enum MeetingCallCard: Equatable {
    /// Asks to record the call, and names the calendar event that the
    /// recording would link to. During another recording, a yes stops that
    /// one first. It closes by itself after a while.
    case offer(MeetingCallApp, event: MeetingEvent?, confirmed: Bool)
    /// A recording that started by itself. Cancel deletes it until
    /// `cancelEndsAt`.
    case startedAutomatically(MeetingCallApp, cancelEndsAt: Date)
    /// The call of the recording ended at `endedAt`: its app released the
    /// microphone, or, when `silent`, played no sound. A recording that
    /// started by itself stops at `stopsAt` and keeps nothing after
    /// `endedAt`. A recording that the user started has no `stopsAt`: it goes
    /// on until the user answers.
    case callEnded(MeetingCallApp, silent: Bool, endedAt: Date, stopsAt: Date?)
    /// No track had speech for `after`: the recording stops at `stopsAt`.
    case noSpeech(after: TimeInterval, stopsAt: Date)
    /// The final transcript of a recording that stopped has few words, and
    /// the meeting has no notes. `recorded` leaves out the pauses. It closes
    /// by itself, keeping the meeting.
    case fewWords(meetingID: UUID, title: String, recorded: TimeInterval)
    /// A meeting of the calendar starts in a minute. A recording of it stops
    /// the meeting that records now. It closes by itself `reminderStay`
    /// after the start.
    case reminder(MeetingEvent)
    /// "You" had no speech for a long time and moved from `from` to `to`, the
    /// input that the call records from. Undo moves it back until `endsAt`.
    case microphoneSwitched(MeetingCallApp, from: String, to: String, endsAt: Date)
    /// "You" had no sound for a long time, and the call records from
    /// `deviceID`: Switch moves "You" to it until `endsAt`.
    case microphoneOffer(MeetingCallApp, from: String, to: String, deviceID: String, endsAt: Date)

    struct Durations {
        var offer: TimeInterval = 20
        var cancel: TimeInterval = 5
        var stop: TimeInterval = 30
        var fewWords: TimeInterval = 20
        var microphone: TimeInterval = 20
    }

    /// The card asks about the meeting that records now, so it goes when
    /// that recording stops.
    var isAboutTheRecording: Bool {
        switch self {
        case .startedAutomatically, .callEnded, .noSpeech, .microphoneSwitched, .microphoneOffer:
            return true
        case .offer, .fewWords, .reminder:
            return false
        }
    }

    /// The call that an offer asks to record.
    var offeredCall: MeetingCallApp? {
        if case let .offer(app, _, _) = self { app } else { nil }
    }

    /// A card about the input of the "You" track.
    var isAboutTheMicrophone: Bool {
        switch self {
        case .microphoneSwitched, .microphoneOffer:
            return true
        case .offer, .startedAutomatically, .callEnded, .noSpeech, .fewWords, .reminder:
            return false
        }
    }

    /// How much the answer matters now. A card that ranks below the shown
    /// card, or that can wait and ranks the same, waits for it when it can
    /// wait, or else goes. Any other card replaces the shown card, which
    /// comes back after it when it can wait.
    var rank: Int {
        switch self {
        case .fewWords, .microphoneSwitched, .microphoneOffer:
            return 0
        case .callEnded(_, _, _, nil), .reminder:
            return 1
        case .noSpeech:
            return 2
        case .offer, .startedAutomatically, .callEnded:
            return 3
        }
    }

    /// A card with no countdown can wait while another card shows. The
    /// reminder waits too, until `endsAt`.
    var canWait: Bool {
        switch self {
        case .fewWords, .callEnded(_, _, _, nil), .reminder, .microphoneSwitched, .microphoneOffer:
            return true
        case .offer, .startedAutomatically, .callEnded, .noSpeech:
            return false
        }
    }

    /// A newer card with the same question replaces the older one, shown
    /// or waiting: a call that ends silently and then leaves asks once.
    func asksSameQuestion(as other: MeetingCallCard) -> Bool {
        switch (self, other) {
        case (.callEnded, .callEnded), (.noSpeech, .noSpeech):
            return true
        case let (.fewWords(id, _, _), .fewWords(otherID, _, _)):
            return id == otherID
        default:
            return isAboutTheMicrophone && other.isAboutTheMicrophone
        }
    }

    /// The card closes by itself at this time, also after it waited.
    var endsAt: Date? {
        switch self {
        case let .reminder(event):
            return event.start.addingTimeInterval(MeetingEvent.reminderStay)
        case let .microphoneSwitched(_, _, _, endsAt), let .microphoneOffer(_, _, _, _, endsAt):
            return endsAt
        case .offer, .startedAutomatically, .callEnded, .noSpeech, .fewWords:
            return nil
        }
    }

    func isReminder(of id: MeetingEventID) -> Bool {
        if case let .reminder(event) = self {
            return event.id == id
        }
        return false
    }

    func isFewWords(about id: UUID) -> Bool {
        if case let .fewWords(meetingID, _, _) = self {
            return meetingID == id
        }
        return false
    }
}

enum MeetingStartError: LocalizedError, Equatable {
    case alreadyRecording
    case notEnoughSpace
    case noMicrophoneAccess
    case couldNotStart(String)
    /// The meeting changed while Continue Recording waited, so it can no
    /// longer take a recording.
    case notContinuable
    /// The call that a rejoin follows released the microphone, or a sleep
    /// forgot its meeting, before the recording started.
    case rejoinGone
    /// The call of an automatic start released the microphone before the
    /// recording started. No alert shows.
    case callGone

    var errorDescription: String? {
        switch self {
        case .alreadyRecording:
            return "A meeting is already recording."
        case .notEnoughSpace:
            return "Not enough free space to record a meeting."
        case .noMicrophoneAccess:
            return "Suniye needs microphone access to record a meeting."
        case let .couldNotStart(reason):
            return reason
        case .notContinuable:
            return "Suniye can’t add to this meeting now."
        case .rejoinGone, .callGone:
            return "The call ended."
        }
    }
}

/// A write error that stopped a recording, for the meeting page's banner.
struct MeetingWriteFailure: Equatable {
    let meetingID: UUID
    let outOfSpace: Bool
}

/// Something that happened to a meeting, for a toast.
enum MeetingNotice: Equatable {
    case callAudioNeverHeard
    case callAudioStopped
    case microphoneChanged(String)
    /// A switch of "You" that the user asked for failed: to this input, or,
    /// for nil, back to the input of the recording's start.
    case microphoneNotSwitched(String?)
    case trackFailed(MeetingTrack)
    /// `after` is the limit that stopped the recording.
    case stoppedAtTimeLimit(UUID, after: TimeInterval)
    case stoppedWithoutSpeech(UUID, after: TimeInterval)
    case stoppedByDiskFull(UUID)
    /// At the wake after the sleep that stopped the recording.
    case stoppedBySleep(UUID)
    case stoppedByWriteError(UUID)
    case summaryReady(UUID)
    case transcribedAgain(UUID)
    /// Transcribe Again failed, and the transcript did not change.
    case notTranscribedAgain(UUID)
    case addedToReminders
    case movedToTrash(UUID)
    case notImported(fileName: String, reason: String)
}

/// Why Move to Trash left the meeting where it was.
enum MeetingTrashError: Error {
    /// The text of this part is not saved.
    case unsaved(MeetingTextPart, Error)
    case notMoved(Error)
}

/// A transcript pass of one meeting, from the moment it is asked for until it
/// ends.
struct MeetingTranscriptPass: Equatable {
    enum Kind: Equatable {
        /// The transcript after the recording, or after Finish Transcript.
        case first
        /// Transcribe Again: a draft that replaces a final transcript.
        case again
    }

    let kind: Kind
    /// The pass waits until the passes asked before it end.
    var waiting: Bool
    /// Nil until the pass reports its first step.
    var progress: MeetingTranscriptProgress?
}

/// How a recording ended, for its transcript pass.
private enum MeetingLiveEnd {
    /// Stop: the final phase writes the rest of the transcript.
    case stop
    /// Quit or Cancel: the pass ends with no final phase.
    case abandon
}

/// A recording that continues a finished meeting.
struct MeetingContinuation {
    /// The transcript before this recording.
    let earlier: [MeetingSegment]
    /// The meeting has a summary, which stays: no summary runs after Stop.
    let keepsSummary: Bool
}

/// The state of the rule that moves "You" to the input of the call.
struct MeetingMicrophoneFollow {
    /// The "You" position where the time with no speech counts from.
    var countsFrom = 0
    /// Undo or Not Now: the rule does nothing more in this recording.
    var ended = false
    /// A switch of "You" runs.
    var switching = false
}

/// The meeting that records now, as the meeting page and the pill show it.
@MainActor
@Observable
final class MeetingSession {
    enum CallAudioProblem: Equatable {
        /// No sound came from the call yet, which often means that the system
        /// audio permission is off.
        case neverHeard
        /// The call had sound, then went silent at `since`, in recorded time.
        case stopped(since: TimeInterval)
    }

    fileprivate(set) var record: MeetingRecord
    /// The planned record that the recording took. Cancel puts it back.
    let plan: MeetingRecord?
    /// How the recording started: one that started by itself also stops by
    /// itself when its call ends.
    let source: MeetingSource
    /// Set when the recording continues a finished meeting.
    let continuation: MeetingContinuation?
    fileprivate(set) var youLevel: Float = 0
    fileprivate(set) var themLevel: Float = 0
    fileprivate(set) var callAudioProblem: CallAudioProblem?
    fileprivate(set) var failedTracks: [MeetingTrack: String] = [:]
    /// The new microphone, for a few seconds after the device changed.
    fileprivate(set) var changedInput: String?
    /// Mute Microphone is on: the "You" track records silence.
    fileprivate(set) var microphoneMuted = false
    /// Why the "You" track records silence now, as the record shows it.
    @ObservationIgnored fileprivate var silenceCause: MeetingMicrophoneSilence.Cause?
    /// The last write of a silence change; each write waits for the one before.
    @ObservationIgnored fileprivate var silenceWrite: Task<Void, Never>?

    /// The lines that the live transcript shows.
    fileprivate(set) var transcript = MeetingLiveTranscript()
    /// Why the live transcript does not run: the transcript model did not load.
    fileprivate(set) var transcriptFailure: String?

    @ObservationIgnored fileprivate let recorder: MeetingRecorder
    @ObservationIgnored fileprivate let speech: MeetingSpeechWatch
    @ObservationIgnored fileprivate let transcriber: MeetingTranscriber
    /// The meeting's transcript pass: the live phase, then at Stop the final one.
    @ObservationIgnored fileprivate var pass: Task<Void, Never>?
    /// The pass waits for the passes before it until this is set.
    @ObservationIgnored fileprivate var passStarted = false
    /// The transcriber has its engine.
    @ObservationIgnored fileprivate var isConnected = false
    /// The model that the pass decodes with; nil for the dictation engine.
    @ObservationIgnored fileprivate var transcriptModel: ASRModelID?
    /// The Transcript tab showed while the meeting recorded.
    @ObservationIgnored fileprivate var transcriptViewed = false
    /// The engine of a chosen transcript model; the pass unloads it.
    @ObservationIgnored fileprivate var ownEngine: TranscriptionServiceProtocol?
    /// Set by the first stop, so that a second one does nothing.
    @ObservationIgnored fileprivate var isStopping = false
    /// The time where the stop ends the meeting, when it ends before now.
    @ObservationIgnored fileprivate var stopCut: Date?
    /// Recorded time of the last Keep Recording on the no-speech card, or of
    /// the start of a continuation: the time with no speech counts from there.
    @ObservationIgnored fileprivate var speechCountsFrom: TimeInterval?
    /// The recording follows a call now, so a silent call track is a
    /// problem. A continuation's earlier call app does not count.
    @ObservationIgnored fileprivate var followsCall = false
    /// The call whose end the call-ended card named last.
    @ObservationIgnored fileprivate var endedCall: MeetingCallApp?
    /// The "You" input of the recording's start: a device UID, or nil for
    /// the automatic input choice. Undo moves "You" back to it.
    @ObservationIgnored fileprivate var startChoice: String?
    @ObservationIgnored fileprivate var microphoneFollow = MeetingMicrophoneFollow()
    /// The "You" position up to which the last microphone check judged the
    /// speech, set when the check ends.
    @ObservationIgnored fileprivate(set) var microphoneCheckedThrough = 0
    @ObservationIgnored private var end: MeetingLiveEnd?
    @ObservationIgnored private var endWaiter: CheckedContinuation<MeetingLiveEnd, Never>?

    fileprivate init(
        record: MeetingRecord,
        plan: MeetingRecord?,
        source: MeetingSource,
        continuation: MeetingContinuation?,
        recorder: MeetingRecorder,
        speech: MeetingSpeechWatch,
        transcriber: MeetingTranscriber
    ) {
        self.record = record
        self.plan = plan
        self.source = source
        self.continuation = continuation
        self.recorder = recorder
        self.speech = speech
        self.transcriber = transcriber
    }

    fileprivate var hasEnded: Bool {
        end != nil
    }

    /// The first end wins.
    fileprivate func finish(_ end: MeetingLiveEnd) {
        guard self.end == nil else { return }
        self.end = end
        endWaiter?.resume(returning: end)
        endWaiter = nil
    }

    fileprivate func waitForEnd() async -> MeetingLiveEnd {
        if let end {
            return end
        }
        return await withCheckedContinuation { endWaiter = $0 }
    }

    var id: UUID {
        record.id
    }

    /// The transcript lines to show and read: the earlier lines of a
    /// continued meeting, then the live lines.
    var lines: [MeetingSegment] {
        (continuation?.earlier ?? []) + transcript.lines
    }

    /// The audio position up to which `lines` are complete.
    var linesCompleteThrough: Int {
        max(transcript.completeThrough, record.recordingStart)
    }

    var hasCallTrack: Bool {
        record.hasCallTrack
    }

    var isPaused: Bool {
        record.status == .paused
    }

    /// No sound comes from the call, or a track failed.
    var hasTrackProblem: Bool {
        callAudioProblem != nil || !failedTracks.isEmpty
    }

    fileprivate var workingTracks: [MeetingTrack] {
        recorder.tracks.filter { failedTracks[$0] == nil }
    }

    /// Recorded time: the wall clock since the start, without the pauses.
    func elapsed(at date: Date) -> TimeInterval {
        MeetingTimeline(pauses: record.pauses).audioSeconds(forWallSeconds: date.timeIntervalSince(record.startedAt))
    }

    /// The recorded time of the meeting when this recording started: the
    /// earlier recordings of a continuation.
    fileprivate var startElapsed: TimeInterval {
        Double(record.recordingStart) / Double(MeetingAudioFormat.sampleRate)
    }

    /// Recorded time since this recording started.
    fileprivate func recordingElapsed(at date: Date) -> TimeInterval {
        elapsed(at: date) - startElapsed
    }

    /// `MeetingCoordinator.recordingLimit`, or less when the audio files
    /// keep earlier audio and would reach the most that a WAV file holds.
    fileprivate var recordingLimit: TimeInterval {
        let room = MeetingAudioFormat.maximumSamples - (record.recordingStart - record.audioStart)
        return min(MeetingCoordinator.recordingLimit, Double(room) / Double(MeetingAudioFormat.sampleRate))
    }
}

/// Meetings for the whole app: the list, the meeting that records now, the
/// transcripts that are written after a recording, and the summaries.
@MainActor
@Observable
final class MeetingCoordinator {
    /// Recording needs at least this much free space: two tracks for the
    /// 4-hour limit take about 1 GB.
    static let minimumFreeBytes: Int64 = 1_000_000_000
    /// Recorded time after which a recording stops.
    static let recordingLimit: TimeInterval = 4 * 60 * 60
    /// A recording whose final transcript has fewer words, and no notes, gets
    /// the few-words card. The count uses the final transcript: the live
    /// lines can be empty for a real meeting (the model did not load, or
    /// another transcript ran).
    static let fewWordLimit = 20
    /// A call of the app whose end stopped a recording continues that
    /// meeting when it starts this long after the end, or less.
    static let rejoinWindow: TimeInterval = 120
    static let changedInputSeconds: Duration = .seconds(5)
    /// "You" moves to the call's input after this much audio with no speech.
    static let microphoneFollowSamples = 180 * MeetingAudioFormat.sampleRate

    /// Every loaded record, also those in the Trash. Newest first.
    private var records: [MeetingRecord] = [] {
        didSet {
            addSelfAddresses(of: records.compactMap(\.event))
            peopleChanged()
        }
    }

    /// The people and companies of the recorded meetings.
    private(set) var people = MeetingPeople(recorded: [], me: [])
    /// In the order they were made.
    private(set) var folders: [MeetingFolder] = []

    /// Newest first, without the meetings in the Trash.
    var meetings: [MeetingRecord] {
        records.filter { $0.trashedAt == nil }
    }

    /// The meetings in the Trash, the last one moved there first.
    var trashed: [MeetingRecord] {
        records.filter { $0.trashedAt != nil }.sorted { ($0.trashedAt ?? .distantPast) > ($1.trashedAt ?? .distantPast) }
    }
    private(set) var live: MeetingSession? {
        didSet {
            if oldValue !== live {
                onLiveChange?(live)
                updateCallDetection()
                blockPlayback()
                libraryMeetingsChanged()
            }
        }
    }
    /// A meeting that a disk write error stopped, for its banner.
    private(set) var writeFailure: MeetingWriteFailure?
    /// The transcript passes that wait or run, by meeting. One runs at a
    /// time, in the order they were asked for.
    private(set) var transcriptPasses: [UUID: MeetingTranscriptPass] = [:]
    /// In the order they were asked for.
    private(set) var imports: [MeetingImport] = []
    /// The meetings whose audio is on the Mac.
    private(set) var audioOnMac: Set<UUID> = []
    /// Goes up each time a meeting, its notes or its transcript change, so a
    /// list-text read that began before does not cache, and the list reads
    /// its text again.
    private(set) var listTextRevision = 0
    /// The meeting that the Meetings section shows; nil shows the list. It
    /// stays while another section covers the page. An event page that
    /// closes then is not on screen, so it cannot call `unplan` itself.
    var openMeetingID: UUID? {
        didSet {
            if pendingReveal?.meetingID != openMeetingID {
                pendingReveal = nil
            }
            if let oldValue, oldValue != openMeetingID, record(oldValue)?.status == .planned, !notesDrafts.isHeld(oldValue) {
                Task { await unplan(oldValue) }
            }
        }
    }
    /// The tab that the next meeting page opens on; nil for its default.
    var openMeetingTab: MeetingTab?
    /// What the Meetings list shows. It stays while a meeting page is open.
    var listScope: MeetingListScope = .all {
        didSet {
            if case .person = listScope, listScope != oldValue {
                analytics.track(.meetingPersonOpened)
            }
        }
    }
    /// The meeting whose page is on screen, so a notice does not repeat it.
    var pageOnScreen: UUID? {
        didSet {
            if oldValue != nil, pageOnScreen == nil {
                purgeIndexWhenFree()
            }
        }
    }
    private(set) var settings: MeetingSettings
    @ObservationIgnored private(set) var callCard: MeetingCallCard? {
        didSet {
            if oldValue != callCard {
                onCallCardChange?(callCard)
            }
        }
    }
    @ObservationIgnored weak var host: MeetingHost?
    /// Called when a meeting starts recording (with it) and when it stops (nil).
    @ObservationIgnored var onLiveChange: ((MeetingSession?) -> Void)?
    @ObservationIgnored var onCallCardChange: ((MeetingCallCard?) -> Void)?
    @ObservationIgnored var onNotice: ((MeetingNotice) -> Void)?
    @ObservationIgnored let modelWork: MeetingModelWork
    let asks: MeetingAsks
    /// The lines of the finished meetings, for Ask your meetings.
    @ObservationIgnored let index: MeetingIndex
    /// The last index write, and its number. Each write waits for the one
    /// before it and reads the record and the store when it starts, so the
    /// index ends with the newest transcript of each meeting.
    @ObservationIgnored private(set) var indexWrites: Task<Void, Never>?
    @ObservationIgnored private var indexWrite = 0
    /// The Keep transcripts loops that run: a launch and the end of a
    /// transcript can overlap.
    @ObservationIgnored private var transcriptLoops = 0
    @ObservationIgnored let store: MeetingStore
    @ObservationIgnored let folderStore: MeetingFolderStore
    /// The number of the last folder write that `folders` holds.
    @ObservationIgnored private var folderRevision = 0
    /// The meetings of imports, until their transcript is done. Hidden, so
    /// `store` never lists them.
    @ObservationIgnored private let importStore: MeetingStore
    /// The text that the meeting page saves; a quit waits for it.
    @ObservationIgnored let textSaves = MeetingTextSaves()
    /// The notes that a page edits or the command line adds to.
    let notesDrafts: MeetingNotesDrafts
    /// The summary that a page edits or a check changes.
    let summaryDrafts: MeetingSummaryDrafts
    let reminderSync: MeetingReminderSync
    let markdownCopies: MeetingMarkdownCopies
    @ObservationIgnored let playback: MeetingPlayback
    @ObservationIgnored let templates: MeetingTemplateStore
    @ObservationIgnored let agenda: MeetingAgenda

    @ObservationIgnored private let settingsStore: MeetingSettingsStore
    /// The dictation engine.
    @ObservationIgnored private let engine: TranscriptionServiceProtocol
    /// A loaded engine of its own for a transcript model that is not the
    /// dictation model.
    @ObservationIgnored private let makeTranscriptEngine: (ASRModelID) async throws -> TranscriptionServiceProtocol
    @ObservationIgnored private let environment: MeetingEnvironment
    @ObservationIgnored private let analytics: Analytics
    @ObservationIgnored private let detector: MeetingCallDetector
    @ObservationIgnored private var launched = false
    @ObservationIgnored private var isStarting = false
    @ObservationIgnored private var cardTimer: Task<Void, Never>?
    /// The time that the shown card shows for.
    @ObservationIgnored private var cardSeconds: TimeInterval?
    /// Cards that wait while another card shows, highest rank first.
    @ObservationIgnored private var waitingCards: [(card: MeetingCallCard, seconds: TimeInterval?)] = []
    /// Wakes the reminder of the next event.
    @ObservationIgnored private var reminderTimer: Task<Void, Never>?
    /// Events whose reminder went to the cards, or that recorded, since
    /// launch.
    @ObservationIgnored private var remindedEvents: Set<MeetingEventID> = []
    /// The pass asked for last: each pass starts when the one before it ends.
    @ObservationIgnored private var lastPass: Task<Void, Never>?
    /// The passes that wait or run, a recording's from its start.
    @ObservationIgnored private var passesInChain = 0
    /// The task that does the step of each import now.
    @ObservationIgnored private var importTasks: [UUID: Task<Void, Never>] = [:]
    /// The passes that decode now. Each one waits while a dictation runs.
    @ObservationIgnored private var transcribers: [UUID: MeetingTranscriber] = [:]
    /// Engines of chosen transcript models that are loaded now.
    @ObservationIgnored private var ownEnginesLoaded = 0
    @ObservationIgnored private var dictating = false
    /// The dictation's audio capture runs: the microphone track gets silence.
    @ObservationIgnored private var dictationCaptures = false {
        didSet {
            updateMicrophoneSilence()
            blockPlayback()
        }
    }
    @ObservationIgnored private var loadedModel: ASRModelID?
    @ObservationIgnored private var listTexts: [UUID: MeetingListText] = [:]
    @ObservationIgnored private var followUpItemsRead: [UUID: MeetingFollowUpItems] = [:]
    /// Requests that wait for `start()` to load the meetings.
    @ObservationIgnored private var startWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    @ObservationIgnored private var liveCheck: Task<Void, Never>?
    /// The planned record that a recording takes while it starts: its page
    /// may close meanwhile, and must not delete it.
    @ObservationIgnored private var startingPlanID: UUID?
    /// The last recording that stopped because its call ended, with the app
    /// that the call-ended card named. A recording that starts and a sleep
    /// forget it.
    @ObservationIgnored private var callEndedMeeting: (id: UUID, app: MeetingCallApp)?
    /// The recording that a sleep stopped, for the notice after the wake.
    @ObservationIgnored private var sleepStoppedMeeting: UUID?
    /// After a wake: waits for the unlock.
    @ObservationIgnored private var unlockWait: Task<Void, Never>?
    /// The offer that Record Automatically shows in place of a rejoin. An
    /// offer never waits, so the newest offer is the one that shows.
    @ObservationIgnored private var rejoinOffer: MeetingCallCard?
    /// The meeting that Continue Recording readies: its text cannot be
    /// edited, and it cannot move to the Trash or be transcribed again.
    private(set) var continuingID: UUID?
    @ObservationIgnored private var changedInputReset: Task<Void, Never>?

    init(
        store: MeetingStore,
        templates: MeetingTemplateStore,
        settingsStore: MeetingSettingsStore,
        engine: TranscriptionServiceProtocol,
        makeTranscriptEngine: @escaping (ASRModelID) async throws -> TranscriptionServiceProtocol,
        environment: MeetingEnvironment,
        summaryAvailability: @escaping (MeetingSummaryModelChoice) -> MeetingSummaryAvailability,
        makeSummaryModel: @escaping (MeetingSummaryEngine) -> MeetingSummaryModel?,
        analytics: Analytics
    ) {
        self.store = store
        importStore = MeetingStore(rootDirectory: store.rootDirectory.appendingPathComponent(".imports", isDirectory: true))
        self.templates = templates
        self.settingsStore = settingsStore
        self.engine = engine
        self.makeTranscriptEngine = makeTranscriptEngine
        self.environment = environment
        self.analytics = analytics
        let settings = settingsStore.load()
        self.settings = settings
        notesDrafts = MeetingNotesDrafts(store: store, textSaves: textSaves)
        summaryDrafts = MeetingSummaryDrafts(store: store, textSaves: textSaves)
        reminderSync = MeetingReminderSync(store: store, reminders: environment.makeReminders())
        markdownCopies = MeetingMarkdownCopies(
            files: MeetingMarkdownCopyFiles(store: store),
            delay: environment.markdownCopyDelay,
            deletes: settings.markdownCopyDeletes
        )
        playback = MeetingPlayback(store: store, makePlayer: environment.makePlayer)
        detector = MeetingCallDetector(reader: environment.makeMicrophoneUsers(), uptime: environment.uptime)
        agenda = MeetingAgenda(reader: environment.makeCalendar(), now: environment.now, settings: settings)
        modelWork = MeetingModelWork(
            store: store,
            templates: templates,
            availability: summaryAvailability,
            makeModel: makeSummaryModel,
            analytics: analytics
        )
        index = MeetingIndex(store: store)
        folderStore = MeetingFolderStore(meetings: store)
        asks = MeetingAsks(
            modelWork: modelWork,
            store: store,
            notesDrafts: notesDrafts,
            textSaves: textSaves,
            analytics: analytics,
            now: environment.now,
            availability: summaryAvailability
        )
        modelWork.onFinished = { [weak self] record, summary in
            if let summary {
                self?.summaryDrafts.install(record.id, summary)
            }
            self?.apply(record)
            if record.status == .done {
                self?.reminderSync.request(record.id)
                self?.onNotice?(.summaryReady(record.id))
            }
        }
        modelWork.onModelIdle = { [weak self] in self?.host?.meetingSummaryModelIsIdle() }
        modelWork.choice = { [weak self] id in self?.summaryChoice(for: id) ?? .automatic }
        asks.choice = { [weak self] id in self?.summaryChoice(for: id) ?? .automatic }
        asks.libraryChoice = { [weak self] in self?.settings.summaryModel ?? .automatic }
        asks.onAskedAgain = { [weak self] in await self?.host?.meetingSummaryAskedAgain() }
        detector.onEvent = { [weak self] in self?.handle($0) }
        agenda.onEventsRead = { [weak self] events in
            guard let self, addSelfAddresses(of: events) else { return }
            peopleChanged()
        }
        summaryDrafts.isWritten = { [weak self] id in self?.record(id)?.status == .done }
        summaryDrafts.write = { [weak self] id, markdown, isEdit in
            await self?.saveSummary(id, markdown: markdown, isEdit: isEdit) ?? false
        }
        reminderSync.summary = { [weak self] id, saveFirst in await self?.reminderSummary(id, saveFirst: saveFirst) }
        reminderSync.setItem = { [weak self] id, key, done in
            guard let self else { return false }
            return await summaryDrafts.setItem(id, key: key, done: done) != .refused
        }
        reminderSync.reminderNotes = { [weak self] id in
            self?.record(id).map(MeetingCoordinator.reminderNotes) ?? ""
        }
        reminderSync.onAdded = { [weak self] in self?.onNotice?(.addedToReminders) }
        markdownCopies.meetingIDs = { [weak self] in self?.meetings.map(\.id) ?? [] }
        markdownCopies.title = { [weak self] id in self?.records.first { $0.id == id }?.title }
        markdownCopies.onDeletesChanged = { [weak self] deletes in
            guard let self else { return }
            self.settings.markdownCopyDeletes = deletes
            settingsStore.save(self.settings)
        }
        Task { [weak self, changes = store.changes] in
            for await id in changes {
                guard let self else { return }
                markdownCopies.changed(id)
            }
        }
        // The cached list text goes after each write, so no read that ran
        // during it keeps the old notes. Notes make a meeting worth keeping,
        // so its few-words card goes, shown or waiting.
        notesDrafts.onWrite = { [weak self] id, notes in
            self?.dropListText(id)
            if !MeetingSummaryWriter.isBlank(notes) {
                self?.closeCards { $0.isFewWords(about: id) }
            }
        }
    }

    var canRecordCallAudio: Bool {
        environment.canRecordCallAudio
    }

    /// At launch: repair what a quit or a crash left, queue the summaries
    /// that are not written yet, and delete the transcripts and the audio
    /// whose time is over. A transcript that a quit or a crash left waits for
    /// Finish Transcript.
    func start() async {
        await deleteImportsOfLastLaunch()
        _ = await store.recoverInterruptedMeetings()
        records = await store.loadAll()
        let saved = await folderStore.folders()
        if saved.revision >= folderRevision {
            folderRevision = saved.revision
            folders = saved.folders
        }
        if settings.markdownCopy, let folder = settings.markdownCopyFolder {
            markdownCopies.start(in: URL(fileURLWithPath: folder, isDirectory: true))
        }
        writeIndex { await $0.checkIndex() }
        audioOnMac = await store.meetingsWithAudio(records.map(\.id))
        for record in meetings where record.status == .summarizing {
            modelWork.enqueue(record.id)
        }
        launched = true
        for id in Array(startWaiters.keys) {
            resumeStartWaiter(id, started: true)
        }
        updateCallDetection()
        agenda.start(every: environment.calendarRefreshInterval) { [weak self] in
            await self?.calendarRefreshed()
        }
        await deleteEmptyPlans()
        await deleteExpiredText()
        await reminderSync.load((meetings + trashed).map(\.id))
    }

    // MARK: - Ask your meetings

    /// The line that the open meeting page shows once its transcript loads:
    /// a cite of Ask your meetings that the user clicked.
    private(set) var pendingReveal: MeetingAnswer.Cite?

    /// The finished meetings, which the search index holds.
    var libraryMeetings: [MeetingRecord] {
        meetings.filter { $0.hasTranscript && $0.id != live?.id }
    }

    /// The finished meetings that an Ask in `scope` reads.
    func libraryMeetings(in scope: MeetingLibraryScope) -> [MeetingRecord] {
        scoped(libraryMeetings, in: scope)
    }

    /// The meetings of `scope` whose saved summaries a list of open work
    /// reads: also those whose transcript Keep transcripts deleted, and
    /// those that keep their last summary after a failed one.
    func summarizedMeetings(in scope: MeetingLibraryScope) -> [MeetingRecord] {
        scoped(meetings.filter { [.done, .summarizing, .summaryFailed].contains($0.status) }, in: scope)
    }

    func libraryMeetings(of source: MeetingLibrarySource, in scope: MeetingLibraryScope) -> [MeetingRecord] {
        switch source {
        case .transcripts: return libraryMeetings(in: scope)
        case .summaries: return summarizedMeetings(in: scope)
        case .transcriptsAndSummaries:
            let summarized = summarizedMeetings(in: scope)
            let ids = Set(summarized.map(\.id))
            return summarized + libraryMeetings(in: scope).filter { !ids.contains($0.id) }
        }
    }

    private func scoped(_ records: [MeetingRecord], in scope: MeetingLibraryScope) -> [MeetingRecord] {
        let ids: [UUID]
        switch scope {
        case .all: return records
        case let .person(key): ids = people.person(key)?.meetingIDs ?? []
        case let .company(domain): ids = people.company(domain)?.meetingIDs ?? []
        case let .folder(id): ids = folder(id)?.meetingIDs ?? []
        }
        let scoped = Set(ids)
        return records.filter { scoped.contains($0.id) }
    }

    // MARK: - People

    /// The page that a meeting or event page goes back to.
    var listTitle: String {
        switch listScope {
        case .all, .openActionItems, .trash, .folder: "Meetings"
        case .people: "People"
        case let .person(key): people.person(key)?.name ?? "People"
        case let .company(domain): people.company(domain)?.name ?? "People"
        }
    }

    /// Opens the page of the person of `key`, from a meeting or event page.
    func openPerson(_ key: String) {
        openMeetingID = nil
        listScope = .person(key)
    }

    /// Closes the pages that are over the list of meetings: a meeting, an
    /// event, the People page, a person and a company.
    func showList() {
        openMeetingID = nil
        switch listScope {
        case .people, .person, .company: listScope = .all
        case .all, .openActionItems, .trash, .folder: break
        }
    }

    /// Adds the address of each attendee that `events` mark as the user. The
    /// self set changes nothing else, so it is saved here, not through
    /// `updateSettings`. True when an address was new.
    @discardableResult
    private func addSelfAddresses(of events: [MeetingEvent]) -> Bool {
        let known = Set(settings.selfAddresses)
        let new = Set(events.flatMap(\.attendees).filter(\.isMe).compactMap { $0.email?.lowercased() }).subtracting(known)
        guard !new.isEmpty else { return false }
        settings.selfAddresses += new.sorted()
        settingsStore.save(settings)
        agenda.settings = settings
        return true
    }

    /// The recorded meetings or the self set changed. A person or company
    /// page whose person or company is gone shows the People page.
    private func peopleChanged() {
        let people = MeetingPeople(recorded: recordedMeetings, me: Set(settings.selfAddresses))
        if people != self.people {
            self.people = people
        }
        switch listScope {
        case let .person(key) where people.person(key) == nil:
            listScope = .people(.people)
        case let .company(domain) where people.company(domain) == nil:
            listScope = .people(.companies)
        default:
            break
        }
        libraryMeetingsChanged()
    }

    private func libraryMeetingsChanged() {
        asks.libraryMeetingsChanged { scope, source in Set(libraryMeetings(of: source, in: scope).map(\.id)) }
    }

    /// Asks about the meeting that records, from the lines that its live
    /// transcript shows now and `notes`. The Ask reads up to the recorded
    /// time now; during the countdown after the call ended, and during a
    /// stop that ends the meeting before now, only the lines that end by
    /// that end: the stop cuts the rest. False when no model can answer.
    func askLive(_ request: MeetingAskRequest, notes: String) -> Bool {
        guard let session = live, !session.hasEnded else { return false }
        var cutoff = audioPosition(of: session)
        if let end = session.isStopping ? session.stopCut : countdownEnd {
            let wall = max(0, end.timeIntervalSince(session.record.startedAt))
            cutoff = min(cutoff, MeetingTimeline(pauses: session.record.pauses).audioPosition(forWallSeconds: wall))
        }
        return asks.ask(request, about: session.record, segments: MeetingTranscript.ordered(session.lines), notes: notes, cutoff: cutoff)
    }

    /// The end of the call while the call-ended card counts down to the
    /// stop, which ends the meeting there.
    private var countdownEnd: Date? {
        guard case let .callEnded(_, _, endedAt, stopsAt) = callCard, stopsAt != nil else { return nil }
        return endedAt
    }

    // MARK: - Folders

    func folder(_ id: UUID) -> MeetingFolder? {
        folders.first { $0.id == id }
    }

    /// The meetings of the folder that are not in the Trash, newest first.
    func meetings(in folderID: UUID) -> [MeetingRecord] {
        let ids = Set(folder(folderID)?.meetingIDs ?? [])
        return meetings.filter { ids.contains($0.id) }
    }

    /// Makes a folder, with the meeting of `meetingID` in it when given.
    @discardableResult
    func createFolder(named name: String, adding meetingID: UUID? = nil) async throws -> UUID {
        var folder = MeetingFolder(name: MeetingFolders.trimmed(name))
        if let meetingID {
            folder.meetingIDs = [meetingID]
        }
        let joined = try await changeFolders { [folder] folders in
            try MeetingFolders.check(folder.name, in: folders)
            folders.append(folder)
        }
        trackFolderAdds(joined, auto: false)
        return folder.id
    }

    func renameFolder(_ id: UUID, to name: String) async throws {
        let name = MeetingFolders.trimmed(name)
        try await changeFolders { folders in
            try MeetingFolders.check(name, in: folders, excluding: id)
            guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
            folders[index].name = name
        }
    }

    /// The meetings stay. The folder's Ask, answer and field go, and a list
    /// that shows the folder shows all meetings.
    func deleteFolder(_ id: UUID) async throws {
        try await changeFolders { $0.removeAll { $0.id == id } }
    }

    /// Adds the meeting to the folder, or takes it out.
    func setFolder(_ folderID: UUID, contains: Bool, for meetingID: UUID) async throws {
        let joined = try await changeFolders { folders in
            guard let index = folders.firstIndex(where: { $0.id == folderID }) else { return }
            folders[index].set(meetingID, contained: contains)
        }
        trackFolderAdds(joined, auto: false)
    }

    /// Add Future Meetings with `adds`: each meeting that links to an event
    /// of the series from now on joins the folder. Not Now and Stop Adding
    /// without: the folder does not add or ask about the series again. The
    /// meetings that it added stay.
    func decideFutureMeetings(of seriesID: String, in folderID: UUID, adds: Bool) async throws {
        try await changeFolders { folders in
            guard let index = folders.firstIndex(where: { $0.id == folderID }) else { return }
            folders[index].decide(seriesID, adds: adds)
        }
    }

    /// The event of the folder's newest recorded meeting whose series the
    /// folder neither adds nor declined: the folder asks about that series.
    func seriesQuestion(in folderID: UUID) -> MeetingEvent? {
        guard let folder = folder(folderID) else { return nil }
        let answered = Set(folder.addsSeries + folder.declinedSeries)
        return meetings(in: folderID).first { record in
            record.status != .planned && record.event?.seriesID.map { !answered.contains($0) } == true
        }?.event
    }

    /// The title of the newest meeting of the series, also in the Trash.
    func seriesTitle(_ seriesID: String) -> String? {
        records.first { $0.event?.seriesID == seriesID }?.event?.title
    }

    /// A record with a new link to `event` joins each folder that adds the
    /// event's series. The store decides on the folders it holds, which can
    /// be newer than `folders`.
    private func addToSeriesFolders(_ id: UUID, event: MeetingEvent?) async {
        guard let seriesID = event?.seriesID else { return }
        do {
            let joined = try await changeFolders { folders in
                for index in folders.indices where folders[index].addsSeries.contains(seriesID) {
                    folders[index].set(id, contained: true)
                }
            }
            trackFolderAdds(joined, auto: true)
        } catch {
            AppLogger.shared.log(.error, "meeting not added to the folders of its series id=\(id.uuidString) error=\(error.localizedDescription)")
        }
    }

    private func trackFolderAdds(_ count: Int, auto: Bool) {
        for _ in 0 ..< count {
            analytics.track(.meetingFolderAdded(auto: auto))
        }
    }

    /// One write of the folders. A folder that the write deletes ends its
    /// Ask, and a list that shows it shows all meetings. Returns how many
    /// times a meeting joined a folder.
    @discardableResult
    private func changeFolders(_ change: @Sendable (inout [MeetingFolder]) throws -> Void) async throws -> Int {
        let written: (folders: [MeetingFolder], revision: Int, joined: Int)
        do {
            written = try await folderStore.change(change)
        } catch {
            AppLogger.shared.log(.error, "meeting folders not saved error=\(error.localizedDescription)")
            throw error
        }
        guard written.revision > folderRevision else { return written.joined }
        folderRevision = written.revision
        let gone = Set(folders.map(\.id)).subtracting(written.folders.map(\.id))
        for id in gone {
            asks.endLibrary(in: .folder(id))
        }
        if case let .folder(id) = listScope, gone.contains(id) {
            listScope = .all
        }
        if written.folders != folders {
            folders = written.folders
            libraryMeetingsChanged()
        }
        return written.joined
    }

    /// Asks across the finished meetings of `scope`, after the index writes
    /// that wait now. A question for a list of open work reads the action
    /// items of the meetings first, a question about the meetings themselves
    /// reads their titles, starts, lengths and invitations, a question for
    /// the items of one kind reads their sections, and a question for the
    /// meetings of a subject reads the search index: when they answer it, no
    /// model runs. False when no model can answer.
    func askLibrary(_ request: MeetingAskRequest, in scope: MeetingLibraryScope) -> Bool {
        if case let .question(question) = request, MeetingOpenWork.mayAsk(question), !summarizedMeetings(in: scope).isEmpty {
            // The meetings of the kind lists: a meeting with no summary counts as not read.
            let records = libraryMeetings(of: .transcriptsAndSummaries, in: scope)
            let started = ContinuousClock.now
            let asked = environment.now()
            asks.startLibraryRead(question, in: scope, meetings: Set(records.map(\.id)), of: .transcriptsAndSummaries) { read in
                await self.askOpenWork(question, in: scope, records: records, read: read, asked: asked, started: started)
            }
            return true
        }
        let asked = answerWithNoModel(request, in: scope, started: .now) || asks.askLibrary(request, in: scope, meetings: libraryMeetings(in: scope), me: Set(settings.selfAddresses), index: index, after: indexWrite)
        if !asked {
            asks.refuse(in: scope)
        }
        return asked
    }

    /// Answers a question about the meetings themselves, for the items of one
    /// kind or for the meetings of a subject, also when no model is ready or
    /// another model work runs.
    /// False for another question: then a model answers.
    private func answerWithNoModel(_ request: MeetingAskRequest, in scope: MeetingLibraryScope, started: ContinuousClock.Instant) -> Bool {
        answerMeetingFacts(request, in: scope, started: started) || listSummaryItems(request, in: scope, started: started)
            || listTopicMeetings(request, in: scope, started: started)
    }

    /// Lists the meetings that hold the subject of a question for the
    /// meetings in which it came up, after the index writes that wait now.
    /// False for another question.
    private func listTopicMeetings(_ request: MeetingAskRequest, in scope: MeetingLibraryScope, started: ContinuousClock.Instant) -> Bool {
        guard case let .question(question) = request, let topic = MeetingTopicMeetings(in: question, now: environment.now(), calendar: .current) else { return false }
        let records = libraryMeetings(of: .transcriptsAndSummaries, in: scope)
        guard !records.isEmpty else { return false }
        let me = Set(settings.selfAddresses)
        let meetings = records.map { MeetingLibraryMeeting($0, me: me) }
        let ids = Set(records.map(\.id))
        let write = indexWrite
        asks.startLibraryRead(question, in: scope, meetings: ids, of: .transcriptsAndSummaries) { read in
            let result: MeetingLibraryResult?
            do {
                result = try await topic.list(of: meetings, question: question, index: self.index, after: write, store: self.store, calendar: .current)
            } catch is CancellationError {
                return
            } catch {
                // The search failed: the model's path reads the meetings.
                result = nil
            }
            guard self.asks.endLibraryRead(read) else { return }
            if let result {
                self.asks.answerSummaryItems(request, in: scope, meetings: ids, with: result, outcome: .topicMeetings, started: started)
            } else if !self.asks.askLibrary(request, in: scope, meetings: self.libraryMeetings(in: scope), me: me, index: self.index, after: self.indexWrite) {
                self.asks.showNeedsModel(in: scope, givingBack: question)
            }
        }
        return true
    }

    private func answerMeetingFacts(_ request: MeetingAskRequest, in scope: MeetingLibraryScope, started: ContinuousClock.Instant) -> Bool {
        guard case let .question(question) = request, let facts = MeetingFacts(in: question, now: environment.now(), calendar: .current) else { return false }
        let records = libraryMeetings(of: .transcriptsAndSummaries, in: scope)
        guard !records.isEmpty else { return false }
        asks.answerMeetingFacts(request, in: scope, meetings: Set(records.map(\.id)), with: facts, started: started)
        return true
    }

    /// The answer of `facts` over the meetings of `answer` as they are now:
    /// a rename or a new invitation shows at once.
    func factsAnswer(_ facts: MeetingFacts, of answer: MeetingLibraryAnswer) -> MeetingFactsAnswer {
        let me = Set(settings.selfAddresses)
        let scope: String? = switch answer.scope {
        case .all: nil
        case .folder: "in this folder"
        case let .person(key): people.person(key).map { "with \($0.name)" }
        case let .company(domain): people.company(domain).map { "with \($0.name)" }
        }
        let picked = records.filter { answer.meetings.contains($0.id) && $0.trashedAt == nil }
        return MeetingFactsAnswer(facts, meetings: picked.map { MeetingFactsAnswer.Meeting($0, me: me) }, scope: scope, calendar: .current)
    }

    /// Reads the sections of the saved summaries for a question for the
    /// items of one kind.
    private func listSummaryItems(_ request: MeetingAskRequest, in scope: MeetingLibraryScope, started: ContinuousClock.Instant) -> Bool {
        let now = environment.now()
        guard case let .question(question) = request, !MeetingLibraryPrompt.namesLength(question),
              let kind = MeetingReportKind(in: question, now: now, calendar: .current)
        else { return false }
        let records = libraryMeetings(of: .transcriptsAndSummaries, in: scope)
        guard !records.isEmpty else { return false }
        let me = Set(settings.selfAddresses)
        let meetings = records.map { MeetingLibraryMeeting($0, me: me) }
        let picked = kind.meetings(of: meetings, now: now)
        if picked.isEmpty, let time = kind.phrase {
            asks.answerNoMeetings(request, in: scope, meetings: Set(records.map(\.id)), of: .transcriptsAndSummaries, from: time)
            return true
        }
        let selfNames = people(of: records).selfNames
        asks.startLibraryRead(question, in: scope, meetings: Set(records.map(\.id)), of: .transcriptsAndSummaries) { read in
            let result: MeetingLibraryResult?
            do {
                result = try await kind.list(of: picked, selfNames: selfNames, now: now, calendar: .current, store: self.store)
            } catch {
                return
            }
            guard self.asks.endLibraryRead(read) else { return }
            if let result {
                self.asks.answerSummaryItems(request, in: scope, meetings: Set(records.map(\.id)), with: result, outcome: .summaryItems, started: started)
            } else if !self.asks.askLibrary(request, in: scope, meetings: self.libraryMeetings(in: scope), me: me, index: self.index, after: self.indexWrite) {
                self.asks.showNeedsModel(in: scope, givingBack: question)
            }
        }
        return true
    }

    /// The first names of the other people of `records`, and those of the
    /// user in the events of all meetings. A colleague with the user's first
    /// name keeps the items with that name.
    private func people(of records: [MeetingRecord]) -> (others: Set<String>, selfNames: Set<String>) {
        let me = Set(settings.selfAddresses)
        let attendees = records.flatMap { $0.event?.attendees ?? [] }
        var others = Set(attendees.filter { !MeetingPeople.isMe($0, me: me) }.compactMap { MeetingPeople.firstName(of: $0.name) })
        others.formUnion(records.compactMap { $0.speakerLabels?.them }.compactMap(MeetingPeople.firstName))
        let selfNames = Set(recordedMeetings.flatMap { $0.event?.attendees ?? [] }.filter { MeetingPeople.isMe($0, me: me) }.compactMap { MeetingPeople.firstName(of: $0.name) })
        return (others, selfNames.subtracting(others))
    }

    /// Answers with the open action items of `records` when the question
    /// names only people, times and meetings that they hold; else asks the
    /// model. Nothing happens when another Ask started during the read.
    private func askOpenWork(_ question: String, in scope: MeetingLibraryScope, records: [MeetingRecord], read: UUID, asked: Date, started: ContinuousClock.Instant) async {
        let groups = await summaryItemGroups(of: records)
        let me = Set(settings.selfAddresses)
        let (names, selfNames) = people(of: records)
        let work = await MeetingOpenWork.read(question, items: groups.flatMap { $0.items.map(\.text) }, names: names, titles: records.map(\.title), selfNames: selfNames)
        guard asks.endLibraryRead(read) else { return }
        let request = MeetingAskRequest.question(question)
        if let work {
            let titled = work.titles.map { titles in Set(records.filter { titles.contains($0.title) }.map(\.id)) }
            let ask = MeetingOpenWorkAsk(work: work, asked: asked, selfNames: selfNames, titled: titled)
            asks.answerOpenWork(request, in: scope, meetings: Set(records.map(\.id)), with: ask, started: started)
        } else if !answerWithNoModel(request, in: scope, started: started), !asks.askLibrary(request, in: scope, meetings: libraryMeetings(in: scope), me: me, index: index, after: indexWrite) {
            asks.showNeedsModel(in: scope, givingBack: question)
        }
    }

    /// Ask All Meetings of a meeting page: the list shows all meetings,
    /// where the answer shows.
    func askAllMeetings(_ request: MeetingAskRequest) -> Bool {
        guard askLibrary(request, in: .all) else { return false }
        listScope = .all
        return true
    }

    /// Asks the failed question of Ask your meetings again, on the current
    /// meetings of its scope and on the model that the settings name now. After a
    /// failed search, the index first writes again the meetings whose last write or
    /// read failed. False when the model is not ready: the failure stays.
    @discardableResult
    func tryAgainLibrary() async -> Bool {
        guard let failure = asks.libraryFailure else { return true }
        await asks.onAskedAgain?()
        guard asks.libraryFailure?.submission.id == failure.submission.id else { return true }
        if failure.error == .searchFailed {
            writeIndex { coordinator in
                for id in await coordinator.index.unusable {
                    await coordinator.writeIndexNow(of: id)
                }
            }
        }
        return askAgain(failure.submission)
    }

    func askLibraryOnThisMac() {
        guard let failure = asks.libraryFailure, let engine = asks.onThisMacEngine else { return }
        askAgain(failure.submission, on: engine)
    }

    @discardableResult
    private func askAgain(_ submission: MeetingLibrarySubmission, on engine: MeetingSummaryEngine? = nil) -> Bool {
        let scope = submission.scope
        return asks.askLibrary(submission.request, in: scope, meetings: libraryMeetings(in: scope), me: Set(settings.selfAddresses), index: index, after: indexWrite, on: engine)
    }

    /// Writes the links of an answer of Ask your meetings: "Weekly product
    /// sync · Today · 00:47", or "… · Summary". A link leaves out the title and
    /// the day that the text before it holds: "Weekly product sync, Tue 16 Dec
    /// 2025. Priya sends the draft." Each stays when that text also holds the
    /// one of another meeting that the model read, and a title of one word
    /// always stays: "Design starts on Monday." A link to the meeting of the
    /// link directly before it shows only "00:47" or "Summary". The link of a
    /// meeting's title row never repeats the title: "16 Jan · Summary". The
    /// link of a meeting row shows only "00:47" or "Summary".
    func linkText(in answer: MeetingLibraryAnswer) -> (MeetingAnswer.Link) -> String {
        let shown = shownRecords()
        // Built at the first link behind a sentence: the title rows of a list
        // do not need them.
        lazy var read = Dictionary(answer.read.compactMap { shown[$0] }.map { ($0.id, (meeting: $0, day: MeetingLibraryPrompt.day($0.startedAt, calendar: .current))) }, uniquingKeysWith: { first, _ in first })
        lazy var allDays = Set(read.values.map(\.day))
        lazy var titles = MeetingTitleSearch(read.values.map(\.meeting.title))
        let today = agenda.today
        return { link in
            if link.start == .meeting, let meeting = shown[link.target.meetingID] {
                return "\(MeetingDayText.text(meeting.startedAt, now: today)) · \(link.target.label)"
            }
            guard !link.repeatsMeeting, link.start != .meetingRow, let (meeting, day) = read[link.target.meetingID] else { return link.target.label }
            let hasTitle = meeting.title.contains(" ") && MeetingTitleSearch.holds(link.context, whole: meeting.title) && titles.titles(in: link.context).allSatisfy { $0 == meeting.title }
            let hasDay = link.context.contains(day) && !allDays.contains { $0 != day && link.context.contains($0) }
            return [
                hasTitle ? nil : meeting.title,
                hasDay ? nil : MeetingDayText.text(meeting.startedAt, now: today),
                link.target.label,
            ].compactMap(\.self).joined(separator: " · ")
        }
    }

    /// "Weekly product sync · Today": the meeting of each link of Ask your
    /// meetings, for its tooltip.
    func linkMeetings() -> (MeetingAnswer.Link) -> String? {
        let shown = shownRecords()
        let today = agenda.today
        return { link in
            shown[link.target.meetingID].map { "\($0.title) · \(MeetingDayText.text($0.startedAt, now: today))" }
        }
    }

    /// The meetings that are not in the Trash, by ID.
    private func shownRecords() -> [UUID: MeetingRecord] {
        Dictionary(meetings.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Opens the cited meeting at its line.
    func openMeeting(at cite: MeetingAnswer.Cite) {
        guard record(cite.meetingID)?.hasTranscript == true else { return }
        pendingReveal = cite
        openMeetingID = cite.meetingID
    }

    /// A summary link of Ask your meetings: the meeting opens on its Summary
    /// tab, and a line that an earlier click left does not show.
    func openSummary(of id: UUID) {
        guard record(id) != nil else { return }
        pendingReveal = nil
        openMeetingTab = .summary
        openMeetingID = id
    }

    /// The cite that the page of `id` shows, once.
    func takeReveal(for id: UUID) -> MeetingAnswer.Cite? {
        guard let cite = pendingReveal, cite.meetingID == id else { return nil }
        pendingReveal = nil
        return cite
    }

    /// At launch: the index gets the finished meetings that it lacks or
    /// holds an older transcript of, and loses the others.
    private func checkIndex() async {
        for record in meetings where record.hasTranscript {
            await syncIndex(record)
        }
        await index.removeAll(except: Set(libraryMeetings.map(\.id)))
    }

    private func syncIndex(_ record: MeetingRecord) async {
        guard let segments = await store.readSegments(of: record.id) else {
            AppLogger.shared.log(.error, "meeting index skipped an unreadable transcript id=\(record.id.uuidString)")
            await index.hide(record.id)
            return
        }
        await index.sync(record, segments: segments)
    }

    /// Puts the meeting's final transcript in the index, or takes the meeting
    /// out when it has none, after the index writes before it.
    private func indexTranscript(of id: UUID) {
        writeIndex { await $0.writeIndexNow(of: id) }
    }

    private func writeIndex(_ write: @escaping (MeetingCoordinator) async -> Void) {
        let previous = indexWrites
        indexWrite += 1
        let number = indexWrite
        let index = index
        indexWrites = Task { [weak self] in
            await previous?.value
            if let self {
                await write(self)
            }
            await index.ended(number)
            if let self, number == self.indexWrite, !self.purgeHeld {
                await index.purge()
            }
        }
    }

    /// One purge rewrites the whole full-text index, so none runs while a
    /// page is open, where each pause in an edit saves, or while Keep
    /// transcripts deletes many meetings.
    private var purgeHeld: Bool {
        pageOnScreen != nil || transcriptLoops > 0
    }

    private func purgeIndexWhenFree() {
        guard !purgeHeld else { return }
        writeIndex { _ in }
    }

    private func writeIndexNow(of id: UUID) async {
        guard let record = record(id), record.hasTranscript else {
            await index.remove(id)
            return
        }
        await syncIndex(record)
    }

    /// The meeting's transcript changed on disk: Asks that read the old
    /// text stop or go, and the index write that follows is queued in the
    /// same turn, so no Ask asked after this reads the old text. Call it
    /// right after the store write: the index write reads the record when it
    /// runs.
    private func transcriptChanged(_ id: UUID, segments: [MeetingSegment]) {
        asks.transcriptChanged(id, segments: segments)
        asks.meetingChanged(id)
        indexTranscript(of: id)
    }

    /// True once `start()` has loaded the meetings; false when that takes
    /// longer than `timeout`. Each waiter resumes once, from whichever comes
    /// first.
    func waitUntilStarted(timeout: Duration) async -> Bool {
        if launched {
            return true
        }
        let id = UUID()
        return await withCheckedContinuation { continuation in
            startWaiters[id] = continuation
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                self?.resumeStartWaiter(id, started: false)
            }
        }
    }

    private func resumeStartWaiter(_ id: UUID, started: Bool) {
        startWaiters.removeValue(forKey: id)?.resume(returning: started)
    }

    /// The summary, notes and transcript of a meeting, read from disk once.
    func listText(for id: UUID) async -> MeetingListText {
        if let cached = listTexts[id] {
            return cached
        }
        let revision = listTextRevision
        // Search matches no line of a file that cannot be read, and reads it
        // again next time.
        let lines = try? await transcript(of: id)
        let notes = try? await store.savedNotes(of: id)
        let summary: String?
        var readAll = lines != nil && notes != nil
        do {
            summary = try await store.savedSummary(of: id)
        } catch {
            summary = nil
            readAll = false
        }
        let text = MeetingListText(summary: summary, notes: notes ?? "", transcript: lines?.map(\.text) ?? [])
        if revision == listTextRevision, readAll {
            listTexts[id] = text
        }
        return text
    }

    /// The meetings of `records` whose title, summary, notes or transcript
    /// holds `query`; nil when the task is cancelled.
    func search(_ records: [MeetingRecord], for query: String) async -> MeetingListMatches? {
        var matches = MeetingListMatches()
        for record in records {
            let line = await listText(for: record.id).line(matching: query)
            guard !Task.isCancelled else { return nil }
            if line != nil || record.title.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                matches.ids.insert(record.id)
            }
            matches.lines[record.id] = line
        }
        return matches
    }

    private func dropListText(_ id: UUID) {
        listTexts[id] = nil
        followUpItemsRead[id] = nil
        listTextRevision += 1
    }

    /// The action items and open questions of the saved summary of a
    /// meeting; nil when its summary cannot be read, which is not the same
    /// as no items.
    func followUpItems(of id: UUID) async -> MeetingFollowUpItems? {
        if let cached = followUpItemsRead[id] {
            return cached
        }
        let revision = listTextRevision
        let summary: String?
        do {
            summary = try await store.savedSummary(of: id)
        } catch {
            AppLogger.shared.log(.error, "meeting summary not read for action items id=\(id.uuidString) error=\(error.localizedDescription)")
            return nil
        }
        let items = MeetingFollowUpItems(summary: summary)
        if revision == listTextRevision {
            followUpItemsRead[id] = items
        }
        return items
    }

    /// The action items of the finished meetings of `records`, newest
    /// meeting first, for Open action items. While a summary is written
    /// again, and after a new summary failed, its meeting shows the items of
    /// the summary before, which no one can check.
    func actionItemGroups(of records: [MeetingRecord]) async -> [MeetingActionItemGroup] {
        await summaryItemGroups(of: records.filter { [.done, .summarizing, .summaryFailed].contains($0.status) }).filter { !$0.items.isEmpty }
    }

    /// The action items of each meeting of `records` whose saved summary was
    /// read, also with no item, newest meeting first.
    func summaryItemGroups(of records: [MeetingRecord]) async -> [MeetingActionItemGroup] {
        var groups: [MeetingActionItemGroup] = []
        for record in records.sorted(by: { $0.startedAt > $1.startedAt }) {
            guard !Task.isCancelled else { break }
            if let items = await followUpItems(of: record.id), items.isSaved {
                groups.append(MeetingActionItemGroup(meetingID: record.id, items: items.items))
            }
        }
        return groups
    }

    /// The meetings of `ids`, newest first, and the action items of their
    /// saved summaries: what an open work answer lists.
    func openWorkSource(of ids: Set<UUID>) async -> (meetings: [MeetingOpenWorkList.Meeting], groups: [MeetingActionItemGroup]) {
        let records = recordedMeetings.filter { ids.contains($0.id) }.sorted { $0.startedAt > $1.startedAt }
        return (records.map(MeetingOpenWorkList.Meeting.init), await summaryItemGroups(of: records))
    }

    /// The meeting's summary is written and no model is about to write it
    /// again.
    func canCheckActionItems(of id: UUID) -> Bool {
        record(id)?.status == .done && !summaryDrafts.isReserved(id)
    }

    /// Checks or unchecks one action item, by its key; false when the
    /// summary cannot change now or the save failed.
    func setActionItem(_ id: UUID, key: String, done: Bool, from place: MeetingActionItemPlace) async -> Bool {
        switch await summaryDrafts.setItem(id, key: key, done: done) {
        case .saved:
            if done {
                analytics.track(.meetingActionItemChecked(place: place))
            }
            return true
        case .unchanged:
            return true
        case .superseded, .refused:
            return false
        }
    }

    static func reminderNotes(of record: MeetingRecord) -> String {
        "From “\(record.title)”, \(reminderDay.string(from: record.startedAt))."
    }

    private static let reminderDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMM yyyy"
        return formatter
    }()

    /// A sync that the reservation skipped runs now.
    private func releaseSummary(_ id: UUID) {
        summaryDrafts.unreserve(id)
        reminderSync.request(id)
    }

    private func reminderSummary(_ id: UUID, saveFirst: Bool) async -> String? {
        guard canCheckActionItems(of: id) else { return nil }
        if saveFirst {
            guard await summaryDrafts.flush(id), canCheckActionItems(of: id) else { return nil }
        } else if summaryDrafts.isUnsaved(id) {
            return nil
        }
        if let text = summaryDrafts.text(id) {
            return text
        }
        let saved: String?
        do {
            saved = try await store.savedSummary(of: id)
        } catch {
            AppLogger.shared.log(.error, "meeting summary not read for reminders id=\(id.uuidString) error=\(error.localizedDescription)")
            return nil
        }
        guard canCheckActionItems(of: id), !summaryDrafts.isUnsaved(id) else { return nil }
        return summaryDrafts.text(id) ?? saved
    }

    /// The transcript as a reader sees it: the shown lines while the meeting
    /// records, else `MeetingTranscript.final(_:of:)`, also while the app
    /// still finishes it.
    func transcript(of id: UUID) async throws -> [MeetingSegment] {
        if let live, live.id == id {
            return live.lines
        }
        let segments = try await store.savedSegments(of: id)
        guard let record = record(id) else { return segments }
        return MeetingTranscript.final(segments, of: record)
    }

    /// nil when the meeting has no summary.
    func summary(of id: UUID) async throws -> String? {
        try await store.savedSummary(of: id)
    }

    func summarySource(of id: UUID) async -> MeetingSummarySource? {
        await store.summarySource(of: id)
    }

    /// "" when the meeting has no notes.
    func notes(of id: UUID) async throws -> String {
        try await store.savedNotes(of: id)
    }

    /// Writes the summary, notes and transcript to `url` as Markdown.
    /// The text that the user typed is saved first, so the file has it.
    func export(_ record: MeetingRecord, to url: URL) async throws {
        await textSaves.finish(record.id)
        let record = self.record(record.id) ?? record
        let markdown = MeetingExport.markdown(
            record: record,
            summary: try await summary(of: record.id),
            notes: try await notes(of: record.id),
            segments: try await transcript(of: record.id)
        )
        try markdown.write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: - Follow-up email

    /// The summary as saved, once the text that the user typed is saved.
    /// Throws when the meeting has no summary file.
    func savedSummary(of id: UUID) async throws -> String {
        await textSaves.finish(id)
        guard let summary = try await store.savedSummary(of: id) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        return summary
    }

    func copyText(_ text: String) {
        environment.copyText(text)
    }

    /// The follow-up email of `record` from `summary`. The day words of a
    /// meeting of an earlier day are dates from the day of the meeting.
    func followUpEmailBody(of record: MeetingRecord, summary: String) -> String {
        MeetingFollowUpEmail.body(summary: summary, of: record, now: environment.now(), calendar: .current)
    }

    /// Opens a new email in the email app; false when no app opened it.
    func openEmail(to addresses: [String], subject: String, body: String) -> Bool {
        let carried = MeetingMail.carries(body)
        if !carried {
            environment.copyText(body)
        }
        guard let url = MeetingMail.url(to: addresses, subject: subject, body: carried ? body : nil),
              environment.openURL(url) else { return false }
        analytics.track(.meetingEmailOpened)
        return true
    }

    // MARK: - Settings

    func updateSettings(_ change: (inout MeetingSettings) -> Void) {
        let before = settings
        change(&settings)
        settingsStore.save(settings)
        updateCallDetection()
        modelWork.availabilityChanged()
        agenda.settings = settings
        if settings.calendarConnected != before.calendarConnected || settings.hiddenCalendarIDs != before.hiddenCalendarIDs {
            Task { await agenda.refresh() }
        } else if settings.remindBeforeMeetings != before.remindBeforeMeetings {
            remind()
        }
    }

    /// Turns the Markdown copy on in the folder that the user chose before,
    /// or off. Each turn on saves every summarized meeting.
    func setMarkdownCopy(_ on: Bool) {
        guard on, let folder = settings.markdownCopyFolder else {
            updateSettings { $0.markdownCopy = false }
            markdownCopies.stop()
            return
        }
        updateSettings { $0.markdownCopy = true }
        markdownCopies.start(in: URL(fileURLWithPath: folder, isDirectory: true))
    }

    /// The user chose the folder of the Markdown copies, also the same one
    /// again: the copy turns on and every summarized meeting is saved there.
    func chooseMarkdownCopyFolder(_ folder: URL) {
        updateSettings {
            $0.markdownCopy = true
            $0.markdownCopyFolder = folder.path
        }
        markdownCopies.start(in: folder)
    }

    /// Before a ChatGPT disconnect: the setting goes back to Automatic, a
    /// summary that ChatGPT writes now stops and runs again on the Mac, and
    /// an Ask on ChatGPT fails.
    func stopUsingChatGPT() {
        if settings.summaryModel == .chatGPT {
            updateSettings { $0.summaryModel = .automatic }
        }
        modelWork.stopUsing(.chatgpt, failure: .signInEnded)
    }

    /// After the API key or the URL of the endpoint is cleared: work on the
    /// endpoint stops, and an Ask on it fails.
    func stopUsingAPIEndpoint() {
        modelWork.stopUsing(.apiEndpoint, failure: .notSetUp)
    }

    /// The summary model for one meeting: the setting, or an on-device model
    /// when the user asked for that for this meeting.
    func summaryChoice(for id: UUID) -> MeetingSummaryModelChoice {
        record(id)?.summaryOnThisMac == true ? .automatic : settings.summaryModel
    }

    func chooseCallStartAction(_ action: MeetingCallStartAction) {
        updateSettings { $0.callStartAction = action }
    }

    /// Saves the list that the template editor shows. When the Default
    /// template is not in it any more, General is the default again.
    /// Names are trimmed, and a template with no name is refused.
    /// `baseline` is the list the editor opened with: only its changes are saved.
    func saveTemplates(_ drafts: [MeetingTemplate], since baseline: [MeetingTemplate]) async throws {
        let drafts = drafts.map { template in
            var template = template
            template.name = template.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return template
        }
        if let unnamed = drafts.first(where: { $0.name.isEmpty }) {
            throw MeetingTemplateError.emptyName(templateID: unnamed.id)
        }
        let list = try await templates.save(drafts, since: baseline)
        if settings.templateID != MeetingTemplate.automaticID, !list.contains(where: { $0.id == settings.templateID }) {
            updateSettings { $0.templateID = MeetingTemplate.general.id }
        }
    }

    // MARK: - Calendar

    /// Connect Calendar: asks macOS for access the first time. When access is
    /// off, the calendar still counts as connected, so the page says how to
    /// turn it on.
    func connectCalendar() async {
        if agenda.access != .granted {
            _ = await agenda.requestAccess()
        }
        updateSettings {
            $0.calendarConnected = true
            $0.calendarCardAnswered = true
        }
    }

    /// Not Now on the "Connect your calendar" card.
    func declineCalendar() {
        updateSettings { $0.calendarCardAnswered = true }
    }

    /// Stop Using Calendar: Suniye reads no event until Connect Calendar.
    func stopUsingCalendar() {
        updateSettings { $0.calendarConnected = false }
    }

    func showCalendar(_ id: String, _ shown: Bool) {
        updateSettings { settings in
            settings.hiddenCalendarIDs.removeAll { $0 == id }
            if !shown {
                settings.hiddenCalendarIDs.append(id)
            }
        }
    }

    /// After each read of the calendar: the reminders, and the end of the
    /// "Don't Remind" choices of events that ended.
    private func calendarRefreshed() async {
        let now = environment.now()
        let ended = settings.unremindedEventIDs.filter { $0.start.addingTimeInterval(MeetingEvent.reminderStay) < now }
        if !ended.isEmpty {
            updateSettings { $0.unremindedEventIDs.removeAll { ended.contains($0) } }
        }
        remind()
        await emptyExpiredTrash(now: agenda.now)
        let expired = meetings.filter { record in
            record.status == .planned && record.followUpOf != nil && !notesDrafts.isHeld(record.id) && !comingUpShows(record)
        }
        for record in expired {
            await unplan(record.id)
        }
    }

    // MARK: - Reminders

    /// Hands each reminder that is due to the cards, once, and wakes for the
    /// next one. A reminder whose event left the calendar, or all of them
    /// when reminders are off, go.
    private func remind() {
        reminderTimer?.cancel()
        reminderTimer = nil
        let events = settings.remindBeforeMeetings ? agenda.upcoming : []
        closeCards { card in
            guard case let .reminder(event) = card else { return false }
            return !events.contains { $0.id == event.id }
        }
        let now = environment.now()
        let schedule = MeetingReminderSchedule(events: events, reminded: remindedEvents.union(settings.unremindedEventIDs), now: now)
        for event in schedule.due {
            remindedEvents.insert(event.id)
            showCard(.reminder(event), for: event.start.addingTimeInterval(MeetingEvent.reminderStay).timeIntervalSince(now))
        }
        guard let wakeAt = schedule.wakeAt else { return }
        reminderTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wakeAt.timeIntervalSince(now)))
            guard !Task.isCancelled else { return }
            self?.remind()
        }
    }

    /// Join and Record, or Record, on the reminder. During another recording
    /// it stops that one first, once the new one can start.
    func recordReminder(joins: Bool) async {
        guard case let .reminder(event) = callCard else { return }
        answerCallCard(.record)
        await stopAndStart { await startRecording(for: event, joins: joins) }
    }

    /// The event records: its reminder ends, and does not come.
    private func endReminder(of id: MeetingEventID) {
        remindedEvents.insert(id)
        closeCards { $0.isReminder(of: id) }
    }

    /// Join Without Recording on the reminder.
    func joinReminder() {
        guard case let .reminder(event) = callCard, let link = event.callLink else { return }
        answerCallCard(.notNow)
        _ = environment.openURL(link.url)
    }

    /// Not Now, or Keep Recording, on the reminder.
    func dismissReminder() {
        guard case .reminder = callCard else { return }
        answerCallCard(.notNow)
    }

    /// Don't Remind for This Event: also after a relaunch, until the event
    /// ends.
    func stopReminding() {
        guard case let .reminder(event) = callCard else { return }
        answerCallCard(.never)
        updateSettings { $0.unremindedEventIDs.append(event.id) }
    }

    // MARK: - Events

    /// The record of the notes typed on the event page before the meeting.
    func plannedRecord(for event: MeetingEvent) -> MeetingRecord? {
        meetings.first { $0.status == .planned && $0.event?.isSame(as: event) == true }
    }

    /// The meetings that recorded, without the notes of events that did not.
    var recordedMeetings: [MeetingRecord] {
        meetings.filter { $0.status != .planned }
    }

    /// The recorded meetings of a repeating event before `date`, newest first.
    func series(_ seriesID: String, before date: Date) -> [MeetingRecord] {
        recordedMeetings
            .filter { $0.event?.seriesID == seriesID && $0.startedAt < date }
            .sorted { $0.startedAt > $1.startedAt }
    }

    /// The meeting that the Last time card of `event` reads: the meeting
    /// that its planned record links as follow-up, else the last recorded
    /// meeting of its series. A link to a meeting in the Trash, or to a
    /// deleted one, counts as no link.
    func lastTimeMeeting(for event: MeetingEvent, planID: UUID) -> MeetingRecord? {
        if let linkedID = record(planID)?.followUpOf, let linked = recordedMeetings.first(where: { $0.id == linkedID }) {
            return linked
        }
        return event.seriesID.flatMap { series($0, before: event.start).first }
    }

    /// Links the event of the planned record to an earlier meeting as its
    /// follow-up, or removes the link with nil. Nothing changes when the
    /// write fails, or when a recording takes the plan.
    func linkFollowUp(_ planID: UUID, to meetingID: UUID?) async throws {
        guard isLinkable(planID) else { return }
        let linked: MeetingRecord
        do {
            linked = try await store.update(planID) { record in
                guard record.status == .planned else { return }
                record.followUpOf = meetingID
            }
        } catch {
            AppLogger.shared.log(.error, "meeting follow-up link not saved id=\(planID.uuidString) error=\(error.localizedDescription)")
            throw error
        }
        guard isLinkable(planID) else { return }
        apply(linked)
    }

    private func isLinkable(_ planID: UUID) -> Bool {
        startingPlanID != planID && record(planID)?.status == .planned
    }

    /// The meeting that recorded the event, else the event's page: the page
    /// of its planned record, made now when it has none. Throws when that
    /// record cannot be saved.
    func openEvent(_ event: MeetingEvent) async throws {
        if let record = recordedMeetings.first(where: { $0.event?.isSame(as: event) == true }) {
            openMeetingID = record.id
        } else {
            openMeetingID = try await plan(event)
        }
    }

    /// The record of the event's notes.
    private func plan(_ event: MeetingEvent) async throws -> UUID {
        if let record = plannedRecord(for: event) {
            return record.id
        }
        let record = MeetingRecord.planned(for: event, templateID: settings.templateID)
        do {
            try await store.create(record)
        } catch {
            AppLogger.shared.log(.error, "meeting plan not saved error=\(error.localizedDescription)")
            throw error
        }
        if let other = plannedRecord(for: event) {
            try? await store.delete(record.id)
            return other.id
        }
        insertInOrder(record)
        await addToSeriesFolders(record.id, event: event)
        return record.id
    }

    private func comingUpShows(_ plan: MeetingRecord) -> Bool {
        agenda.upcoming.contains { plan.event?.isSame(as: $0) == true }
    }

    private func insertInOrder(_ record: MeetingRecord) {
        records.insert(record, at: records.firstIndex { $0.startedAt < record.startedAt } ?? records.endIndex)
    }

    /// The event page closed or left the screen: a planned record with no
    /// notes goes, unless its page is still open, a page or a starting
    /// recording holds it, the last save of its notes failed, or it has a
    /// follow-up link and Coming up shows its event or the calendar's answer
    /// is not known yet.
    func unplan(_ id: UUID) async {
        await textSaves.finish(id)
        guard (try? await store.savedNotes(of: id))?.allSatisfy(\.isWhitespace) == true, textSaves.failure(.notes, of: id) == nil,
              id != openMeetingID, id != startingPlanID, let plan = record(id), plan.status == .planned, !notesDrafts.isHeld(id),
              plan.followUpOf == nil || agenda.knowsUpcoming && !comingUpShows(plan) else { return }
        records.removeAll { $0.id == id }
        do {
            try await store.delete(id)
        } catch {
            AppLogger.shared.log(.error, "empty meeting plan not deleted id=\(id.uuidString) error=\(error.localizedDescription)")
        }
    }

    /// Join and Record: opens the call link, when the event has one, and
    /// starts the recording at once, before the call connects.
    func startRecording(for event: MeetingEvent, joins: Bool) async {
        if joins, let link = event.callLink {
            _ = environment.openURL(link.url)
        }
        do {
            try await startMeeting(source: .manual, event: event)
        } catch {
            host?.meetingCouldNotStart(error)
        }
    }

    /// A page that closed while the app was open, or a quit, can leave a
    /// planned record with no notes. One with a follow-up link waits for
    /// the calendar read.
    private func deleteEmptyPlans() async {
        for record in meetings where record.status == .planned && record.followUpOf == nil {
            await unplan(record.id)
        }
    }

    // MARK: - Recording

    /// `event` is the calendar event the user started the recording for: the
    /// recording follows only a call of its call service, when it has a call
    /// link. Without one, the recording links to the event that runs or
    /// starts in 15 minutes or less, unless `findsEvent` is false.
    func startMeeting(
        source: MeetingSource,
        callApp: MeetingCallApp? = nil,
        event chosen: MeetingEvent? = nil,
        findsEvent: Bool = true
    ) async throws {
        guard live == nil, !isStarting else { throw MeetingStartError.alreadyRecording }
        isStarting = true
        defer { isStarting = false }
        try await checkCanStart()

        let startedAt = environment.now()
        let event = chosen ?? (findsEvent ? MeetingAgenda.event(for: startedAt, callApp: callApp, in: agenda.upcoming) : nil)
        // The recording takes the record of the notes typed before it.
        let plan = event.flatMap { plannedRecord(for: $0) }
        let id = plan?.id ?? UUID()
        startingPlanID = plan?.id
        defer { startingPlanID = nil }
        let startChoice = host?.meetingInputDeviceID
        let recorder = MeetingRecorder(
            sources: environment.makeSources(startChoice),
            audioURL: { [store] in store.audioURL($0, for: id) },
            uptime: environment.uptime
        )
        var record = MeetingRecord(
            id: id,
            title: callApp?.title ?? MeetingRecord.defaultTitle,
            startedAt: startedAt,
            tracks: recorder.tracks,
            callAppName: callApp?.name,
            callAppBundleID: callApp?.bundleID,
            templateID: settings.templateID,
            callPlayedOnSpeakers: environment.callPlaysOnSpeakers()
        )
        record.link(to: event)
        if let event {
            endReminder(of: event.id)
        }
        try await store.create(record)
        do {
            try await beginSession(
                record: record,
                plan: plan,
                source: source,
                recorder: recorder,
                startChoice: startChoice,
                callApp: callApp,
                service: chosen?.callLink?.service
            )
        } catch {
            try? await store.discardRecording(id, restoring: plan)
            throw error
        }
        records.removeAll { $0.id == id }
        records.insert(record, at: 0)
        // A recording that takes a planned record keeps its folders.
        if plan == nil {
            await addToSeriesFolders(id, event: event)
        }
    }

    /// Continue Recording is in the menu of a recorded meeting that has its
    /// transcript and ended before now.
    func canOffer(_ record: MeetingRecord) -> Bool {
        !record.tracks.isEmpty && record.hasTranscript && record.trashedAt == nil
            && record.endedAt.map { $0 <= environment.now() } == true
    }

    /// Continue Recording can start: nothing records or starts, and no
    /// transcript pass or summary work holds the meeting.
    func canContinue(_ record: MeetingRecord) -> Bool {
        canOffer(record) && live == nil && !isStarting && transcriptPasses[record.id] == nil
            && !summaryDrafts.isReserved(record.id)
    }

    /// Records new audio into the finished meeting `id`. The earlier
    /// transcript stays as it is, and the new lines follow it.
    func continueRecording(_ id: UUID) async throws {
        try await continueMeeting(id, source: .manual, callApp: nil)
    }

    /// The start saves the typed text and stops the summary work, as Move to
    /// Trash does, then readies the audio and writes the record once. Until
    /// the recording starts, the meeting's summary is reserved and its text
    /// cannot be edited. A failure leaves the meeting as the summary work
    /// left it, less talk after the call end and an Ask answer that read it.
    private func continueMeeting(_ id: UUID, source: MeetingSource, callApp: MeetingCallApp?) async throws {
        guard live == nil, !isStarting else { throw MeetingStartError.alreadyRecording }
        guard let current = record(id), canContinue(current) else { throw MeetingStartError.notContinuable }
        isStarting = true
        defer { isStarting = false }
        try await checkCanStart()
        guard let checked = record(id), canOffer(checked), transcriptPasses[id] == nil, summaryDrafts.reserve(id) else {
            throw MeetingStartError.notContinuable
        }
        continuingID = id
        defer {
            continuingID = nil
            releaseSummary(id)
        }
        host?.endMeetingTextEditing()
        if let unsaved = await settleWork(of: id) {
            throw MeetingStartError.couldNotStart(unsaved.error.localizedDescription)
        }
        do {
            guard let settled = record(id), canOffer(settled), transcriptPasses[id] == nil else {
                throw MeetingStartError.notContinuable
            }
            try await startContinuation(of: settled, source: source, callApp: callApp)
        } catch {
            requeueSummary(id)
            throw error
        }
    }

    private func startContinuation(of settled: MeetingRecord, source: MeetingSource, callApp: MeetingCallApp?) async throws {
        let id = settled.id
        let oldSummarySource = await sourceForOldSummary(of: id)
        let earlier = try await store.savedSegments(of: id)
        let oldTimeline = MeetingTimeline(pauses: settled.pauses)
        let end = settled.endedAt.map { oldTimeline.audioSeconds(forWallSeconds: $0.timeIntervalSince(settled.startedAt)) } ?? 0
        // Rounded up, so the timeline puts the new first sample after the end.
        let endPosition = Int((end * Double(MeetingAudioFormat.sampleRate)).rounded(.up))
        let audio = try await store.prepareContinuation(of: id, tracks: settled.tracks, after: max(endPosition, earlier.map(\.audioEnd).max() ?? 0))
        let gapStart = oldTimeline.wallSeconds(forSample: audio.position)
        var started = settled
        started.pauses.append(MeetingPause(start: gapStart, end: max(gapStart, environment.now().timeIntervalSince(settled.startedAt)), endedMeeting: true))
        started.status = .recording
        started.endedAt = nil
        started.transcriptEnd = nil
        started.transcriptFailure = nil
        // One flag filters the echo of the whole meeting when it is
        // transcribed again, and a missed echo is the larger error.
        started.callPlayedOnSpeakers = settled.callPlayedOnSpeakers || environment.callPlaysOnSpeakers()
        started.audioStart = audio.audioStart
        started.recordingStart = audio.position
        do {
            try await deleteAnswer(of: id, readingPast: settled.transcriptEnd)
            _ = try await store.update(id) { $0.takeRecordingState(of: started) }
        } catch {
            await store.restoreAudio(of: id, to: audio.lengths)
            throw error
        }
        let startChoice = host?.meetingInputDeviceID
        let recorder = MeetingRecorder(
            sources: environment.makeSources(startChoice).filter { settled.tracks.contains($0.key) },
            audioURL: { [store] in store.audioURL($0, for: id) },
            firstPosition: audio.position,
            appends: audio.appends,
            uptime: environment.uptime
        )
        let continuation = MeetingContinuation(earlier: MeetingTranscript.final(earlier, of: settled), keepsSummary: store.hasSummary(of: id))
        var record = self.record(id) ?? started
        record.takeRecordingState(of: started)
        do {
            try await beginSession(
                record: record,
                plan: nil,
                source: source,
                recorder: recorder,
                startChoice: startChoice,
                callApp: callApp,
                service: nil,
                continuation: continuation
            )
        } catch {
            var failure = error
            do {
                _ = try await store.update(id, keepsFailedChange: true) { $0.takeRecordingState(of: settled) }
            } catch {
                AppLogger.shared.log(.error, "meeting continuation not undone id=\(id.uuidString) error=\(error.localizedDescription)")
                failure = error
            }
            await store.restoreAudio(of: id, to: audio.lengths)
            throw failure
        }
        // A rename during the start is in memory and on disk, not in `record`.
        if var current = self.record(id) {
            current.takeRecordingState(of: started)
            apply(current)
        }
        if writeFailure?.meetingID == id {
            writeFailure = nil
        }
        closeCards { $0.isFewWords(about: id) }
        if let oldSummarySource {
            do {
                try await store.saveSummarySource(oldSummarySource, for: id)
            } catch {
                AppLogger.shared.log(.error, "meeting summary source not saved id=\(id.uuidString) error=\(error.localizedDescription)")
            }
        }
    }

    /// Deletes the saved Ask answer of `id` that reads past `cut`, or that
    /// cannot be read: once the cut goes, nothing hides that talk from it.
    private func deleteAnswer(of id: UUID, readingPast cut: Int?) async throws {
        guard let cut else { return }
        let answer = await store.answer(of: id)
        guard answer?.readsPast(cut) ?? true else { return }
        try await store.deleteAnswer(of: id)
        asks.recordingCut(id, at: cut)
    }

    /// Starts the recorder of `record` and makes it the live meeting. On a
    /// failure the caller undoes the record.
    private func beginSession(
        record: MeetingRecord,
        plan: MeetingRecord?,
        source: MeetingSource,
        recorder: MeetingRecorder,
        startChoice: String?,
        callApp: MeetingCallApp?,
        service: MeetingCallService?,
        continuation: MeetingContinuation? = nil
    ) async throws {
        let id = record.id
        let speech = MeetingSpeechWatch(makeDetector: environment.makeSpeechDetector)
        let transcriber = makeTranscriber(for: id, tracks: recorder.tracks, file: .transcript, audioStart: record.audioStart, in: store)
        let session = MeetingSession(
            record: record,
            plan: plan,
            source: source,
            continuation: continuation,
            recorder: recorder,
            speech: speech,
            transcriber: transcriber
        )
        session.speechCountsFrom = continuation == nil ? nil : session.startElapsed
        session.followsCall = callApp != nil
        session.startChoice = startChoice
        session.microphoneFollow.countsFrom = recorder.position(of: .you)
        // The recorder's queue keeps its output and events in order, and so
        // do the streams of the speech watch and the transcriber, and the
        // main queue.
        recorder.onOutput = { output in
            speech.enqueue(output)
            transcriber.enqueue(.audio(output))
        }
        recorder.onEvent = { [weak self, weak session] event in
            switch event {
            case .paused:
                transcriber.enqueue(.paused)
            case let .trackFailed(track, _):
                transcriber.enqueue(.trackFailed(track))
            default:
                break
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let session else { return }
                    self?.handle(event, from: session)
                }
            }
        }
        await speech.start()
        await transcriber.startLive(callPlaysOnSpeakers: record.callPlayedOnSpeakers) { [weak self, weak session] shown in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let session else { return }
                    let linesChanged = session.transcript.lines.count != shown.lines.count
                    session.transcript = shown
                    if linesChanged {
                        self?.dropListText(id)
                    }
                }
            }
        }
        recorder.setMicrophoneMuted(dictationCaptures)
        // The microphone would hear the playback. No await from here to
        // `live`, so no Play comes in between.
        playback.close()
        do {
            if continuation != nil, let callApp {
                if !isRejoinable(id, app: callApp) {
                    throw MeetingStartError.rejoinGone
                }
            } else if source == .automatic, let callApp, !detector.holdsConfirmedCall(callApp) {
                throw MeetingStartError.callGone
            }
            try recorder.start()
        } catch {
            speech.stop()
            await transcriber.cancel()
            throw error as? MeetingStartError ?? MeetingStartError.couldNotStart(error.localizedDescription)
        }
        // No await between the start and `live`: `handle` drops the events of
        // a session that is not live, and the recorder sends some at once.
        live = session
        callEndedMeeting = nil
        updateMicrophoneSilence()
        audioOnMac.insert(id)
        if case let .offer(offered, _, _) = callCard {
            closeCallCard()
            if offered != callApp {
                detector.postponeCall(offered)
            }
        }
        detector.recordingStarted(call: callApp, service: service)
        startPass(of: session)
        checkLive(session)
        // Only a rejoin continues a meeting with a call app.
        let continued: MeetingContinued = continuation == nil ? .notContinued : callApp == nil ? .menu : .rejoin
        analytics.track(.meetingStarted(source: source, continued: continued))
        AppLogger.shared.log(.info, "meeting started id=\(id.uuidString) source=\(source.rawValue) tracks=\(recorder.tracks.map(\.rawValue).joined(separator: ",")) continues=\(continuation != nil)")
    }

    /// Stop and Record: stops the meeting that records, once a new one can
    /// start, and runs `start`. A call that waited for the stop asks only
    /// when nothing records after it.
    private func stopAndStart(_ start: () async -> Void) async {
        guard live != nil else { return await start() }
        do {
            try await checkCanStart()
        } catch {
            host?.meetingCouldNotStart(error)
            return
        }
        if let session = await endRecording(.user, endingAt: nil, startsAnother: true) {
            Task { await finishStopped(session) }
        }
        await start()
        if live == nil {
            detector.sendWaitingCall()
        }
    }

    /// Room on the disk and microphone access.
    private func checkCanStart() async throws {
        if let free = environment.freeDiskBytes(), free < Self.minimumFreeBytes {
            throw MeetingStartError.notEnoughSpace
        }
        guard await host?.requestMeetingMicrophoneAccess() == true else {
            throw MeetingStartError.noMicrophoneAccess
        }
    }

    func pause() async {
        guard let session = live, !session.isPaused, !session.isStopping, let position = session.recorder.pause() else { return }
        closeCards { $0.isAboutTheMicrophone }
        // From the files, which can be a little behind the clock or ahead of
        // it: the first line after the pause can start at `position`.
        let start = MeetingTimeline(pauses: session.record.pauses).wallSeconds(forSample: position)
        await update(session.id) {
            $0.pauses.append(MeetingPause(start: start))
            $0.status = .paused
        }
    }

    /// Stays paused when no track starts again.
    func resume() async throws {
        guard let session = live, session.isPaused, !session.isStopping else { return }
        // Before the sources open, as in the recorder: their start is
        // recorded time.
        let now = wallSeconds(of: session)
        try session.recorder.resume()
        await update(session.id) {
            if let last = $0.pauses.indices.last, $0.pauses[last].end == nil {
                $0.pauses[last].end = max($0.pauses[last].start, now)
            }
            $0.status = .recording
        }
    }

    /// Stops the recording, then writes the transcript and queues the summary.
    func stop(_ reason: MeetingStopReason = .user) async {
        if reason == .sleep {
            callEndedMeeting = nil
        }
        await stop(reason, endingAt: nil)
    }

    /// `cut` ends the meeting before now: the transcript keeps no line that
    /// starts after it.
    private func stop(_ reason: MeetingStopReason, endingAt cut: Date?) async {
        guard let session = await endRecording(reason, endingAt: cut) else { return }
        await finishStopped(session)
    }

    /// Stops the capture and ends the live session; nil when nothing records
    /// or a stop already runs. `startsAnother` is true when a new recording
    /// starts at once.
    private func endRecording(_ reason: MeetingStopReason, endingAt cut: Date?, startsAnother: Bool = false) async -> MeetingSession? {
        // A paused recording gives no call back: a new recording would
        // record the talk that the user paused for.
        guard let session = beginStop(endingAt: cut, keepsCallForWake: reason == .sleep && live?.isPaused == false) else { return nil }
        if reason == .sleep {
            sleepStoppedMeeting = session.id
        }
        callEndedMeeting = reason == .callEnded && !startsAnother ? session.endedCall.map { (session.id, $0) } : nil
        let now = wallSeconds(of: session)
        let end = cut.map { min(now, max(0, $0.timeIntervalSince(session.record.startedAt))) } ?? now
        await session.silenceWrite?.value
        await update(session.id) {
            $0.end(atWallSeconds: end)
            if cut != nil {
                $0.transcriptEnd = MeetingTimeline(pauses: $0.pauses).audioPosition(forWallSeconds: end)
            }
            $0.status = .finishing
        }
        // The call's end can be before lines that an Ask read: a silent call
        // ends where its sound stopped.
        if let cut = session.record.transcriptEnd {
            asks.recordingCut(session.id, at: cut)
        }
        live = nil
        if reason.startsWaitingCalls, !startsAnother {
            detector.sendWaitingCall()
        }
        AppLogger.shared.log(.info, "meeting stopped id=\(session.id.uuidString) reason=\(reason.rawValue)")
        trackEnd(of: session, atWallSeconds: end, reason: reason)
        switch reason {
        case .timeLimit:
            onNotice?(.stoppedAtTimeLimit(session.id, after: session.recordingLimit))
        case .noSpeech:
            onNotice?(.stoppedWithoutSpeech(session.id, after: environment.speechlessLimit))
        case .diskFull:
            onNotice?(.stoppedByDiskFull(session.id))
        case .writeFailed:
            onNotice?(.stoppedByWriteError(session.id))
        case .user, .callEnded, .sleep, .quit:
            break
        }
        transcriptPasses[session.id] = MeetingTranscriptPass(kind: .first, waiting: !session.passStarted)
        return session
    }

    /// Writes the transcript of a stopped recording.
    private func finishStopped(_ session: MeetingSession) async {
        await trackLiveTranscript(of: session)
        await session.transcriber.endLive()
        if let callEnd = record(session.id)?.transcriptEnd {
            // A chunk decoded during the call can hold talk after its end.
            do {
                let lines = try await store.savedSegments(of: session.id)
                try await store.replaceSegments(lines.filter { ($0.chunkEnd ?? $0.audioEnd) <= callEnd }, of: session.id)
            } catch {
                AppLogger.shared.log(.error, "meeting lines after the call end not dropped id=\(session.id.uuidString) error=\(error.localizedDescription)")
            }
            await store.cutAudio(of: session.id, afterSample: callEnd)
        }
        session.finish(.stop)
        await session.pass?.value
    }

    /// Mute Microphone: the "You" track records silence until the user turns
    /// it off or the meeting stops. The call app still sends the user's voice.
    /// A dictation silences the track too, and its end keeps the mute.
    func setMicrophoneMuted(_ muted: Bool) {
        guard let session = live, !session.isStopping else { return }
        session.microphoneMuted = muted
        updateMicrophoneSilence()
    }

    /// A call track that cannot start again shows as a failed track.
    func restartCallAudio() {
        live?.recorder.restartCallAudio()
    }

    /// Sleep stops the recording and saves it, and call detection waits
    /// for the unlock. A wake that still waits for the unlock waits for the
    /// next wake. An offer would end on its timer during the sleep: it
    /// closes with no answer, and its call starts again after the unlock
    /// when the stop gives no other call back.
    func systemWillSleep() async {
        unlockWait?.cancel()
        unlockWait = nil
        let offered = callCard?.offeredCall
        if offered != nil {
            closeCallCard()
            rejoinOffer = nil
        }
        detector.systemWillSleep(offered: offered)
        await stop(.sleep)
    }

    /// Once the screen is unlocked after a wake: the notice of the recording
    /// that the sleep stopped, and its call starts again when it goes on.
    /// Nobody sees a card or a recording that starts on the lock screen.
    func systemDidWake() {
        unlockWait?.cancel()
        let interval = environment.screenLockCheckInterval
        unlockWait = Task { [weak self] in
            while self?.environment.screenIsLocked() == true {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
            }
            guard !Task.isCancelled, let self else { return }
            self.unlockWait = nil
            self.userReturnedAfterSleep()
        }
    }

    private func userReturnedAfterSleep() {
        if let id = sleepStoppedMeeting {
            sleepStoppedMeeting = nil
            if record(id) != nil {
                onNotice?(.stoppedBySleep(id))
            }
        }
        detector.systemDidWake()
    }

    /// A quit must wait for `prepareForQuit()`: something records, a text
    /// save waits, runs or failed, a summary edit is not saved, or a record
    /// write failed.
    var needsQuitWork: Bool {
        live != nil || !textSaves.isIdle || textSaves.hasFailures || summaryDrafts.hasUnsavedText || store.hasUnsaved
    }

    /// Saves the text that the user typed, retries each save that failed
    /// once, stops the recording, and writes the records whose write failed.
    /// A save that fails again is lost: the quit goes on.
    func prepareForQuit() async {
        summaryDrafts.saveAllUnsaved()
        await textSaves.finish()
        textSaves.retryFailures()
        await textSaves.finish()
        await stopForQuit()
        await store.saveUnsaved()
    }

    /// Before the app quits: stops the recording and saves it. The next
    /// launch shows it with Finish Transcript.
    func stopForQuit() async {
        guard let session = beginStop() else { return }
        let end = wallSeconds(of: session)
        await session.silenceWrite?.value
        await update(session.id) { $0.end(atWallSeconds: end) }
        live = nil
        await session.transcriber.cancel()
        session.finish(.abandon)
        AppLogger.shared.log(.info, "meeting stopped for quit id=\(session.id.uuidString)")
        trackEnd(of: session, atWallSeconds: end, reason: .quit)
        await trackLiveTranscript(of: session)
    }

    /// Finishes the transcript of a meeting from its audio files: after a
    /// quit or a crash, or when the user asks again after a failed finish.
    func finishTranscript(_ id: UUID) {
        queuePass(id, kind: .first)
    }

    /// The audio is on the Mac, the transcript is final, and no new
    /// transcript is being written for the meeting.
    func canTranscribeAgain(_ record: MeetingRecord) -> Bool {
        hasWholeAudio(record) && transcriptPasses[record.id] == nil && continuingID != record.id
    }

    /// The transcript is final, and audio on the Mac starts at the start of
    /// the meeting: play and Transcribe Again read the files from there. A
    /// continuation that found no audio starts files that cover only the
    /// new part.
    func hasWholeAudio(_ record: MeetingRecord) -> Bool {
        audioOnMac.contains(record.id) && record.status.hasFinalTranscript && record.audioStart == 0
    }

    /// The page shows no player for audio that the next check deletes; audio
    /// that is open in the player stays playable until then.
    func hasPlayableAudio(_ record: MeetingRecord) -> Bool {
        hasWholeAudio(record) && (!audioExpired(record) || playback.meetingID == record.id)
    }

    /// Writes the transcript again from the kept audio, with the transcript
    /// model set now. The transcript stays until the new one is complete, and
    /// the summary is not written again.
    func transcribeAgain(_ id: UUID) {
        guard let record = record(id), canTranscribeAgain(record) else { return }
        queuePass(id, kind: .again)
    }

    /// The model that a transcript pass started now uses, by name.
    var transcriptModelName: String? {
        (settings.transcriptModel ?? loadedModel).map { ASRModelCatalog.entry(for: $0).displayName }
    }

    // MARK: - Calls

    /// Record on the offer card. During another recording: Stop and Record.
    /// The recording links to the event that the card named, or to none.
    func recordOfferedCall() async {
        guard case let .offer(app, event, confirmed) = callCard else { return }
        answerCallCard(.record)
        await stopAndStart {
            switch rejoinDecision(for: app, confirmed: confirmed, event: event) {
            case let .ask(record), let .resume(record):
                if await rejoin(record.id, app: app, source: .offer) {
                    return
                }
            case .startNew:
                break
            }
            await startForCall(app, source: .offer, event: event, findsEvent: false)
        }
    }

    /// Not Now on the offer card. During another recording: Keep Recording.
    func declineOffer() {
        guard case .offer = callCard else { return }
        answerCallCard(live == nil ? .notNow : .keepRecording)
    }

    func neverAsk(for app: MeetingCallApp) {
        guard case let .offer(offered, _, _) = callCard, offered == app else { return }
        answerCallCard(.never)
        guard !settings.neverAskBundleIDs.contains(app.bundleID) else { return }
        updateSettings { $0.neverAskBundleIDs.append(app.bundleID) }
    }

    /// Cancel on the card of a recording that started by itself: the
    /// recording and its files go. A planned record that it took comes back
    /// with its notes.
    func cancelAutomaticRecording() async {
        guard case .startedAutomatically = callCard else { return }
        answerCallCard(.cancel)
        guard let session = beginStop() else { return }
        let end = wallSeconds(of: session)
        await session.transcriber.cancel()
        session.finish(.abandon)
        await session.silenceWrite?.value
        // The answer goes first, so no Ask or Add to Notes writes one after
        // the queued writes end.
        asks.forget(session.id)
        await textSaves.finish(session.id)
        // The planned record that comes back keeps its notes, not the title
        // or the text of the recording.
        textSaves.forget(session.id, except: session.plan == nil ? nil : .notes)
        do {
            try await store.discardRecording(session.id, restoring: session.plan)
        } catch {
            AppLogger.shared.log(.error, "canceled meeting not discarded id=\(session.id.uuidString) error=\(error.localizedDescription)")
        }
        // No await from here to the end: a new recording of the event finds
        // its planned record.
        live = nil
        audioOnMac.remove(session.id)
        records.removeAll { $0.id == session.id }
        dropListText(session.id)
        if let plan = session.plan {
            insertInOrder(plan)
        }
        AppLogger.shared.log(.info, "meeting canceled id=\(session.id.uuidString)")
        trackEnd(of: session, atWallSeconds: end, reason: .user)
    }

    /// Stop Now on the countdown of a recording that started by itself: the
    /// meeting ends when the call did. Stop Recording on the card of a
    /// recording that the user started: it stops now, and keeps the talk
    /// after the call.
    func stopEndedCall() async {
        guard case let .callEnded(_, _, endedAt, stopsAt) = callCard else { return }
        countAnswer(.stopNow)
        await stop(.callEnded, endingAt: stopsAt == nil ? nil : endedAt)
    }

    /// Stop Now on the no-speech card.
    func stopWithoutSpeech() async {
        guard case .noSpeech = callCard else { return }
        countAnswer(.stopNow)
        await stop(.user)
    }

    /// Keep Meeting on the few-words card.
    func keepMeetingWithFewWords() {
        guard case .fewWords = callCard else { return }
        answerCallCard(.keepMeeting)
    }

    /// Move to Trash on the few-words card. While its text saved, the card
    /// may have closed by itself or waited behind a new card.
    func trashMeetingWithFewWords(_ id: UUID) async throws {
        let asked = hasCard { $0.isFewWords(about: id) }
        try await moveToTrash(id)
        if asked, record(id) == nil {
            analytics.track(.meetingCallCard(card: .fewWords, action: .deleteMeeting))
        }
    }

    /// Keep Recording on the call-ended or the no-speech card. After the
    /// call-ended card, the recording follows a call that waits. After the
    /// no-speech card, the time with no speech counts from now.
    func keepRecording() {
        switch callCard {
        case .callEnded:
            answerCallCard(.keepRecording)
            detector.keepRecording()
        case .noSpeech:
            answerCallCard(.keepRecording)
            if let session = live {
                session.speechCountsFrom = session.elapsed(at: environment.now())
            }
        case .offer, .startedAutomatically, .fewWords, .reminder, .microphoneSwitched, .microphoneOffer, nil:
            break
        }
    }

    /// Undo on the switched card: "You" moves back to the input of the
    /// recording's start, and the rule does nothing more in this recording.
    func undoMicrophoneSwitch(card: MeetingCallCard) async {
        guard callCard == card, case .microphoneSwitched = card, let session = live,
              let endsAt = card.endsAt, environment.now() < endsAt else { return }
        session.microphoneFollow.ended = true
        closeCallCard()
        if await useMicrophone(session.startChoice, in: session) == .failed {
            onNotice?(.microphoneNotSwitched(nil))
        }
    }

    /// Switch on the ask card. The call must still record from the same
    /// input, or the card only closes.
    func switchMicrophone(card: MeetingCallCard) async {
        guard callCard == card, case let .microphoneOffer(app, _, to, deviceID, endsAt) = card, let session = live,
              environment.now() < endsAt else { return }
        closeCallCard()
        guard await callInput(of: app, in: session)?.deviceID == deviceID else { return }
        if await useMicrophone(deviceID, in: session) == .failed {
            onNotice?(.microphoneNotSwitched(to))
        }
    }

    /// OK on the switched card, or Not Now on the ask card. Not Now ends the
    /// rule for this recording.
    func dismissMicrophoneCard(card: MeetingCallCard) {
        guard callCard == card, let endsAt = card.endsAt, environment.now() < endsAt else { return }
        if case .microphoneOffer = card {
            live?.microphoneFollow.ended = true
        }
        closeCallCard()
    }

    /// Do Nothing turns call detection off, except while a meeting records:
    /// the recording follows its call.
    private func updateCallDetection() {
        guard launched else { return }
        if settings.callStartAction == .doNothing, live == nil {
            detector.stop()
        } else {
            detector.start()
        }
    }

    private func handle(_ event: MeetingCallWatch.Event) {
        switch event {
        case let .callStarted(app, confirmed):
            guard settings.callStartAction != .doNothing, !settings.neverAskBundleIDs.contains(app.bundleID) else { return }
            guard !isStarting, live?.isStopping != true else { return detector.postponeCall(app) }
            guard live == nil, settings.callStartAction == .recordAutomatically, confirmed else { return offer(app, confirmed: confirmed) }
            let candidate = rejoinCandidate(of: app, confirmed: confirmed)
            let event = agendaEvent(for: app, continuing: candidate, in: agenda.upcoming)
            switch rejoinDecision(for: app, confirmed: confirmed, event: event) {
            case .startNew where candidate == nil:
                Task { await startAutomatically(app) }
            case .startNew:
                // The event that made this another meeting, as Record on the
                // offer card links it.
                Task { await startAutomatically(app, event: event, findsEvent: false) }
            case .ask:
                offer(app, confirmed: confirmed, asksRejoin: true)
            case let .resume(record):
                Task { await rejoinAutomatically(app, meeting: record.id, event: event) }
            }
        case let .followed(app):
            guard let session = live else { return }
            closeCards { if case .callEnded = $0 { true } else { false } }
            if !session.followsCall {
                session.followsCall = true
                // A silence that the recorder reported before is a problem now.
                session.recorder.rearmCallSilence()
            }
            if session.record.callAppBundleID == nil {
                Task {
                    await update(session.id) {
                        $0.callAppName = app.name
                        $0.callAppBundleID = app.bundleID
                    }
                }
            }
        case let .callWaits(app, confirmed):
            // The call that ended comes back: the recording goes on with it.
            guard confirmed, let session = live, session.endedCall?.bundleID == app.bundleID else { return }
            switch eventMatch(session.record, with: agendaEvent(for: app, continuing: session.record, in: agenda.upcoming)) {
            // Not following would stop the meeting and give the call a new
            // one, because the meeting cannot continue until its transcript
            // is written.
            case .same, .neither, .callHasNoEvent:
                detector.followWaitingCall(app)
            case .different:
                break
            }
        case let .callEnded(app):
            if case let .offer(offered, _, _) = callCard, offered == app {
                answerCallCard(.callEnded)
            }
        case let .recordedCallEnded(app, endedAt, silent):
            guard let session = live else { return }
            session.endedCall = app
            let now = environment.now()
            let ended = now.addingTimeInterval(endedAt - environment.uptime())
            guard session.source == .automatic else {
                showCard(.callEnded(app, silent: silent, endedAt: ended, stopsAt: nil), for: nil)
                return
            }
            let delay = environment.callCardDurations.stop
            showCard(.callEnded(app, silent: silent, endedAt: ended, stopsAt: now.addingTimeInterval(delay)), for: delay)
        case .recordedCallResumed:
            closeCards { if case .callEnded(_, silent: true, _, _) = $0 { true } else { false } }
        }
    }

    /// The event that a recording of a call of `app` that starts now links
    /// to. The event of `record`, a meeting that the call can continue, wins
    /// while it still takes a recording, also when the next event starts
    /// nearer. For a call that can continue `record`, an event that has not
    /// started is its event only when the call app runs the event's call
    /// link: meetings often run late into the next event.
    private func agendaEvent(for app: MeetingCallApp, continuing record: MeetingRecord?, in events: [MeetingEvent]) -> MeetingEvent? {
        let now = environment.now()
        if let linked = record?.event, let current = events.first(where: { $0.isSame(as: linked) }), current.takesRecording(startingAt: now) {
            return current
        }
        let candidates = record == nil ? events : events.filter { $0.start <= now || $0.callLink?.service.runs(in: app) == true }
        return MeetingAgenda.event(for: now, callApp: app, in: candidates)
    }

    /// The meeting that stopped last because a call of `app` ended, 120 s or
    /// less ago.
    private func endedMeeting(of app: MeetingCallApp) -> MeetingRecord? {
        guard let ended = callEndedMeeting, ended.app.bundleID == app.bundleID, let record = record(ended.id),
              let endedAt = record.endedAt, environment.now().timeIntervalSince(endedAt) <= Self.rejoinWindow else { return nil }
        return record
    }

    /// The meeting that a call of `app` can continue.
    private func rejoinCandidate(of app: MeetingCallApp, confirmed: Bool) -> MeetingRecord? {
        guard confirmed, let record = endedMeeting(of: app), canContinue(record) else { return nil }
        return record
    }

    /// How `event`, of a call that starts, compares with the event of a
    /// meeting.
    private enum EventMatch {
        case same
        case neither
        /// The meeting has an event and the call has none: the event ended,
        /// and meetings often run late, or the calendar no longer shows it.
        case callHasNoEvent
        case different
    }

    private func eventMatch(_ record: MeetingRecord, with event: MeetingEvent?) -> EventMatch {
        switch (record.event, event) {
        case (nil, nil):
            .neither
        case (.some, nil):
            .callHasNoEvent
        case let (linked?, found?) where linked.isSame(as: found):
            .same
        default:
            .different
        }
    }

    private enum RejoinDecision {
        case startNew
        case ask(MeetingRecord)
        case resume(MeetingRecord)
    }

    /// What a confirmed call of `app` does with the meeting that stopped
    /// last because its call ended, 120 s or less ago. Only the same event
    /// resumes with no question: two calls of one app back to back, or a
    /// call after its event, may be two meetings.
    private func rejoinDecision(for app: MeetingCallApp, confirmed: Bool, event: MeetingEvent?) -> RejoinDecision {
        guard let record = rejoinCandidate(of: app, confirmed: confirmed) else { return .startNew }
        switch eventMatch(record, with: event) {
        case .same:
            return .resume(record)
        case .neither, .callHasNoEvent:
            return .ask(record)
        case .different:
            return .startNew
        }
    }

    /// The rejoin of `id` can start the recorder: a sleep can forget the
    /// meeting while the start waits, and the call can let go of the microphone.
    private func isRejoinable(_ id: UUID, app: MeetingCallApp) -> Bool {
        callEndedMeeting?.id == id && detector.holdsConfirmedCall(app)
    }

    /// False when the meeting cannot continue, so the call gets a new
    /// meeting. A call that ends while the start waits stops it with no
    /// alert.
    private func rejoin(_ id: UUID, app: MeetingCallApp, source: MeetingSource) async -> Bool {
        do {
            try await continueMeeting(id, source: source, callApp: app)
        } catch MeetingStartError.rejoinGone where detector.isAsleep {
            detector.postponeCall(app)
        } catch MeetingStartError.rejoinGone where callEndedMeeting?.id != id {
            return false
        } catch MeetingStartError.rejoinGone {
            AppLogger.shared.log(.info, "meeting rejoin stopped: the call let go id=\(id.uuidString)")
        } catch {
            AppLogger.shared.log(.error, "meeting rejoin failed id=\(id.uuidString) error=\(error.localizedDescription)")
            return false
        }
        return true
    }

    /// The offer names the event that the recording would link to, not the
    /// one that records now, and takes the place of its reminder.
    private func offer(_ app: MeetingCallApp, confirmed: Bool, asksRejoin: Bool = false) {
        let recording = live?.record.event?.id
        let event = agendaEvent(for: app, continuing: rejoinCandidate(of: app, confirmed: confirmed), in: agenda.upcoming.filter { $0.id != recording })
        if let event {
            closeCards { $0.isReminder(of: event.id) }
        }
        let card = MeetingCallCard.offer(app, event: event, confirmed: confirmed)
        rejoinOffer = asksRejoin ? card : nil
        showCard(card, for: environment.callCardDurations.offer)
    }

    /// Continues the meeting `id` with no card; when it cannot, the new
    /// meeting links to `event`.
    private func rejoinAutomatically(_ app: MeetingCallApp, meeting id: UUID, event: MeetingEvent?) async {
        guard live == nil, !isStarting else { return detector.postponeCall(app) }
        if await rejoin(id, app: app, source: .automatic) {
            return
        }
        await startAutomatically(app, event: event, findsEvent: false)
    }

    /// Calls that start in one read start one recording; the others start
    /// again after it. With `findsEvent` false, the recording links to
    /// `event`, or to none.
    private func startAutomatically(_ app: MeetingCallApp, event: MeetingEvent? = nil, findsEvent: Bool = true) async {
        guard live == nil, !isStarting else { return detector.postponeCall(app) }
        await startForCall(app, source: .automatic, event: event, findsEvent: findsEvent)
        guard live != nil else { return }
        let window = environment.callCardDurations.cancel
        showCard(.startedAutomatically(app, cancelEndsAt: environment.now().addingTimeInterval(window)), for: window)
    }

    private func startForCall(_ app: MeetingCallApp, source: MeetingSource, event: MeetingEvent? = nil, findsEvent: Bool = true) async {
        do {
            try await startMeeting(source: source, callApp: app, event: event, findsEvent: findsEvent)
        } catch MeetingStartError.callGone where detector.isAsleep {
            detector.postponeCall(app)
        } catch MeetingStartError.callGone {
            AppLogger.shared.log(.info, "meeting start stopped: the call let go of the microphone app=\(app.bundleID)")
        } catch {
            host?.meetingCouldNotStart(error)
        }
    }

    /// Shows `card` until an answer, or for `seconds`: then the card closes
    /// by itself, and the call-ended and the no-speech card stop the
    /// recording. With no `seconds`, the card stays until an answer. The
    /// shown card decides by `rank` whether `card` shows now.
    private func showCard(_ card: MeetingCallCard, for seconds: TimeInterval?) {
        waitingCards.removeAll { $0.card.asksSameQuestion(as: card) }
        if let shown = callCard, !card.asksSameQuestion(as: shown) {
            if card.rank < shown.rank || (card.rank == shown.rank && card.canWait) {
                if card.canWait {
                    wait(card, for: seconds, beforeItsRank: false)
                }
                return
            }
            if shown.canWait {
                wait(shown, for: cardSeconds, beforeItsRank: true)
            }
        }
        cardTimer?.cancel()
        cardTimer = nil
        callCard = card
        cardSeconds = seconds
        guard let seconds else { return }
        cardTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.callCard == card else { return }
            self.cardTimer = nil
            switch card {
            case let .callEnded(_, _, endedAt, _):
                self.countAnswer(.timeout)
                await self.stop(.callEnded, endingAt: endedAt)
            case .noSpeech:
                self.countAnswer(.timeout)
                await self.stop(.noSpeech)
            case let .offer(app, event, _):
                let asksRejoin = card == self.rejoinOffer
                self.answerCallCard(.timeout)
                if asksRejoin, self.settings.callStartAction == .recordAutomatically, self.detector.holdsConfirmedCall(app) {
                    await self.startAutomatically(app, event: event, findsEvent: false)
                }
            case .startedAutomatically, .fewWords, .reminder, .microphoneSwitched, .microphoneOffer:
                self.answerCallCard(.timeout)
            }
        }
    }

    private func answerCallCard(_ action: MeetingCallCardAction) {
        countAnswer(action)
        closeCallCard()
    }

    /// An answer that stops the recording leaves the card to the stop, which
    /// closes the waiting cards about the recording too: none shows between.
    private func countAnswer(_ action: MeetingCallCardAction) {
        guard let kind = callCard?.analyticsKind else { return }
        analytics.track(.meetingCallCard(card: kind, action: action))
    }

    /// Closes the card, and shows the card that waits first. A card that
    /// ended while it waited goes.
    private func closeCallCard() {
        cardTimer?.cancel()
        cardTimer = nil
        callCard = nil
        cardSeconds = nil
        let now = environment.now()
        while !waitingCards.isEmpty {
            let next = waitingCards.removeFirst()
            guard let endsAt = next.card.endsAt else {
                showCard(next.card, for: next.seconds)
                return
            }
            if endsAt > now {
                showCard(next.card, for: endsAt.timeIntervalSince(now))
                return
            }
        }
    }

    /// A card that matches shows or waits.
    private func hasCard(where match: (MeetingCallCard) -> Bool) -> Bool {
        callCard.map(match) == true || waitingCards.contains { match($0.card) }
    }

    /// Closes the cards that `match`, shown or waiting.
    private func closeCards(where match: (MeetingCallCard) -> Bool) {
        waitingCards.removeAll { match($0.card) }
        if let card = callCard, match(card) {
            closeCallCard()
        }
    }

    /// A card that a card of its rank replaced comes back before the cards
    /// of its rank that wait.
    private func wait(_ card: MeetingCallCard, for seconds: TimeInterval?, beforeItsRank: Bool) {
        let index = waitingCards.firstIndex { beforeItsRank ? $0.card.rank <= card.rank : $0.card.rank < card.rank }
        waitingCards.insert((card, seconds), at: index ?? waitingCards.endIndex)
    }

    /// The few-words card shows after the pass ends, so that Delete
    /// Meeting… can delete the meeting.
    private func askAboutFewWords(_ id: UUID) {
        guard let record = record(id), let duration = record.duration else { return }
        let recorded = MeetingTimeline(pauses: record.pauses).audioSeconds(forWallSeconds: duration)
        showCard(.fewWords(meetingID: id, title: record.title, recorded: recorded), for: environment.callCardDurations.fewWords)
    }

    // MARK: - The finished meeting

    /// Links the meeting to `event`, or unlinks it with nil.
    func link(_ id: UUID, to event: MeetingEvent?) async {
        let linked = record(id)?.event
        if let event {
            endReminder(of: event.id)
        }
        do {
            try await saveChange(id) { $0.link(to: event) }
        } catch {
            return
        }
        if let event, linked?.isSame(as: event) != true {
            await addToSeriesFolders(id, event: event)
        }
    }

    /// An empty title changes nothing.
    func rename(_ id: UUID, to title: String) async throws {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try await saveChange(id) {
            $0.title = trimmed
            $0.titleSource = .user
        }
    }

    /// Writes the text that the user changed in transcript lines; the times
    /// and the speakers stay. An empty text deletes its line when the edit
    /// ended (`deleteEmpty`); until then the line keeps its old text on disk,
    /// so a line that the user empties to retype it does not go.
    func editTranscript(_ id: UUID, texts: [UUID: String], deleteEmpty: Bool) async throws {
        guard record(id)?.hasTranscript == true else { return }
        let saved = try await store.savedSegments(of: id)
        guard saved.contains(where: { texts[$0.id] != nil }) else { return }
        let segments = saved.compactMap { segment -> MeetingSegment? in
            guard let text = texts[segment.id] else { return segment }
            if text.isEmpty {
                return deleteEmpty ? nil : segment
            }
            return segment.withText(text)
        }
        do {
            try await store.replaceSegments(segments, of: id)
        } catch {
            AppLogger.shared.log(.error, "meeting transcript edit not saved id=\(id.uuidString) error=\(error.localizedDescription)")
            throw error
        }
        transcriptChanged(id, segments: segments)
        if record(id)?.transcriptEditedAt == nil {
            let now = environment.now()
            await update(id) { $0.transcriptEditedAt = now }
        }
        dropListText(id)
    }

    /// The user changed this part of a meeting's text, for the first time in
    /// this visit of its page.
    func textEdited(_ part: MeetingEditedText) {
        analytics.track(.meetingEdited(part: part))
    }

    /// The Transcript tab of the meeting that records shows.
    func liveTranscriptShown() {
        live?.transcriptViewed = true
    }

    /// The audio of a meeting started to play, for the first time in this
    /// visit of its page.
    func playbackStarted() {
        analytics.track(.meetingPlayed)
    }

    /// The user changed the summary on its page; `base` is the editor's text
    /// before the change. Returns false when the change only checks or
    /// unchecks items, which is no edit of the text.
    func editSummary(_ id: UUID, markdown: String, base: String, ended: Bool) -> Bool {
        guard let checked = summaryDrafts.edit(id, markdown: markdown, base: base, ended: ended) else { return false }
        let onlyChecks = MeetingActionItems.onlyChecksDiffer(base, markdown)
        if onlyChecks, !checked.isEmpty {
            analytics.track(.meetingActionItemChecked(place: .summary))
        }
        return !onlyChecks
    }

    /// Writes the summary that the user changed, as Markdown. A change of
    /// checks only is no edit: Regenerate does not ask about it.
    private func saveSummary(_ id: UUID, markdown: String, isEdit: Bool) async -> Bool {
        guard record(id)?.status == .done else { return false }
        do {
            try await store.saveSummary(markdown, for: id)
        } catch {
            AppLogger.shared.log(.error, "meeting summary edit not saved id=\(id.uuidString) error=\(error.localizedDescription)")
            return false
        }
        if isEdit, record(id)?.summaryEditedAt == nil {
            let now = environment.now()
            await update(id) { $0.summaryEditedAt = now }
        }
        dropListText(id)
        reminderSync.request(id)
        return true
    }

    /// The transcript lines that share the words of each line of the
    /// summary that the model wrote, by a text match on the Mac; no entry
    /// for a line with none.
    func matchingLines(of id: UUID) async -> [String: [MeetingSegment]] {
        await textSaves.finish(id)
        guard let source = await store.summarySource(of: id), let segments = try? await transcript(of: id) else { return [:] }
        return await Task.detached { MeetingLineMatcher(segments: segments).matches(for: source.written) }.value
    }

    /// While the meeting records: its summary uses `templateID`.
    func useTemplate(_ templateID: String, for id: UUID) async {
        pickDefaultTemplate(templateID)
        await update(id) { $0.templateID = templateID }
    }

    /// A template that the user picks for a meeting becomes the default,
    /// unless the default is Automatic.
    private func pickDefaultTemplate(_ templateID: String) {
        guard settings.templateID != MeetingTemplate.automaticID else { return }
        updateSettings { $0.templateID = templateID }
    }

    /// Makes the summary up to date with the notes and the transcript as
    /// they are now, so the page stops showing their changes.
    func acknowledgeSummaryChanges(_ id: UUID) async -> MeetingSummarySource? {
        await textSaves.finish(id)
        guard let source = await store.summarySource(of: id), let lines = try? await transcript(of: id),
              let notes = try? await store.savedNotes(of: id) else { return nil }
        let current = source.acknowledging(notes: notes, transcript: lines)
        do {
            try await store.saveSummarySource(current, for: id)
        } catch {
            AppLogger.shared.log(.error, "meeting summary source not saved id=\(id.uuidString) error=\(error.localizedDescription)")
            return nil
        }
        return current
    }

    /// Writes the summary again, unless the user edited it, also in text
    /// that waited for its save or could not be saved: then it writes
    /// nothing and returns false, and the page asks before the edit is
    /// replaced.
    func regenerateUnlessEdited(_ id: UUID, templateID: String? = nil) async -> Bool {
        await summarizeAgain(id, templateID: templateID, onThisMac: false, unlessEdited: true)
    }

    /// `onThisMac`: an on-device model writes this one summary, also when
    /// the setting names a hosted model.
    func regenerate(_ id: UUID, templateID: String? = nil, onThisMac: Bool = false) async {
        _ = await summarizeAgain(id, templateID: templateID, onThisMac: onThisMac, unlessEdited: false)
    }

    /// From the start until the status is `.summarizing`, no check and no
    /// edit goes in: the new summary keeps the checks that are on disk.
    private func summarizeAgain(_ id: UUID, templateID: String?, onThisMac: Bool, unlessEdited: Bool) async -> Bool {
        // A second request while one runs adds nothing.
        guard record(id)?.canRegenerate == true, summaryDrafts.reserve(id) else { return true }
        defer { releaseSummary(id) }
        let saved = await summaryDrafts.flush(id)
        if unlessEdited, !saved || record(id)?.summaryEditedAt != nil {
            return false
        }
        await host?.meetingSummaryAskedAgain()
        await textSaves.finish(id)
        if let templateID {
            pickDefaultTemplate(templateID)
        }
        let start: SummaryStart
        if let lines = try? await transcript(of: id) {
            start = await summaryStart(id, transcript: lines)
        } else {
            start = .failed(.transcriptUnreadable)
        }
        await update(id) {
            if let templateID {
                $0.templateID = templateID
            }
            $0.status = start.status
            $0.summaryFailure = start.failure
            $0.summaryOnThisMac = start.status == .summarizing && onThisMac
        }
        if start.status == .summarizing {
            modelWork.enqueue(id)
        }
        return true
    }

    // MARK: - Trash

    /// Days from the move to the Trash until Suniye deletes the meeting.
    static let trashDays = 30

    /// When Suniye deletes a meeting that went to the Trash at `trashedAt`.
    static func trashDeletion(after trashedAt: Date) -> Date {
        trashedAt.addingTimeInterval(TimeInterval(trashDays) * 24 * 60 * 60)
    }

    /// Whole days until the delete, rounded up, from 1 to 30.
    static func trashDaysLeft(after trashedAt: Date, now: Date) -> Int {
        let days = Int((trashDeletion(after: trashedAt).timeIntervalSince(now) / (24 * 60 * 60)).rounded(.up))
        return min(trashDays, max(1, days))
    }

    /// Meetings in the Trash whose delete after 30 days failed; Suniye tries
    /// again at the next calendar refresh.
    private(set) var trashDeleteFailures: Set<UUID> = []

    /// Whether Move to Trash works now: not while the meeting records, a
    /// recording takes the plan, a transcript pass runs, or a Regenerate or
    /// another move holds the summary.
    func canMoveToTrash(_ record: MeetingRecord) -> Bool {
        isMovable(record.id) && !summaryDrafts.isReserved(record.id)
    }

    private func isMovable(_ id: UUID) -> Bool {
        live?.id != id && startingPlanID != id && continuingID != id && transcriptPasses[id] == nil
    }

    /// Saves the text that the user typed, waits for the summary write that
    /// runs, then moves the meeting to the Trash. The meeting stays when its
    /// text or the move is not saved. Until the move ends, the summary is
    /// reserved: no Regenerate, summary edit or second move starts.
    func moveToTrash(_ id: UUID) async throws {
        guard let current = record(id), canMoveToTrash(current), summaryDrafts.reserve(id) else { return }
        defer { releaseSummary(id) }
        if let unsaved = await settleWork(of: id) {
            throw MeetingTrashError.unsaved(unsaved.part, unsaved.error)
        }
        guard isMovable(id) else {
            requeueSummary(id)
            return
        }
        let now = environment.now()
        let moved: MeetingRecord
        do {
            moved = try await store.update(id) { $0.trashedAt = now }
        } catch {
            AppLogger.shared.log(.error, "meeting not moved to the trash id=\(id.uuidString) error=\(error.localizedDescription)")
            requeueSummary(id)
            throw MeetingTrashError.notMoved(error)
        }
        apply(moved)
        analytics.track(.meetingMovedToTrash)
        playback.close(id)
        asks.forget(id)
        summaryDrafts.forget(id)
        indexTranscript(of: id)
        closeCards { $0.isFewWords(about: id) }
        if openMeetingID == id {
            openMeetingID = nil
        }
        onNotice?(.movedToTrash(id))
    }

    /// Saves the typed text of `id` and stops its summary work and reminder
    /// sync, for a change that they must not overlap. A failure returns the
    /// part whose text is not saved, and the summary work goes on.
    private func settleWork(of id: UUID) async -> (part: MeetingTextPart, error: Error)? {
        if let unsaved = await textSaves.finishAll(id) {
            return unsaved
        }
        if record(id)?.status == .done, await !summaryDrafts.flush(id) {
            return (.summary, MeetingEditError.summaryNotSaved)
        }
        await modelWork.removeAndWait(id)
        await reminderSync.finishRun(id)
        guard let unsaved = await textSaves.finishAll(id) else { return nil }
        requeueSummary(id)
        return unsaved
    }

    /// Queues again the summary that `settleWork` stopped.
    private func requeueSummary(_ id: UUID) {
        if record(id)?.status == .summarizing {
            modelWork.enqueue(id)
        }
    }

    /// Brings a meeting back from the Trash, with its last answer and its
    /// index lines.
    func restore(_ id: UUID) async throws {
        guard records.contains(where: { $0.id == id && $0.trashedAt != nil }) else { return }
        let restored: MeetingRecord
        do {
            restored = try await store.update(id) { $0.trashedAt = nil }
        } catch {
            AppLogger.shared.log(.error, "meeting not restored id=\(id.uuidString) error=\(error.localizedDescription)")
            throw error
        }
        apply(restored)
        analytics.track(.meetingRestored)
        reminderSync.request(id)
        trashDeleteFailures.remove(id)
        asks.unforget(id)
        indexTranscript(of: id)
        if restored.status == .summarizing {
            modelWork.enqueue(id)
        }
    }

    /// Delete Immediately of `record` as the Trash showed it. Nothing
    /// happens when the meeting left the Trash meanwhile, also when it went
    /// back to the Trash later.
    func deleteFromTrash(_ record: MeetingRecord) async throws {
        if let (_, error) = await deleteFromTrash([record]).first {
            throw error
        }
    }

    /// Empty Trash of the meetings that the Trash showed at the click;
    /// throws the first error after it tried all of them.
    func emptyTrash(_ shown: [MeetingRecord]) async throws {
        if let (_, error) = await deleteFromTrash(shown).first {
            throw error
        }
    }

    /// Deletes the meetings that went to the Trash 30 days or more before
    /// the calendar read at `now`.
    private func emptyExpiredTrash(now: Date) async {
        let expired = trashed.filter { $0.trashedAt.map { Self.trashDeletion(after: $0) <= now } == true }
        for (failed, _) in await deleteFromTrash(expired) where trashed.contains(where: { $0.id == failed.id && $0.trashedAt == failed.trashedAt }) {
            trashDeleteFailures.insert(failed.id)
        }
    }

    /// Deletes each meeting whose `trashedAt` on disk is still the one of
    /// its record here. Returns the records that a delete failed for.
    private func deleteFromTrash(_ shown: [MeetingRecord]) async -> [(MeetingRecord, Error)] {
        var failed: [(MeetingRecord, Error)] = []
        for record in shown {
            guard let trashedAt = record.trashedAt else { continue }
            do {
                guard try await store.deleteFromTrash(record.id, trashedAt: trashedAt) else { continue }
            } catch {
                AppLogger.shared.log(.error, "meeting not deleted from the trash id=\(record.id.uuidString) error=\(error.localizedDescription)")
                failed.append((record, error))
                continue
            }
            records.removeAll { $0.id == record.id }
            audioOnMac.remove(record.id)
            textSaves.forget(record.id)
            reminderSync.forget(record.id)
            if settings.markdownCopyFolder != nil {
                markdownCopies.deleted(record.id, title: record.title)
            }
            trashDeleteFailures.remove(record.id)
            dropListText(record.id)
        }
        return failed
    }

    /// A meeting outside the Trash.
    func record(_ id: UUID) -> MeetingRecord? {
        records.first { $0.id == id && $0.trashedAt == nil }
    }

    // MARK: - Dictation and the speech model

    /// From the start of a dictation to its end, no meeting chunk decodes and
    /// the summary waits. A chunk that decodes at the start stops, when its
    /// engine can stop it, and decodes again after the dictation. While a
    /// chosen transcript model is loaded, the start warms the dictation
    /// engine: macOS takes back the pages of the idle dictation model while
    /// the other model runs. The microphone track gets silence from the start
    /// until `dictationCaptureEnded()`: the dictated words are not meeting
    /// talk. Playback stops for the capture, so the dictation does not hear
    /// it, and it does not start again by itself.
    func dictationChanged(active: Bool) {
        dictating = active
        dictationCaptures = active
        modelWork.hold(active)
        detector.dictationChanged(active: active)
        if active {
            for transcriber in transcribers.values {
                Task { await transcriber.interruptDecode() }
            }
            if ownEnginesLoaded > 0 {
                Task { [engine] in await engine.warmUp() }
            }
        }
        wakeTranscribers()
    }

    /// The dictation's capture ended, its release tail included. Talk during
    /// the rest of the dictation (transcription, Magic Format) is meeting talk.
    func dictationCaptureEnded() {
        dictationCaptures = false
    }

    /// Meeting chunks decode only while a speech model is loaded.
    func speechModelChanged(_ model: ASRModelID?) {
        loadedModel = model
        wakeTranscribers()
    }

    private var speechEngineFree: Bool {
        loadedModel != nil && !dictating
    }

    /// Each pass asks its own `mayDecode` again.
    private func wakeTranscribers() {
        for transcriber in transcribers.values {
            Task { await transcriber.wake() }
        }
    }

    // MARK: - Private

    /// The live meeting with its capture stopped, marked so that a second
    /// stop does nothing; nil when nothing records or a stop already runs.
    private func beginStop(endingAt cut: Date? = nil, keepsCallForWake: Bool = false) -> MeetingSession? {
        guard let session = live, !session.isStopping else { return nil }
        session.isStopping = true
        session.stopCut = cut
        session.recorder.stop()
        session.speech.stop()
        liveCheck?.cancel()
        liveCheck = nil
        closeCards(where: \.isAboutTheRecording)
        detector.recordingStopped(keepsCallForWake: keepsCallForWake)
        return session
    }

    private func trackEnd(of session: MeetingSession, atWallSeconds end: Double, reason: MeetingStopReason) {
        let recorded = MeetingTimeline(pauses: session.record.pauses).audioSeconds(forWallSeconds: end) - session.startElapsed
        analytics.track(.meetingEnded(
            durationMs: Int(recorded / 60) * 60_000,
            tracks: MeetingTracks(session.workingTracks),
            reason: reason
        ))
    }

    private func trackLiveTranscript(of session: MeetingSession) async {
        let outcome: MeetingLiveTranscriptOutcome
        if session.isConnected {
            outcome = .live
        } else if session.transcriptFailure != nil {
            outcome = .failed
        } else {
            outcome = session.passStarted ? .loading : .waited
        }
        let lines = session.transcript.lines.count
        let interrupts = await session.transcriber.interruptedChunks
        analytics.track(.meetingLiveTranscript(
            outcome: outcome,
            model: SafeLabel((session.transcriptModel ?? loadedModel)?.rawValue ?? ""),
            lines: lines,
            viewed: session.transcriptViewed,
            interrupts: interrupts
        ))
    }

    // MARK: - Import

    /// Makes a meeting from an audio or a transcript file. It joins the list
    /// only when its transcript is done, so a Cancel or a failure removes
    /// nothing of the user's.
    func importFile(_ url: URL) {
        guard launched else { return }
        let id = UUID()
        imports.append(MeetingImport(id: id, fileName: url.lastPathComponent, step: .preparing))
        let transcript = MeetingTranscriptFile.reads(url)
        importTasks[id] = Task { [weak self] in
            if transcript {
                await self?.prepareTranscriptImport(id, from: url)
            } else {
                await self?.prepareImport(id, from: url)
            }
        }
    }

    /// Ends the import at once. One that waits for another transcript loses
    /// its files now; one that converts or transcribes, when its step stops.
    func cancelImport(_ id: UUID) {
        guard let index = imports.firstIndex(where: { $0.id == id }) else { return }
        let step = imports.remove(at: index).step
        importTasks[id]?.cancel()
        if let transcriber = transcribers[id] {
            Task { await transcriber.cancel() }
        }
        if step == .waiting {
            Task { await deleteImportFiles(id) }
        }
    }

    private func deleteImportsOfLastLaunch() async {
        do {
            try await MeetingAudioImport.deleteStaging(at: importStore.rootDirectory)
        } catch {
            AppLogger.shared.log(.error, "meeting imports of the last launch not deleted error=\(error.localizedDescription)")
        }
    }

    /// Checks and converts the file, then queues its transcript.
    private func prepareImport(_ id: UUID, from url: URL) async {
        do {
            let source = try await MeetingAudioImport.check(url, limit: Self.recordingLimit, freeBytes: environment.freeDiskBytes())
            try Task.checkCancellation()
            try await importStore.create(MeetingRecord(
                id: id,
                title: source.title,
                startedAt: source.startedAt ?? environment.now(),
                tracks: [.you],
                status: .finishing,
                templateID: settings.templateID
            ))
            let seconds = try await MeetingAudioImport.convert(source, limit: Self.recordingLimit, to: importStore.audioURL(.you, for: id))
            try Task.checkCancellation()
            queueImportPass(id, seconds: seconds)
        } catch {
            await endImport(id, failure: error)
        }
    }

    private func queueImportPass(_ id: UUID, seconds: TimeInterval) {
        if let index = imports.firstIndex(where: { $0.id == id }) {
            imports[index].step = passesInChain > 0 ? .waiting : .transcribing(nil)
        }
        let model = settings.transcriptModel
        importTasks[id] = chainPass { [weak self] previous in
            await previous?.value
            await self?.transcribeImport(id, model: model, seconds: seconds)
        }
    }

    private func transcribeImport(_ id: UUID, model: ASRModelID?, seconds: TimeInterval) async {
        do {
            try Task.checkCancellation()
            if let index = imports.firstIndex(where: { $0.id == id }) {
                imports[index].step = .transcribing(nil)
            }
            let transcript = try await runPass(id, model: model, file: .transcript, in: importStore)
            try await publishImport(id, enoughSpeech: MeetingSummaryWriter.hasEnoughSpeech(transcript, notes: ""), seconds: seconds)
        } catch {
            await endImport(id, failure: error)
        }
    }

    /// Writes the lines of a transcript file to a staging meeting with no
    /// audio. It does not wait for a transcript pass: it has none.
    private func prepareTranscriptImport(_ id: UUID, from url: URL) async {
        do {
            let source = try await MeetingTranscriptFile.read(url, limit: Self.recordingLimit)
            try Task.checkCancellation()
            var record = MeetingRecord(
                id: id,
                title: source.title,
                startedAt: source.startedAt ?? environment.now(),
                tracks: [],
                status: .finishing,
                templateID: settings.templateID
            )
            record.namedSpeakers = source.namedSpeakers
            try await importStore.create(record)
            try Task.checkCancellation()
            try await importStore.replaceSegments(source.segments, of: id)
            try Task.checkCancellation()
            try await publishImport(id, enoughSpeech: source.enoughSpeech, seconds: source.seconds)
        } catch {
            await endImport(id, failure: error)
        }
    }

    /// The staging record is done while a Cancel can still come; the move
    /// and the list entry are one step, with no await in between.
    /// An import with no track is a transcript file.
    private func publishImport(_ id: UUID, enoughSpeech enough: Bool, seconds: TimeInterval) async throws {
        let templateID = settings.templateID
        let importedAt = environment.now()
        let record = try await importStore.update(id) {
            $0.status = enough ? .summarizing : .noSpeech
            $0.endedAt = $0.startedAt.addingTimeInterval(seconds)
            $0.templateID = templateID
            $0.transcriptWrittenAt = importedAt
        }
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: importStore.folder(for: id), to: store.folder(for: id))
        imports.removeAll { $0.id == id }
        importTasks[id] = nil
        insertInOrder(record)
        let hasAudio = !record.tracks.isEmpty
        analytics.track(.meetingImported(kind: hasAudio ? .audio : .transcript))
        if hasAudio {
            audioOnMac.insert(id)
        }
        markdownCopies.changed(id)
        AppLogger.shared.log(.info, "meeting imported id=\(id.uuidString) audio=\(hasAudio) seconds=\(Int(seconds))")
        indexTranscript(of: id)
        if enough {
            modelWork.enqueue(id)
        }
        await deleteExpiredText()
    }

    /// An import that does not join the list: its files go, and the failure
    /// shows unless the user canceled it.
    private func endImport(_ id: UUID, failure: Error) async {
        importTasks[id] = nil
        let shown = imports.first { $0.id == id }
        imports.removeAll { $0.id == id }
        await deleteImportFiles(id)
        guard let shown else { return }
        AppLogger.shared.log(.error, "meeting import failed id=\(id.uuidString) error=\(failure.localizedDescription)")
        onNotice?(.notImported(fileName: shown.fileName, reason: failure.localizedDescription))
    }

    private func deleteImportFiles(_ id: UUID) async {
        do {
            try await importStore.delete(id)
        } catch {
            AppLogger.shared.log(.error, "meeting import files not deleted id=\(id.uuidString) error=\(error.localizedDescription)")
        }
    }

    /// Queues the transcript pass of `id` behind the passes asked before it,
    /// with the transcript model set now, and returns it; nil when a pass of
    /// `id` already waits or runs. One pass at a time: two passes with a
    /// chosen model would each load an engine of their own beside the
    /// dictation model.
    @discardableResult
    private func queuePass(_ id: UUID, kind: MeetingTranscriptPass.Kind) -> Task<Void, Never>? {
        guard transcriptPasses[id] == nil else { return nil }
        transcriptPasses[id] = MeetingTranscriptPass(kind: kind, waiting: passesInChain > 0)
        let model = settings.transcriptModel
        return chainPass { [weak self] previous in
            if kind == .first {
                await self?.update(id) { $0.status = .finishing }
            }
            await previous?.value
            self?.transcriptPasses[id]?.waiting = false
            switch kind {
            case .first:
                await self?.transcribe(id, model: model) { [weak self] in
                    guard let self else { throw CancellationError() }
                    return try await self.runPass(id, model: model, file: .transcript, in: self.store)
                }
            case .again:
                await self?.writeTranscriptAgain(id, model: model)
            }
            await self?.endPass(id)
        }
    }

    /// Puts a pass at the end of the chain: `body` gets the pass before it to
    /// wait for, and the pass counts in `passesInChain` until `body` returns.
    @discardableResult
    private func chainPass(_ body: @escaping @MainActor (_ previous: Task<Void, Never>?) async -> Void) -> Task<Void, Never> {
        let previous = lastPass
        passesInChain += 1
        let pass = Task { [weak self] in
            await body(previous)
            self?.passesInChain -= 1
        }
        lastPass = pass
        return pass
    }

    /// Every pass ends here, and then the transcripts and the audio whose
    /// time is over go.
    private func endPass(_ id: UUID) async {
        transcriptPasses[id] = nil
        await deleteExpiredText()
    }

    /// The pass of a recording: the live phase from the start, then at Stop
    /// the final phase on the same transcriber and engine. It waits for the
    /// passes before it, so the engine of a chosen model loads only when no
    /// other pass holds one.
    private func startPass(of session: MeetingSession) {
        let id = session.id
        let model = settings.transcriptModel
        session.transcriptModel = model
        let transcriber = session.transcriber
        transcribers[id] = transcriber
        session.pass = chainPass { [weak self] previous in
            await previous?.value
            guard let self else { return }
            session.passStarted = true
            // After a Cancel, a new recording of the planned record can take
            // the ID before this pass ends.
            if self.transcribers[id] === transcriber {
                self.transcriptPasses[id]?.waiting = false
            }
            if !session.hasEnded {
                do {
                    session.ownEngine = try await self.connect(transcriber, to: model)
                    session.isConnected = true
                } catch {
                    AppLogger.shared.log(.error, "meeting live transcript did not start id=\(id.uuidString) error=\(error.localizedDescription)")
                    session.transcriptFailure = error.localizedDescription
                }
            }
            let end = await session.waitForEnd()
            var fewWords = false
            if end == .stop {
                fewWords = await self.transcribe(id, model: model) {
                    if !session.isConnected {
                        session.ownEngine = try await self.connect(transcriber, to: model)
                        session.isConnected = true
                    }
                    return try await self.run(transcriber, for: id)
                }
            }
            await transcriber.idle()
            await self.unload(session.ownEngine)
            session.ownEngine = nil
            if self.transcribers[id] === transcriber {
                self.transcribers[id] = nil
            }
            guard end == .stop else { return }
            if self.transcriptPasses[id] != nil {
                await self.endPass(id)
            }
            if fewWords {
                self.askAboutFewWords(id)
            }
        }
    }

    /// Writes the transcript, then queues the summary. A continued meeting
    /// that has a summary keeps it, and no summary runs by itself.
    /// True when the transcript has fewer than `fewWordLimit` words and the
    /// meeting has no notes.
    @discardableResult
    private func transcribe(_ id: UUID, model chosenModel: ASRModelID?, writing pass: () async throws -> [MeetingSegment]) async -> Bool {
        let started = ContinuousClock.now
        let outcome: MeetingOutcome
        var segments = 0
        var fewWords = false
        do {
            let transcript = try await pass()
            segments = transcript.count
            outcome = segments == 0 ? .noSpeech : .done
            if store.hasSummary(of: id) {
                await keepSummary(of: id)
            } else {
                fewWords = await startSummary(of: id, transcript: transcript)
            }
        } catch {
            AppLogger.shared.log(.error, "meeting transcript not finished id=\(id.uuidString) error=\(error.localizedDescription)")
            outcome = .failed
            let cause = error.localizedDescription
            await update(id) {
                $0.status = .interrupted
                $0.transcriptFailure = cause
            }
        }
        analytics.track(.meetingTranscribed(
            outcome: outcome,
            model: SafeLabel((chosenModel ?? loadedModel)?.rawValue ?? ""),
            segments: segments,
            durationMs: Int((ContinuousClock.now - started) / .milliseconds(1))
        ))
        return fewWords
    }

    /// True when the transcript has fewer than `fewWordLimit` words and the
    /// meeting has no notes.
    private func startSummary(of id: UUID, transcript: [MeetingSegment]) async -> Bool {
        let start = await summaryStart(id, transcript: transcript)
        // A draft that could not be saved still counts as notes, and
        // notes that cannot be read may hold text.
        let fewWords = start.notes.map {
            MeetingTranscript.wordCount(of: transcript) < Self.fewWordLimit && MeetingSummaryWriter.isBlank($0)
                && MeetingSummaryWriter.isBlank(notesDrafts.texts[id] ?? "")
        } ?? false
        let now = environment.now()
        await update(id) {
            $0.status = start.status
            $0.summaryFailure = start.failure
            $0.transcriptFailure = nil
            $0.transcriptWrittenAt = now
        }
        indexTranscript(of: id)
        if start.status == .summarizing {
            modelWork.enqueue(id)
        }
        return fewWords
    }

    /// For a summary from before sources were stored: a source for the
    /// transcript as it is now, so the page shows that the new lines changed
    /// the summary. Nil when there is no summary or it has a source.
    private func sourceForOldSummary(of id: UUID) async -> MeetingSummarySource? {
        guard store.hasSummary(of: id), await store.summarySource(of: id) == nil,
              let notes = try? await store.savedNotes(of: id), let lines = try? await transcript(of: id) else { return nil }
        return MeetingSummarySource(unknownLinesUpToDateWith: notes, transcript: lines)
    }

    /// The summary stays as it is, and the Summary tab tells that the
    /// transcript changed after it. A summary that cannot be read keeps the
    /// state of a Regenerate that could not read it. A Regenerate that the
    /// continuation stopped leaves no model choice behind.
    private func keepSummary(of id: UUID) async {
        let readable = (try? await store.savedSummary(of: id)) != nil
        let now = environment.now()
        await update(id) {
            $0.status = readable ? .done : .summaryFailed
            $0.summaryFailure = nil
            $0.summaryOnThisMac = false
            $0.transcriptFailure = nil
            $0.transcriptWrittenAt = now
        }
        indexTranscript(of: id)
    }

    /// Writes a draft from the kept audio, and the draft replaces the
    /// transcript only when it is complete and has a line: a model that hears
    /// nothing keeps the transcript. The notes, the summary and the meeting's
    /// state stay.
    private func writeTranscriptAgain(_ id: UUID, model chosenModel: ASRModelID?) async {
        do {
            let saved = try await store.savedSegments(of: id)
            // A track whose audio is gone would lose its lines in the new transcript.
            guard Set(saved.map(\.track)).isSubset(of: store.audioTracks(of: id)) else {
                throw TranscribeAgainError.trackAudioGone
            }
            await store.deleteDraft(of: id)
            let transcript = try await runPass(id, model: chosenModel, file: .draft, in: store)
            guard !transcript.isEmpty else { throw TranscribeAgainError.noLines }
            try await store.keepDraft(of: id)
            transcriptChanged(id, segments: transcript)
            await update(id) {
                $0.transcriptEditedAt = nil
                $0.recordingStart = 0
            }
            dropListText(id)
            onNotice?(.transcribedAgain(id))
        } catch {
            AppLogger.shared.log(.error, "meeting transcript not written again id=\(id.uuidString) error=\(error.localizedDescription)")
            await store.deleteDraft(of: id)
            onNotice?(.notTranscribedAgain(id))
        }
    }

    private enum TranscribeAgainError: LocalizedError {
        case trackAudioGone
        case noLines

        var errorDescription: String? {
            switch self {
            case .trackAudioGone:
                return "the audio of a track is gone"
            case .noLines:
                return "the new transcript has no line"
            }
        }
    }

    /// Deletes the transcripts and the audio whose time is over: at launch,
    /// after each transcript and after an import, never on a timer.
    private func deleteExpiredText() async {
        await deleteExpiredTranscripts()
        await deleteExpiredAudio()
    }

    /// The count that the Keep transcripts alert shows. A meeting that is in
    /// use counts too: it goes at a later check.
    func transcriptsToDelete(with retention: MeetingTranscriptRetention) -> Int {
        meetings.filter { transcriptExpired($0, retention: retention) }.count
    }

    /// The choice of the Keep transcripts alert: it deletes at once. The
    /// audio rule keeps its own check times.
    func keepTranscripts(_ retention: MeetingTranscriptRetention) async {
        updateSettings { $0.transcriptRetention = retention }
        await deleteExpiredTranscripts()
    }

    /// A meeting in the Trash keeps its transcript: the Trash deletes the
    /// whole meeting. A meeting with no usable summary keeps it for the
    /// summary: one that waits for it, one whose only summary failed, and one
    /// whose summary cannot be read (a failure with no kind).
    private func transcriptExpired(_ record: MeetingRecord, retention: MeetingTranscriptRetention) -> Bool {
        guard record.canRegenerate, record.trashedAt == nil, let days = retention.days else { return false }
        guard record.status != .summaryFailed || (record.summaryFailure != nil && store.hasSummary(of: record.id)) else { return false }
        return environment.now() >= record.transcriptStart.addingTimeInterval(TimeInterval(days) * 24 * 60 * 60)
    }

    /// A meeting in a pass, in the player, on screen or in a summary write
    /// keeps its transcript until the next check.
    private func transcriptDeletable(_ id: UUID) -> Bool {
        guard let record = record(id), transcriptExpired(record, retention: settings.transcriptRetention) else { return false }
        return transcriptPasses[id] == nil && playback.meetingID != id && pageOnScreen != id && !summaryDrafts.isReserved(id)
    }

    /// The answer goes first, then the audio, then the transcript, and the
    /// meeting counts as deleted only when the transcript is gone, so a
    /// failed step never hides lines that are still on disk. A failed step
    /// stops at that meeting, and the next check tries again. The rule is
    /// checked again after each wait; a page that opens after the last check
    /// shows the deleted state.
    private func deleteExpiredTranscripts() async {
        transcriptLoops += 1
        defer {
            transcriptLoops -= 1
            purgeIndexWhenFree()
        }
        for id in records.map(\.id) where transcriptDeletable(id) {
            audioOnMac.remove(id)
            guard await store.deleteAudio(of: id) else {
                audioOnMac.insert(id)
                continue
            }
            guard transcriptDeletable(id) else { continue }
            asks.transcriptDeleted(id)
            await textSaves.finish(id)
            // The reservation keeps Regenerate out while the transcript goes.
            guard !asks.unsaved.contains(id), transcriptDeletable(id), summaryDrafts.reserve(id) else { continue }
            defer { releaseSummary(id) }
            guard await store.deleteTranscript(of: id) else { continue }
            // The rule lets a failed summary through only when an earlier one
            // is on disk: it shows again, as Regenerate is off from now on.
            let now = environment.now()
            await update(id) {
                $0.transcriptDeletedAt = now
                if $0.status == .summaryFailed {
                    $0.status = .done
                    $0.summaryFailure = nil
                }
            }
            indexTranscript(of: id)
            AppLogger.shared.log(.info, "meeting transcript deleted id=\(id.uuidString)")
        }
    }

    /// Deletes the audio whose time is over. A meeting with no final
    /// transcript keeps its audio for Finish Transcript, and a meeting in a
    /// pass or whose audio plays keeps it until the next check. A player that
    /// is open and does not play closes first.
    private func deleteExpiredAudio() async {
        // Each record is read when the loop gets to it: a continuation can
        // start during an await of the loop.
        for id in records.map(\.id) {
            guard let record = record(id), audioOnMac.contains(id), record.status.hasFinalTranscript, audioExpired(record),
                  transcriptPasses[id] == nil, !summaryDrafts.isReserved(id) else { continue }
            if playback.meetingID == id {
                guard !playback.isPlaying else { continue }
                playback.close(id)
            }
            // Off the list before the await, so no pass starts on audio that goes.
            audioOnMac.remove(record.id)
            if await !store.deleteAudio(of: record.id) {
                audioOnMac.insert(record.id)
            }
        }
    }

    /// Keep meeting audio has no time left for the audio of `record`.
    private func audioExpired(_ record: MeetingRecord) -> Bool {
        guard let days = settings.audioRetention.days else { return true }
        return environment.now() >= (record.endedAt ?? record.startedAt).addingTimeInterval(TimeInterval(days) * 24 * 60 * 60)
    }

    /// A pass from the audio files in `store`, on the engine of `model`. A
    /// cancel of the task while the engine loads ends it before it decodes.
    private func runPass(_ id: UUID, model: ASRModelID?, file: MeetingStore.SegmentFile, in store: MeetingStore) async throws -> [MeetingSegment] {
        let transcriber = makeTranscriber(for: id, tracks: store.audioTracks(of: id), file: file, audioStart: record(id)?.audioStart ?? 0, in: store)
        let ownEngine = try await connect(transcriber, to: model)
        do {
            try Task.checkCancellation()
            let transcript = try await run(transcriber, for: id)
            await unload(ownEngine)
            return transcript
        } catch {
            await transcriber.idle()
            await unload(ownEngine)
            throw error
        }
    }

    /// With no model ("Same as dictation"), the transcriber decodes on the
    /// dictation engine with the model that engine has. A chosen model, the
    /// dictation model too, gets an engine of its own, which is returned for
    /// the caller to unload, so a switch of the dictation model does not
    /// change the pass. On either engine, no piece of audio decodes
    /// while a dictation runs.
    private func connect(_ transcriber: MeetingTranscriber, to model: ASRModelID?) async throws -> TranscriptionServiceProtocol? {
        guard let model else {
            await transcriber.use(engine) { [weak self] in await self?.speechEngineFree ?? false }
            return nil
        }
        let ownEngine = try await makeTranscriptEngine(model)
        ownEnginesLoaded += 1
        await transcriber.use(ownEngine) { [weak self] in await self?.dictating == false }
        return ownEngine
    }

    private func unload(_ ownEngine: TranscriptionServiceProtocol?) async {
        guard let ownEngine else { return }
        await ownEngine.unloadModel()
        ownEnginesLoaded -= 1
    }

    private func run(_ transcriber: MeetingTranscriber, for id: UUID) async throws -> [MeetingSegment] {
        transcribers[id] = transcriber
        defer { transcribers[id] = nil }
        return try await transcriber.transcribe()
    }

    private func makeTranscriber(for id: UUID, tracks: [MeetingTrack], file: MeetingStore.SegmentFile, audioStart: Int, in store: MeetingStore) -> MeetingTranscriber {
        MeetingTranscriber(
            meetingID: id,
            tracks: tracks,
            store: store,
            file: file,
            audioStart: audioStart,
            onProgress: { [weak self] progress in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.show(progress, of: id) } }
            }
        )
    }

    private func show(_ progress: MeetingTranscriptProgress, of id: UUID) {
        if let index = imports.firstIndex(where: { $0.id == id }) {
            imports[index].step = .transcribing(progress)
        } else {
            transcriptPasses[id]?.progress = progress
        }
    }

    private func handle(_ event: MeetingRecorderEvent, from session: MeetingSession) {
        guard live === session else { return }
        switch event {
        case let .levels(you, them):
            session.youLevel = you
            session.themLevel = them
        case let .callAudioSilent(heardBefore, since):
            // A meeting in the room has no call, so its silent call track is
            // no problem.
            guard session.followsCall else { return }
            let recorded = since + session.startElapsed
            session.callAudioProblem = heardBefore ? .stopped(since: recorded) : .neverHeard
            onNotice?(heardBefore ? .callAudioStopped : .callAudioNeverHeard)
        case .callAudioReturned:
            session.callAudioProblem = nil
        case let .inputChanged(name):
            session.microphoneFollow.countsFrom = session.recorder.position(of: .you)
            closeCards { if case .microphoneOffer = $0 { true } else { false } }
            showChangedInput(name, in: session)
            onNotice?(.microphoneChanged(name))
        case let .trackStarted(track):
            let returned = session.failedTracks.removeValue(forKey: track) != nil
            switch track {
            case .you:
                if returned {
                    session.microphoneFollow.countsFrom = session.recorder.position(of: .you)
                }
            case .them:
                session.callAudioProblem = nil
            }
        case let .trackFailed(track, message):
            session.failedTracks[track] = message
            onNotice?(.trackFailed(track))
        case .paused:
            break
        case let .storageFailed(message, outOfSpace):
            AppLogger.shared.log(.error, "meeting stopped by a write error id=\(session.id.uuidString) error=\(message)")
            writeFailure = MeetingWriteFailure(meetingID: session.id, outOfSpace: outOfSpace)
            Task { await stop(outOfSpace ? .diskFull : .writeFailed) }
        }
    }

    /// Every few seconds while the meeting records: stops it at the time
    /// limit, shows the no-speech card after a long time with no speech, and
    /// notes when the call plays on speakers, for the echo filter.
    private func checkLive(_ session: MeetingSession) {
        liveCheck?.cancel()
        liveCheck = Task { [weak self, weak session] in
            while !Task.isCancelled {
                guard let self, let session else { return }
                if session.recordingElapsed(at: self.environment.now()) >= session.recordingLimit {
                    Task { await self.stop(.timeLimit) }
                    return
                }
                let silent = await session.speech.secondsWithoutSpeech(on: session.workingTracks)
                let counted = session.speechCountsFrom.map { min(silent, session.elapsed(at: self.environment.now()) - $0) } ?? silent
                // The stop closed the cards and can still await its writes.
                if self.live === session, !session.isStopping {
                    if counted >= self.environment.speechlessLimit {
                        self.warnOfNoSpeech()
                    } else if case .noSpeech = self.callCard {
                        self.closeCallCard()
                    }
                }
                if !session.record.callPlayedOnSpeakers, self.environment.callPlaysOnSpeakers() {
                    await self.update(session.id) { $0.callPlayedOnSpeakers = true }
                    await session.transcriber.callPlaysOnSpeakers()
                }
                await self.followCallMicrophone(session)
                try? await Task.sleep(for: self.environment.liveCheckInterval)
            }
        }
    }

    /// "You" moves to the input of the followed call after
    /// `microphoneFollowSamples` of its audio with no speech. With no sound
    /// in that time, a card asks first.
    private func followCallMicrophone(_ session: MeetingSession) async {
        guard live === session, !session.isStopping else { return }
        var silence = await session.speech.silence(of: .you)
        defer { session.microphoneCheckedThrough = silence.checkedThrough }
        guard silenceLasted(silence, in: session), let app = detector.followedCall, mayFollowCallMicrophone(session),
              let candidate = await callInput(of: app, in: session) else { return }
        silence = await session.speech.silence(of: .you)
        guard mayFollowCallMicrophone(session), silenceLasted(silence, in: session),
              callStillUses(candidate.deviceID, app) else { return }
        let duration = environment.callCardDurations.microphone
        // Sound counts only from a window that starts after the quiet start:
        // the window that holds it can have audio of the input before.
        guard silence.lastSound - MeetingSpeechWatch.windowSamples >= quietStart(of: silence, in: session) else {
            session.microphoneFollow.countsFrom = session.recorder.position(of: .you)
            let card = MeetingCallCard.microphoneOffer(
                app,
                from: candidate.fromName,
                to: candidate.toName,
                deviceID: candidate.deviceID,
                endsAt: environment.now().addingTimeInterval(duration)
            )
            showCard(card, for: duration)
            return
        }
        guard case let .switched(from, to) = await useMicrophone(candidate.deviceID, in: session) else { return }
        showCard(.microphoneSwitched(app, from: from, to: to, endsAt: environment.now().addingTimeInterval(duration)), for: duration)
    }

    /// The "You" position where the time with no speech starts.
    private func quietStart(of silence: MeetingTrackSilence, in session: MeetingSession) -> Int {
        max(silence.lastSpeech, session.microphoneFollow.countsFrom)
    }

    private func silenceLasted(_ silence: MeetingTrackSilence, in session: MeetingSession) -> Bool {
        silence.checkedThrough - quietStart(of: silence, in: session) >= Self.microphoneFollowSamples
    }

    private func mayFollowCallMicrophone(_ session: MeetingSession) -> Bool {
        live === session && !session.isStopping && !session.isPaused
            && session.recorder.tracks.contains(.you) && session.failedTracks[.you] == nil
            && session.silenceCause == nil && !session.microphoneFollow.ended && !session.microphoneFollow.switching
            && !hasCard { $0.isAboutTheMicrophone }
    }

    /// The one input that the followed call `app` records from, when "You"
    /// can switch to it. The call is read again after the await.
    private func callInput(of app: MeetingCallApp, in session: MeetingSession) async -> MeetingInputCandidate? {
        guard detector.followedCall == app, let devices = detector.inputDevices(of: app), devices.count == 1,
              let candidate = await session.recorder.youCandidate(devices[0]),
              callStillUses(candidate.deviceID, app) else { return nil }
        return candidate
    }

    private func callStillUses(_ deviceID: String, _ app: MeetingCallApp) -> Bool {
        detector.followedCall == app && detector.inputDevices(of: app) == [deviceID]
    }

    /// Moves "You" to `choice`. A success moves the count and shows the
    /// banner. Nil: the switch did not start, or its result came after a
    /// stop or a pause.
    private func useMicrophone(_ choice: String?, in session: MeetingSession) async -> MeetingInputSwitch? {
        guard live === session, !session.isStopping, !session.isPaused, !session.microphoneFollow.switching else { return nil }
        session.microphoneFollow.switching = true
        let result = await session.recorder.useYouInput(choice)
        session.microphoneFollow.switching = false
        guard live === session, !session.isStopping, !session.isPaused else { return nil }
        if case let .switched(_, to) = result {
            session.microphoneFollow.countsFrom = session.recorder.position(of: .you)
            showChangedInput(to, in: session)
        }
        return result
    }

    /// The meeting page's banner names the new input for a few seconds.
    private func showChangedInput(_ name: String, in session: MeetingSession) {
        session.changedInput = name
        changedInputReset?.cancel()
        changedInputReset = Task { [weak session] in
            try? await Task.sleep(for: Self.changedInputSeconds)
            guard !Task.isCancelled else { return }
            session?.changedInput = nil
        }
    }

    /// The no-speech card, `callCardDurations.stop` before the recording
    /// stops. A countdown of the call-ended card stops it sooner, so that
    /// card stays: it ranks higher.
    private func warnOfNoSpeech() {
        if case .noSpeech = callCard {
            return
        }
        let delay = environment.callCardDurations.stop
        showCard(.noSpeech(after: environment.speechlessLimit, stopsAt: environment.now().addingTimeInterval(delay)), for: delay)
    }

    private func wallSeconds(of session: MeetingSession) -> Double {
        environment.now().timeIntervalSince(session.record.startedAt)
    }

    /// The position in the audio files that records now; while paused, where
    /// the pause started.
    private func audioPosition(of session: MeetingSession) -> Int {
        MeetingTimeline(pauses: session.record.pauses).audioPosition(forWallSeconds: wallSeconds(of: session))
    }

    /// `saveChange` where a failed write is only logged.
    private func update(_ id: UUID, _ change: @escaping (inout MeetingRecord) -> Void) async {
        try? await saveChange(id, change)
    }

    /// Memory holds the change at once, so the next action sees it, and also
    /// when the write fails. The store's copy does not replace it: an update
    /// that started later may not be on disk yet.
    private func saveChange(_ id: UUID, _ change: @escaping (inout MeetingRecord) -> Void) async throws {
        if var record = live?.id == id ? live?.record : record(id) {
            change(&record)
            apply(record)
        }
        do {
            _ = try await store.update(id, keepsFailedChange: true, change)
        } catch {
            AppLogger.shared.log(.error, "meeting not saved id=\(id.uuidString) error=\(error.localizedDescription)")
            throw error
        }
    }

    /// The "You" track records silence while the user muted it or a
    /// dictation captures. The record keeps one silence for each stretch, by
    /// its cause: a dictation during a mute is part of the mute.
    private func updateMicrophoneSilence() {
        guard let session = live, !session.isStopping else { return }
        let cause: MeetingMicrophoneSilence.Cause? = session.microphoneMuted ? .mute : dictationCaptures ? .dictation : nil
        session.recorder.setMicrophoneMuted(cause != nil)
        guard cause != session.silenceCause else { return }
        session.silenceCause = cause
        if cause == nil {
            session.microphoneFollow.countsFrom = session.recorder.position(of: .you)
        }
        let position = audioPosition(of: session)
        let next = cause.map { MeetingMicrophoneSilence(id: UUID(), cause: $0, start: position) }
        let previous = session.silenceWrite
        session.silenceWrite = Task {
            await previous?.value
            await update(session.id) { $0.switchMicrophoneSilence(to: next, at: position) }
        }
    }

    private func blockPlayback() {
        playback.block(live != nil || dictationCaptures)
    }

    private enum SummaryStart {
        case summarize(notes: String)
        case noSpeech(notes: String)
        case failed(MeetingSummaryFailure)

        var status: MeetingStatus {
            switch self {
            case .summarize: .summarizing
            case .noSpeech: .noSpeech
            case .failed: .summaryFailed
            }
        }

        var failure: MeetingSummaryFailure? {
            if case let .failed(failure) = self { failure } else { nil }
        }

        /// Nil when they cannot be read.
        var notes: String? {
            switch self {
            case let .summarize(notes), let .noSpeech(notes): notes
            case .failed: nil
            }
        }
    }

    /// `.summarizing` or `.noSpeech` by the speech in `transcript` and the
    /// notes; `.summaryFailed` when the notes cannot be read. The notes typed
    /// just before a stop count, so they are saved first.
    private func summaryStart(_ id: UUID, transcript: [MeetingSegment]) async -> SummaryStart {
        await textSaves.finish(id)
        let notes: String
        do {
            notes = try await store.savedNotes(of: id)
        } catch {
            AppLogger.shared.log(.error, "meeting summary not started, the notes cannot be read id=\(id.uuidString) error=\(error.localizedDescription)")
            return .failed(.notesUnreadable)
        }
        return MeetingSummaryWriter.hasEnoughSpeech(transcript, notes: notes) ? .summarize(notes: notes) : .noSpeech(notes: notes)
    }

    private func apply(_ record: MeetingRecord) {
        dropListText(record.id)
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            if records[index].speakerLabels != record.speakerLabels {
                asks.meetingChanged(record.id)
            }
            records[index] = record
        }
        if let live, live.id == record.id {
            live.record = record
        }
    }
}

private extension MeetingStopReason {
    /// A call that waited for the recording to stop gets its card, or its
    /// recording, after a stop that the user, the call or a limit caused.
    var startsWaitingCalls: Bool {
        switch self {
        case .user, .callEnded, .noSpeech, .timeLimit:
            return true
        case .diskFull, .writeFailed, .sleep, .quit:
            return false
        }
    }
}
