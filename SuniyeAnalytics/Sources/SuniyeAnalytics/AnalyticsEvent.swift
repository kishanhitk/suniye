import Foundation

/// The closed set of analytics events. This is the app's ONLY way to record
/// telemetry — there is no `track(name:props:)` escape hatch — so it is
/// impossible to emit an event the schema doesn't know about, and impossible to
/// attach free-text data (every associated value is a number, bool, enum, or
/// SafeLabel).
///
/// Cases are append-only: adding a case (or an optional field to one) is safe;
/// renaming/removing one is a breaking schema change. The wire `name` maps to
/// Analytics Engine `blob1`, and `props` map to the positional slots recorded
/// in the ingest Worker's field→slot registry.
public enum AnalyticsEvent: Sendable {
    case appLaunch(device: DeviceProfile, settings: SettingsSnapshot, firstLaunch: Bool)
    case sessionEnd(durationMs: Int, eventCount: Int, cleanExit: Bool)

    case dictationCompleted(DictationMetrics)
    case dictationBlocked(reason: DictationBlockedReason)
    case dictationCancelled(stage: DictationCancelStage)
    case dictationEmpty(reason: DictationEmptyReason)
    /// Emitted when an inserted dictation's edit-learning session finalizes. The
    /// bucket is a coarse % of the dictation the user corrected (0..100, content-
    /// free) — an ASR/cleanup accuracy proxy that arrives after `dictation_completed`.
    case dictationEdited(editRateBucket: Int)

    case audioCaptureFailed(outcome: AudioOutcome)
    case audioCaptureInterrupted(reason: AudioInterruptionReason)
    /// `inputStandIn`: why the capture used a microphone other than the chosen one.
    case audioBackendUsed(backend: SafeLabel, fallbackOccurred: Bool, rung: Int, inputStandIn: InputStandInReason?)

    case permissionTransition(kind: PermissionKind, granted: Bool)
    /// A permission was explicitly asked for (system prompt shown, Permiso overlay
    /// presented, or Settings deep-link offered after denial) and resolved.
    /// `permission_transition` stays the passive state-change signal; this one
    /// gives grant-rate-at-ask-time per surface.
    case permissionRequest(kind: PermissionKind, surface: PermissionAskSurface, outcome: PermissionAskOutcome)
    /// `resumed` is true when the step was re-shown by launch resume rather than
    /// reached by a user action in this session. `elapsedMs` is time since this
    /// onboarding session started; `advancedBy` says what moved the user here.
    case onboardingStep(
        step: OnboardingStepName,
        granted: Bool?,
        resumed: Bool?,
        elapsedMs: Int? = nil,
        advancedBy: OnboardingAdvance? = nil
    )
    /// One practice dictation attempt on the Speak screen. `attempt` is 1-based
    /// and capped by the caller; outcome is a closed enum — never content.
    case onboardingPracticeResult(outcome: PracticeOutcome, attempt: Int)
    /// Fired exactly once from finishOnboarding(): the state the user exited
    /// onboarding in, plus wall-clock duration of the final onboarding session.
    /// `practiceEdited`: the user changed the practice text by hand (no content).
    case onboardingOutcome(
        durationMs: Int?,
        practiced: Bool,
        micGranted: Bool,
        axGranted: Bool,
        modelReady: Bool,
        endedBy: OnboardingEnd? = nil,
        practiceEdited: Bool? = nil
    )
    /// The onboarding window was closed before onboarding finished (the step
    /// the user walked away from).
    case onboardingWindowClosed(step: OnboardingStepName, elapsedMs: Int?)
    /// Once per fresh install: whether the built-in speech model became the
    /// default, why not, and how long the check took.
    case systemDefaultModel(outcome: SystemDefaultModelOutcome, reason: SystemDefaultModelReason?, model: SafeLabel?, durationMs: Int)
    /// Post-onboarding Magic Format nudge card lifecycle (impressions are the
    /// denominator for nudge-conversion analysis).
    case mfNudge(action: MFNudgeAction)

    case modelChanged(kind: ModelKind, model: SafeLabel)
    case modelDownload(kind: ModelKind, model: SafeLabel, outcome: ModelDownloadOutcome, durationMs: Int?)
    case modelLoad(model: SafeLabel, loadMs: Int, evictedByKeepAlive: Bool)
    /// One user-facing local-LLM generation (polish / rewrite): llama-server's
    /// per-request counters. `cache_hit` = more of the prompt was reused from the KV
    /// cache than freshly processed — the prewarm probe primed it (a primed polish is
    /// ~2.4k cached / ~40 processed; a miss is ~0 / ~2.5k, and an unrelated previous
    /// request leaves only a few chat-template tokens cached). Counts and timings only.
    case llmGeneration(model: SafeLabel, promptTokens: Int, cachedTokens: Int, predictedTokens: Int, prefillMs: Int, decodeMs: Int)

    case vocabLearnedFromEdit(count: Int)
    case featureToggled(feature: TrackableFeature, enabled: Bool)
    /// The history popover that shows the text from before Magic Format.
    case rawTranscript(action: RawTranscriptAction)
    case updateAction(kind: UpdateActionKind, fromVersion: SafeLabel?, toVersion: SafeLabel?)
    case error(type: AnalyticsErrorType, code: AnalyticsErrorCode)

    case meetingStarted(source: MeetingSource, continued: MeetingContinued)
    /// `durationMs` is the recorded time, without pauses, in whole minutes.
    case meetingEnded(durationMs: Int, tracks: MeetingTracks, reason: MeetingStopReason)
    /// `durationMs` runs from the stop, or from the launch that finishes a
    /// recording that a quit or a crash left, to the final transcript.
    case meetingTranscribed(outcome: MeetingOutcome, model: SafeLabel, segments: Int, durationMs: Int)
    /// Sent at the stop or the quit of a recording. `lines`: the transcript
    /// lines that showed while it recorded. `viewed`: the Transcript tab
    /// showed while it recorded. `interrupts`: the transcript chunks that a
    /// dictation stopped.
    case meetingLiveTranscript(outcome: MeetingLiveTranscriptOutcome, model: SafeLabel, lines: Int, viewed: Bool, interrupts: Int)
    /// `parts` is the number of transcript parts that got notes of their own;
    /// 1 when the transcript fit in one request, nil when no summary was written.
    /// `reason` is set for a failed summary.
    case meetingSummarized(provider: MeetingSummaryEngine, outcome: MeetingOutcome, reason: MeetingSummaryFailure?, parts: Int?, durationMs: Int)
    case chatGPTSignIn(outcome: ChatGPTSignInOutcome)
    /// How a call card closed. A card that the app closed itself (a recording
    /// started or stopped, or the call came back) sends nothing.
    case meetingCallCard(card: MeetingCallCardKind, action: MeetingCallCardAction)
    /// The first change to one part of a meeting's text in one visit of its
    /// page. No text.
    case meetingEdited(part: MeetingEditedText)
    /// The first start of a meeting's audio in one visit of its page.
    case meetingPlayed
    /// The user checked an action item. No text.
    case meetingActionItemChecked(place: MeetingActionItemPlace)
    /// A meeting went to the Trash.
    case meetingMovedToTrash
    /// A meeting came back from the Trash, also by Undo.
    case meetingRestored
    /// Open in Mail of a follow-up email opened the email app. No text and
    /// no addresses.
    case meetingEmailOpened(draft: MeetingEmailDraft)
    /// The page of a person opened. No name.
    case meetingPersonOpened
    /// A meeting joined a folder: by the user, or by the series of the
    /// folder (`auto`). No names.
    case meetingFolderAdded(auto: Bool)
    /// An imported file joined the list as a meeting. No text and no file
    /// name.
    case meetingImported(kind: MeetingImportKind)
    /// One Ask that ended with an answer or a failure. No question or
    /// answer text. `reason` is set for a failed Ask; `provider` is nil when
    /// no model ran.
    case meetingAsked(provider: MeetingSummaryEngine?, kind: MeetingAskKind, scope: MeetingAskScope, outcome: MeetingAskOutcome, reason: MeetingSummaryFailure?, durationMs: Int)
    /// One request from the suniye command line tool: the method name and
    /// the result, both from fixed lists. No text of the request or answer.
    case commandLineRequest(method: SafeLabel, result: SafeLabel)

    /// Self-observability of the analytics pipeline itself.
    case analyticsHealth(queueDepth: Int, uploadFailures: Int, evictedByTTL: Int, evictedBySize: Int)

    /// The wire event name (Analytics Engine `blob1`, snake_case, stable).
    public var name: String {
        switch self {
        case .appLaunch: return "app_launch"
        case .sessionEnd: return "session_end"
        case .dictationCompleted: return "dictation_completed"
        case .dictationBlocked: return "dictation_blocked"
        case .dictationCancelled: return "dictation_cancelled"
        case .dictationEmpty: return "dictation_empty"
        case .dictationEdited: return "dictation_edited"
        case .audioCaptureFailed: return "audio_capture_failed"
        case .audioCaptureInterrupted: return "audio_capture_interrupted"
        case .audioBackendUsed: return "audio_backend_used"
        case .permissionTransition: return "permission_transition"
        case .permissionRequest: return "permission_request"
        case .onboardingStep: return "onboarding_step"
        case .onboardingPracticeResult: return "onboarding_practice_result"
        case .onboardingOutcome: return "onboarding_outcome"
        case .onboardingWindowClosed: return "onboarding_window_closed"
        case .systemDefaultModel: return "system_default_model"
        case .mfNudge: return "mf_nudge"
        case .modelChanged: return "model_changed"
        case .modelDownload: return "model_download"
        case .modelLoad: return "model_load"
        case .llmGeneration: return "llm_generation"
        case .vocabLearnedFromEdit: return "vocab_learned_from_edit"
        case .featureToggled: return "feature_toggled"
        case .rawTranscript: return "raw_transcript"
        case .updateAction: return "update_action"
        case .error: return "error"
        case .meetingStarted: return "meeting_started"
        case .meetingEnded: return "meeting_ended"
        case .meetingTranscribed: return "meeting_transcribed"
        case .meetingLiveTranscript: return "meeting_live_transcript"
        case .meetingSummarized: return "meeting_summarized"
        case .chatGPTSignIn: return "chatgpt_sign_in"
        case .meetingCallCard: return "meeting_call_card"
        case .meetingEdited: return "meeting_edited"
        case .meetingPlayed: return "meeting_played"
        case .meetingActionItemChecked: return "meeting_action_item_checked"
        case .meetingMovedToTrash: return "meeting_moved_to_trash"
        case .meetingRestored: return "meeting_restored"
        case .meetingEmailOpened: return "meeting_email_opened"
        case .meetingPersonOpened: return "meeting_person_opened"
        case .meetingFolderAdded: return "meeting_folder_added"
        case .meetingImported: return "meeting_imported"
        case .meetingAsked: return "meeting_asked"
        case .commandLineRequest: return "cli_request"
        case .analyticsHealth: return "analytics_health"
        }
    }

    /// Typed properties for this event. Keys are the canonical field names the
    /// ingest Worker maps to positional Analytics Engine slots.
    public var props: [String: AnalyticsValue] {
        switch self {
        case let .appLaunch(device, settings, firstLaunch):
            var out = device.props
            out.merge(settings.props) { current, _ in current }
            out["first_launch"] = .bool(firstLaunch)
            return out
        case let .sessionEnd(durationMs, eventCount, cleanExit):
            return ["duration_ms": .int(durationMs), "event_count": .int(eventCount), "clean_exit": .bool(cleanExit)]
        case let .dictationCompleted(metrics):
            return metrics.props
        case let .dictationBlocked(reason):
            return ["reason": .label(reason)]
        case let .dictationCancelled(stage):
            return ["stage": .label(stage)]
        case let .dictationEmpty(reason):
            return ["empty_reason": .label(reason)]
        case let .dictationEdited(editRateBucket):
            return ["edit_rate_bucket": .int(editRateBucket)]
        case let .audioCaptureFailed(outcome):
            return ["outcome": .label(outcome)]
        case let .audioCaptureInterrupted(reason):
            return ["reason": .label(reason)]
        case let .audioBackendUsed(backend, fallbackOccurred, rung, inputStandIn):
            var out: [String: AnalyticsValue] = ["backend": .label(backend), "fallback_occurred": .bool(fallbackOccurred), "rung": .int(rung)]
            if let inputStandIn { out["input_stand_in"] = .label(inputStandIn) }
            return out
        case let .permissionTransition(kind, granted):
            return ["kind": .label(kind), "granted": .bool(granted)]
        case let .permissionRequest(kind, surface, outcome):
            // `kind` and `outcome` land in typed AE slots; `surface` rides the
            // blob20 props-JSON backstop until it earns a slot.
            return ["kind": .label(kind), "surface": .label(surface), "outcome": .label(outcome)]
        case let .onboardingStep(step, granted, resumed, elapsedMs, advancedBy):
            var out: [String: AnalyticsValue] = ["step": .label(step)]
            if let granted { out["granted"] = .bool(granted) }
            if let resumed { out["resumed"] = .bool(resumed) }
            if let elapsedMs { out["elapsed_ms"] = .int(elapsedMs) }
            if let advancedBy { out["advanced_by"] = .label(advancedBy) }
            return out
        case let .onboardingPracticeResult(outcome, attempt):
            return ["outcome": .label(outcome), "attempt": .int(attempt)]
        case let .onboardingOutcome(durationMs, practiced, micGranted, axGranted, modelReady, endedBy, practiceEdited):
            var out: [String: AnalyticsValue] = [
                "practiced": .bool(practiced),
                "mic_granted": .bool(micGranted),
                "ax_granted": .bool(axGranted),
                "model_ready": .bool(modelReady),
            ]
            if let durationMs { out["duration_ms"] = .int(durationMs) }
            if let endedBy { out["ended_by"] = .label(endedBy) }
            if let practiceEdited { out["practice_edited"] = .bool(practiceEdited) }
            return out
        case let .onboardingWindowClosed(step, elapsedMs):
            var out: [String: AnalyticsValue] = ["step": .label(step)]
            if let elapsedMs { out["elapsed_ms"] = .int(elapsedMs) }
            return out
        case let .systemDefaultModel(outcome, reason, model, durationMs):
            var out: [String: AnalyticsValue] = ["outcome": .label(outcome), "duration_ms": .int(durationMs)]
            if let reason { out["reason"] = .label(reason) }
            if let model { out["model"] = .label(model) }
            return out
        case let .mfNudge(action):
            return ["action": .label(action)]
        case let .modelChanged(kind, model):
            return ["kind": .label(kind), "model": .label(model)]
        case let .modelDownload(kind, model, outcome, durationMs):
            var out: [String: AnalyticsValue] = ["kind": .label(kind), "model": .label(model), "outcome": .label(outcome)]
            if let durationMs { out["duration_ms"] = .int(durationMs) }
            return out
        case let .modelLoad(model, loadMs, evicted):
            return ["model": .label(model), "load_ms": .int(loadMs), "evicted_by_keepalive": .bool(evicted)]
        case let .llmGeneration(model, promptTokens, cachedTokens, predictedTokens, prefillMs, decodeMs):
            return [
                "model": .label(model),
                "prompt_tokens": .int(promptTokens),
                "cached_tokens": .int(cachedTokens),
                "predicted_tokens": .int(predictedTokens),
                "prefill_ms": .int(prefillMs),
                "decode_ms": .int(decodeMs),
                "cache_hit": .bool(cachedTokens > promptTokens),
            ]
        case let .vocabLearnedFromEdit(count):
            return ["count": .int(count)]
        case let .featureToggled(feature, enabled):
            return ["feature": .label(feature), "enabled": .bool(enabled)]
        case let .rawTranscript(action):
            return ["action": .label(action)]
        case let .updateAction(kind, fromVersion, toVersion):
            var out: [String: AnalyticsValue] = ["kind": .label(kind)]
            if let fromVersion { out["from_version"] = .label(fromVersion) }
            if let toVersion { out["to_version"] = .label(toVersion) }
            return out
        case let .error(type, code):
            return ["type": .label(type), "code": .label(code)]
        case let .meetingStarted(source, continued):
            return ["source": .label(source), "continued": .label(continued)]
        case let .meetingEnded(durationMs, tracks, reason):
            return ["duration_ms": .int(durationMs), "tracks": .label(tracks), "reason": .label(reason)]
        case let .meetingTranscribed(outcome, model, segments, durationMs):
            return ["outcome": .label(outcome), "asr_model": .label(model), "segments": .int(segments), "duration_ms": .int(durationMs)]
        case let .meetingLiveTranscript(outcome, model, lines, viewed, interrupts):
            return ["outcome": .label(outcome), "asr_model": .label(model), "segments": .int(lines), "viewed": .bool(viewed), "interrupts": .int(interrupts)]
        case let .meetingSummarized(provider, outcome, reason, parts, durationMs):
            var out: [String: AnalyticsValue] = ["provider": .label(provider), "outcome": .label(outcome), "duration_ms": .int(durationMs)]
            if let reason { out["reason"] = .label(reason) }
            if let parts { out["parts"] = .int(parts) }
            return out
        case let .chatGPTSignIn(outcome):
            return ["outcome": .label(outcome)]
        case let .meetingCallCard(card, action):
            return ["kind": .label(card), "action": .label(action)]
        case let .meetingEdited(part):
            return ["kind": .label(part)]
        case .meetingPlayed:
            return [:]
        case let .meetingActionItemChecked(place):
            return ["kind": .label(place)]
        case .meetingMovedToTrash, .meetingRestored, .meetingPersonOpened:
            return [:]
        case let .meetingEmailOpened(draft):
            return ["kind": .label(draft)]
        case let .meetingFolderAdded(auto):
            return ["auto": .bool(auto)]
        case let .meetingImported(kind):
            return ["kind": .label(kind)]
        case let .meetingAsked(provider, kind, scope, outcome, reason, durationMs):
            var out: [String: AnalyticsValue] = [
                "request": .label(kind),
                "scope": .label(scope),
                "outcome": .label(outcome),
                "duration_ms": .int(durationMs),
            ]
            if let provider { out["provider"] = .label(provider) }
            if let reason { out["reason"] = .label(reason) }
            return out
        case let .commandLineRequest(method, result):
            return ["kind": .label(method), "outcome": .label(result)]
        case let .analyticsHealth(queueDepth, uploadFailures, evictedByTTL, evictedBySize):
            return [
                "queue_depth": .int(queueDepth),
                "upload_failures": .int(uploadFailures),
                "evicted_by_ttl": .int(evictedByTTL),
                "evicted_by_size": .int(evictedBySize),
            ]
        }
    }
}
