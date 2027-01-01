import Foundation

// Closed vocabularies. Because every categorical field on an AnalyticsEvent is
// one of these enums (or a sanitized SafeLabel), the app physically cannot pass
// transcript text, a file path, or any other free string as event data.

public enum DictationSource: String, Sendable, CaseIterable {
    case hotkey, manual, floatingIndicator, unknown
    /// A double tap of the shortcut locked the recording. `hotkey` is a hold.
    case hotkeyLock = "hotkey_lock"
    /// iOS: the Suniye key of the keyboard.
    case keyboard
    /// iOS: the record button of the app.
    case app
    /// iOS: the keyboard could not record in the other app, and opened the app to record.
    case openApp = "open_app"
}

public enum DictationDestination: String, Sendable, CaseIterable {
    case systemInsertion, clipboard, onboardingPractice, unknown
    /// iOS: the app leaves the text for the keyboard to insert.
    case keyboard
}

/// What key up did with the pause decodes of a dictation.
public enum PauseDecodeOutcome: String, Sendable, CaseIterable {
    /// Key up typed the text of the last pause decode.
    case reused
    /// Key up decoded the audio after the last kept sentence.
    case decoded
    /// The pause decoder stopped, and key up decoded the whole recording.
    case off
}

public enum InsertionMethod: String, Sendable, CaseIterable {
    case directAX = "direct_ax"
    case clipboard
    case unknown
    /// iOS: the keyboard inserted the text at the cursor.
    case textDocumentProxy = "text_document_proxy"
    /// iOS: the app did not insert the text.
    case notInserted = "none"
}

/// Coarse category of the app text was inserted into. Derived locally from the
/// frontmost bundle id; the raw bundle id is never sent (that would be a usage
/// fingerprint).
public enum TargetCategory: String, Sendable, CaseIterable {
    case email, editor, browser, terminal, chat, notes, ide, office, other
}

public enum DictationBlockedReason: String, Sendable, CaseIterable {
    case wrongPhase = "wrong_phase"
    case micDenied = "mic_denied"
    case accessibilityDenied = "accessibility_denied"
    case unknown
    /// The key came up while a permission prompt held the start open, so the
    /// recording was cancelled instead of starting with no key held.
    case releasedDuringPrompt = "released_during_prompt"
    /// iOS: the keyboard cannot use the microphone in this app, and offers to record in the app.
    case micUnavailable = "mic_unavailable"
}

/// Whether a fresh install could start on a built-in, download-free speech model.
public enum SystemDefaultModelOutcome: String, Sendable, CaseIterable {
    case adopted, unavailable, failed
}

/// Why the built-in model was not adopted. Closed set: never raw error text.
public enum SystemDefaultModelReason: String, Sendable, CaseIterable {
    case osTooOld = "os_too_old"
    case transcriberUnavailable = "transcriber_unavailable"
    case unsupportedLanguage = "unsupported_language"
    case assetUnavailable = "asset_unavailable"
    case loadFailed = "load_failed"
    case decodeFailed = "decode_failed"
}

/// What moved onboarding to a step.
public enum OnboardingAdvance: String, Sendable, CaseIterable {
    /// The step's primary button.
    case button
    /// A dictation landed in another app while on the Accessibility step.
    case insertion
}

/// How onboarding ended.
public enum OnboardingEnd: String, Sendable, CaseIterable {
    case finishButton = "finish_button"
    case windowClosed = "window_closed"
}

public enum DictationCancelStage: String, Sendable, CaseIterable {
    case recording, transcribing, formatting, inserting, unknown
}

public enum CleanupProvider: String, Sendable, CaseIterable {
    case automatic, appleFoundationModels = "apple", localGemma = "local_gemma", openAICompatible = "openai_compatible", unknown
}

public enum CleanupFallbackReason: String, Sendable, CaseIterable {
    case invalidEndpoint = "invalid_endpoint"
    case invalidModel = "invalid_model"
    case missingKey = "missing_key"
    case keyReadFailed = "key_read_failed"
    case invalidConfig = "invalid_config"
    case emptyOutput = "empty_output"
    case outputTruncated = "output_truncated"
    case providerError = "provider_error"
    case malformedResponse = "malformed_response"
    case providerUnavailable = "provider_unavailable"
    case timeout, network, unauthorized, unknown
    /// The user took the text as dictated before Magic Format finished.
    case skipped
}

/// Why Apple Speech wrote a dictation's text, on a phone where the Nano speech model writes it.
public enum ASRFallback: String, Sendable, CaseIterable {
    /// The build or the process has no Nano.
    case noModel = "no_model"
    case notLoaded = "not_loaded"
    case loading
    /// Nano failed in this process before, and stays unloaded.
    case setAside = "set_aside"
    /// Another decode ran.
    case busy
    /// Too little free memory for the decode.
    case memory
    /// Nano had none of the audio, or not all of it.
    case noAudio = "no_audio"
    /// The dictation was longer than Nano takes.
    case tooLong = "too_long"
    /// Nano ran and gave no text.
    case noText = "no_text"
    /// Nano gave no text in time.
    case timeout
}

public enum AudioOutcome: String, Sendable, CaseIterable {
    case complete, tooShort = "too_short", silent, clipped, bufferOverflow = "buffer_overflow"
    case invalidSamples = "invalid_samples", interrupted, unknown
}

/// Why a capture used a microphone other than the saved one or the system default.
public enum InputStandInReason: String, Sendable, CaseIterable {
    case preferredMissing = "preferred_missing"
    case lidClosed = "lid_closed"
    case bluetoothDefault = "bluetooth_default"
}

public enum DictationEmptyReason: String, Sendable, CaseIterable {
    /// The speech detector found no speech, so no engine ran. On iOS, Apple Speech heard no words.
    case noSpeech = "no_speech"
    case emptyTranscript = "empty_transcript"
}

/// Whether a double tap of the shortcut can lock a recording. The Globe key
/// cannot while macOS also runs an action on each Globe tap.
public enum DoubleTapAvailability: String, Sendable, CaseIterable {
    case available
    case globeChangesInputSource = "globe_changes_input_source"
    case globeShowsEmoji = "globe_shows_emoji"
    case globeStartsDictation = "globe_starts_dictation"
}

public enum RawTranscriptAction: String, Sendable, CaseIterable {
    case opened, copied
}

public enum AudioInterruptionReason: String, Sendable, CaseIterable {
    case deviceChanged = "device_changed"
    case deviceUnavailable = "device_unavailable"
    case formatChanged = "format_changed"
    case serviceRestarted = "service_restarted"
    case engineConfigChanged = "engine_config_changed"
    case inputMuted = "input_muted"
    case ioStoppedAbnormally = "io_stopped"
    case noAudioArriving = "no_audio"
    case maximumDurationReached = "max_duration"
    case systemSleep = "system_sleep"
    case unknown
}

public enum PermissionKind: String, Sendable, CaseIterable {
    case microphone, accessibility
}

public enum OnboardingStepName: String, Sendable, CaseIterable {
    case welcome, setup, magicFormat = "magic_format", practice, completed
    // Appended (append-only wire contract) for the 3-screen flow: `speak` is the
    // mic + first-dictation screen, `type_anywhere` the deferred Accessibility ask.
    // `setup`/`magic_format`/`practice` remain for historical rows only.
    case speak
    case typeAnywhere = "type_anywhere"
    /// The closing screen that names Magic Format, Speech Model and edit-by-voice.
    case more
    /// iOS: the screen that sends the user to Settings to add the keyboard.
    case addKeyboard = "add_keyboard"
    /// iOS: the first dictation with the keyboard.
    case tryKeyboard = "try_keyboard"
}

/// Which UI surface initiated an explicit permission ask.
public enum PermissionAskSurface: String, Sendable, CaseIterable {
    case onboarding, settings, dashboard
    case dictationAttempt = "dictation_attempt"
    case insertion
    case meetingStart = "meeting_start"
}

/// How an explicit permission ask ended. Overlay cases are Permiso-specific:
/// the user backed out of the drag helper, or its safety timeout fired.
public enum PermissionAskOutcome: String, Sendable, CaseIterable {
    case granted, denied
    case overlayDismissed = "overlay_dismissed"
    case overlayTimeout = "overlay_timeout"
}

/// Outcome of one onboarding practice dictation attempt. Content-free.
public enum PracticeOutcome: String, Sendable, CaseIterable {
    case success
    case emptyAudio = "empty_audio"
    case error
}

/// Lifecycle of the post-onboarding Magic Format nudge card.
public enum MFNudgeAction: String, Sendable, CaseIterable {
    case shown, dismissed, opened
}

public enum ModelKind: String, Sendable, CaseIterable {
    case asr, cleanup
}

public enum ModelDownloadOutcome: String, Sendable, CaseIterable {
    case started, completed, canceled, failed
}

public enum UpdateActionKind: String, Sendable, CaseIterable {
    case manualCheck = "manual_check", autoToggle = "auto_toggle", channelChange = "channel_change", completed
    case restartToUpdate = "restart_to_update"
}

/// A small, closed set of feature toggles worth tracking adoption for.
public enum TrackableFeature: String, Sendable, CaseIterable {
    case magicFormat = "magic_format"
    case autoSubmit = "auto_submit"
    case echoCancellation = "echo_cancellation"
    case soundFeedback = "sound_feedback"
    case learnFromEdits = "learn_from_edits"
    case accessibilityDragHelper = "accessibility_drag_helper"
    case shareAnalytics = "share_analytics"
}

public enum AnalyticsErrorType: String, Sendable, CaseIterable {
    case transcription, insertion, audioCapture = "audio_capture", modelLoad = "model_load"
    case magicFormat = "magic_format", update, upload, unknown
}

/// Machine error codes only — never a message, path, or `localizedDescription`.
public enum AnalyticsErrorCode: String, Sendable, CaseIterable {
    case timeout, network, unauthorized, notFound = "not_found", cancelled
    case decoding, permissionDenied = "permission_denied", diskFull = "disk_full"
    case invalidState = "invalid_state", unknown
}

/// How a meeting recording started.
public enum MeetingSource: String, Sendable, CaseIterable {
    case manual, offer, automatic
}

/// What a meeting recording adds to: a new meeting, or a finished one
/// through Continue Recording or a call that came back.
public enum MeetingContinued: String, Sendable, CaseIterable {
    case notContinued = "none"
    case menu, rejoin
}

/// Why a meeting recording stopped.
public enum MeetingStopReason: String, Sendable, CaseIterable {
    case user
    case callEnded = "call_ended"
    case sleep
    case timeLimit = "time_limit"
    case noSpeech = "no_speech"
    case diskFull = "disk_full"
    case writeFailed = "write_failed"
    case quit
}

/// The tracks that recorded until a meeting stopped: the microphone ("you")
/// and the audio of other apps ("them").
public enum MeetingTracks: String, Sendable, CaseIterable {
    case you, them
    case youThem = "you_them"
    case noTrack = "none"
}

/// How a meeting's transcript or summary ended.
public enum MeetingOutcome: String, Sendable, CaseIterable {
    case done
    case noSpeech = "no_speech"
    case failed
}

/// How the live transcript of a recording went, at its stop.
public enum MeetingLiveTranscriptOutcome: String, Sendable, CaseIterable {
    /// The transcript had its speech engine while the meeting recorded. A
    /// dictation can still hold every chunk; `segments` counts the lines.
    case live
    /// The transcript model did not load.
    case failed
    /// The transcript model still loaded.
    case loading
    /// The transcript of an earlier meeting still ran.
    case waited
}

public enum MeetingSummaryEngine: String, Sendable, CaseIterable, Codable {
    case appleIntelligence = "apple_intelligence"
    case localModel = "local_model"
    /// The user's OpenAI-compatible endpoint. The meeting text leaves the Mac.
    case apiEndpoint = "api_endpoint"
    /// The user's ChatGPT plan. The meeting text goes to OpenAI.
    case chatgpt
}

/// Why a meeting's summary failed.
public enum MeetingSummaryFailure: String, Sendable, CaseIterable, Codable {
    case timeout
    /// The answer stopped at a length limit.
    case truncated
    case empty
    case notReady = "not_ready"
    case modelError = "model_error"
    case network
    case keyRejected = "key_rejected"
    case serviceError = "service_error"
    /// The hosted model that the user chose has no key, no model ID or no
    /// agreement for its endpoint.
    case notSetUp = "not_set_up"
    /// The user must connect ChatGPT again.
    case signInEnded = "sign_in_ended"
    case planLimit = "plan_limit"
    /// OpenAI does not let the account use its plan in an app.
    case planNotAllowed = "plan_not_allowed"
    case transcriptUnreadable = "transcript_unreadable"
    case notesUnreadable = "notes_unreadable"
}

/// How one ChatGPT sign-in from Settings ended. `denied`: the user said no
/// in the browser. `canceled`: the user stopped the wait in Suniye.
public enum ChatGPTSignInOutcome: String, Sendable, CaseIterable {
    case connected
    case canceled
    case denied
    case noPlanPermission = "no_plan_permission"
    case timedOut = "timed_out"
    case failed
}

/// What an Ask asked for.
public enum MeetingAskKind: String, Sendable, CaseIterable {
    case question
}

/// The meetings that an Ask read.
public enum MeetingAskScope: String, Sendable, CaseIterable {
    case meeting
    case allMeetings = "all_meetings"
    /// The meetings with one person.
    case person
    /// The meetings with the people of one company.
    case company
    /// The meetings of one folder.
    case folder
}

/// How an Ask ended.
public enum MeetingAskOutcome: String, Sendable, CaseIterable {
    case answered
    /// The meeting does not say.
    case notSaid = "not_said"
    case failed
    case questionTooLong = "question_too_long"
    case meetingTooLong = "meeting_too_long"
    /// The open action items answered, with no model.
    case openItems = "open_items"
    /// The items of one kind of the saved summaries answered. No model wrote
    /// the answer; a local model can have picked the kind.
    case summaryItems = "summary_items"
    /// The titles, starts, lengths and invitations of the meetings answered,
    /// with no model.
    case meetingFacts = "meeting_facts"
    /// The titles and days of the meetings that hold the subject of the
    /// question answered, with no model.
    case topicMeetings = "topic_meetings"
}

/// The text of a meeting that the user can change on its page.
public enum MeetingEditedText: String, Sendable, CaseIterable {
    case title, transcript, summary
}

/// Where the user checked an action item.
public enum MeetingActionItemPlace: String, Sendable, CaseIterable {
    /// The summary of the meeting page.
    case summary
    /// Open action items on the Meetings page.
    case list
    /// The Last time card of an event page.
    case lastTime = "last_time"
    /// The page of a person or a company.
    case personPage = "person_page"
    /// The answer of Ask your meetings.
    case ask
}

/// The file of an import that joined the list: audio, or a transcript.
public enum MeetingImportKind: String, Sendable, CaseIterable {
    case audio, transcript
}

/// The card about a call or a recording at the top right of the screen.
public enum MeetingCallCardKind: String, Sendable, CaseIterable {
    case offer
    case started
    case callEnded = "call_ended"
    case noSpeech = "no_speech"
    case fewWords = "few_words"
}

/// How a call card closed. `timeout`: it closed by itself; on the call-ended
/// card that stops the recording. `callEnded`: the call ended before an
/// answer to the offer.
public enum MeetingCallCardAction: String, Sendable, CaseIterable {
    case record
    case notNow = "not_now"
    case never
    case timeout
    case callEnded = "call_ended"
    case cancel
    case stopNow = "stop_now"
    case keepRecording = "keep_recording"
    case keepMeeting = "keep_meeting"
    case deleteMeeting = "delete_meeting"
}
