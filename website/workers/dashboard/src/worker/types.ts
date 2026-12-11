// Shapes shared by the dashboard Worker and the React app.

export interface TimePoint {
  day: string; // YYYY-MM-DD
  value: number;
}

export interface Breakdown {
  label: string;
  value: number;
}

export interface LatencySummary {
  stage: string;
  p50: number;
  p95: number;
}

/**
 * Filterable dimensions. Values are matched against the AE slot / D1 column the
 * dimension lives in; dims are event-aware — a dim whose slot is occupied by a
 * native field on some event yields an honest empty result there, never
 * silently-unfiltered data (see whereFiltersAE in stats.ts).
 */
export const FILTER_DIMS = [
  "version", "channel", "country", "ram",
  "chip", "os", "mac_model", "arch", "cpu_cores",
  "asr_model", "cleanup_model", "language", "target",
] as const;
export type FilterDim = (typeof FILTER_DIMS)[number];
/**
 * A dimension maps to a *set* of selected values (OR within a dimension), and
 * dimensions combine with AND — the standard faceted-filter model. An empty or
 * absent array means the dimension isn't constrained.
 */
export type Filters = Partial<Record<FilterDim, string[]>>;

/** One selectable filter value plus how much data it represents in-context. */
export interface FilterOption {
  value: string | number;
  /**
   * Dictations matching this value under the *other* active filters (this
   * dimension excluded), range-scoped — a live facet count so slicing is
   * informed, not blind. Zero when the combination has no data yet.
   */
  count: number;
}

/**
 * Panels whose underlying event cannot honor one of the active filters. The
 * value is the offending dim; the FE renders an explicit "not recorded under
 * {dim}" state instead of a fake zero. Server-computed from DIM_SPECS so the
 * FE never mirrors slot-availability knowledge.
 */
export interface BlockedPanels {
  activeInstalls?: FilterDim;
  audio?: FilterDim;
  errors?: FilterDim;
  edits?: FilterDim;
  crash?: FilterDim;
  modelLoad?: FilterDim;
  /** D1 install registry (installs tile, new-installs, fleet breakdowns). */
  installs?: FilterDim;
  onboardingFunnel?: FilterDim;
  systemModel?: FilterDim;
  practice?: FilterDim;
  /** onboarding_outcome: duration and how onboarding ended. */
  onboardingOutcome?: FilterDim;
  windowClosed?: FilterDim;
  permissions?: FilterDim;
  blockedReasons?: FilterDim;
  escCancels?: FilterDim;
  emptyDictations?: FilterDim;
  updateActions?: FilterDim;
  rawTranscript?: FilterDim;
  /** app_launch settings snapshot (double-tap availability). */
  launchSettings?: FilterDim;
  commandLine?: FilterDim;
  meetingStarted?: FilterDim;
  meetingEnded?: FilterDim;
  meetingTranscribed?: FilterDim;
  meetingSummarized?: FilterDim;
  chatgptSignIn?: FilterDim;
  callCards?: FilterDim;
  meetingEdits?: FilterDim;
  meetingPlays?: FilterDim;
  meetingLiveTranscript?: FilterDim;
  modelDownloads?: FilterDim;
  modelChoices?: FilterDim;
}

/** One onboarding step: installs that reached it, and that as a share of Welcome. */
export interface OnboardingFunnelStep {
  step: string;
  installs: number;
  /** null when no install reached Welcome in the window (render "—"). */
  pctOfWelcome: number | null;
}

export interface OnboardingStats {
  /** welcome → speak → type_anywhere → more → completed, in that order. */
  funnel: OnboardingFunnelStep[];
  /** system_default_model outcomes: adopted / unavailable / failed. */
  systemModelOutcomes: Breakdown[];
  /** Share of fresh installs that started on the built-in model; null when none. */
  systemModelAdoptionPct: number | null;
  /** Why the built-in model was not adopted (non-adopted rows only). */
  systemModelReasons: Breakdown[];
  /** How long the built-in model check took (p50/p95). */
  systemModelCheckMs: LatencySummary;
  practiceOutcomes: Breakdown[];
  /** Wall-clock onboarding duration (p50/p95) from onboarding_outcome. */
  durationMs: LatencySummary;
  /** finish_button vs window_closed (v1 onward). */
  endedBy: Breakdown[];
  /** The step people closed the window on before finishing. */
  windowClosedAt: Breakdown[];
  /** "kind · outcome" across every permission-ask surface. */
  permissionAsks: Breakdown[];
}

/** Use of the dictation features that shipped after onboarding v1. */
export interface FeatureUseStats {
  /** dictation_completed by source: hotkey (hold), hotkey_lock (double tap), manual. */
  dictationSources: Breakdown[];
  /** Recordings the user canceled with Esc. */
  escCancels: number;
  /** Why a capture used another microphone than the chosen one. */
  micStandIns: Breakdown[];
  /** no_speech vs empty_transcript; rows from older app versions carry no reason. */
  emptyDictationReasons: Breakdown[];
  updateActions: Breakdown[];
  /** The "Original" popover in history: opened, copied. */
  rawTranscriptActions: Breakdown[];
  /** Installs by whether a double tap can lock a recording, or the Globe conflict. */
  doubleTapAvailability: Breakdown[];
}

/** p50/p95 of one duration for each value of a label, with the event count. */
export interface QuantilesBy {
  label: string;
  p50: number;
  p95: number;
  count: number;
}

/** Requests from the suniye command line tool (cli_request). */
export interface CommandLineStats {
  requests: number;
  /** Installs that sent at least one request. */
  installs: number;
  methods: Breakdown[];
  /** `ok` or the error code of the answer. */
  results: Breakdown[];
  /** "method · error code" for answers that were not `ok`. */
  failures: Breakdown[];
}

export interface MeetingStats {
  /** manual, offer, automatic. */
  sources: Breakdown[];
  stopReasons: Breakdown[];
  /** Which audio tracks the recording kept: you, them, you_them, none. */
  tracks: Breakdown[];
  /** Recorded time without pauses (p50/p95). The app sends whole minutes. */
  recordedMs: LatencySummary;
  transcriptOutcomes: Breakdown[];
  /** Time from Stop to the final transcript, per speech model (done transcripts only). */
  transcriptMsByModel: QuantilesBy[];
  /** "provider · outcome". */
  summaries: Breakdown[];
  /** "provider · reason" for failed summaries. */
  summaryFailures: Breakdown[];
  /** Summary time per provider (done summaries only). */
  summaryMsByProvider: QuantilesBy[];
  chatgptSignIns: Breakdown[];
  /** "card · action". */
  callCards: Breakdown[];
  /** Which part of a meeting people changed: title, transcript, summary. */
  edits: Breakdown[];
  plays: number;
  liveTranscript: LiveTranscriptStats;
}

/** meeting_live_transcript: one event per recording that stopped or quit. */
export interface LiveTranscriptStats {
  /** live, failed, loading, waited. */
  outcomes: Breakdown[];
  /** Recordings whose transcript decoded while they recorded: the base of the shares. */
  live: number;
  /** Shares of `live` recordings; null when there is none or the count query failed. */
  withLinesPct: number | null;
  viewedPct: number | null;
  interruptedPct: number | null;
  /** Transcript chunks that a dictation stopped, over the live recordings. */
  interrupts: number;
}

/** model_download counts for one speech model, by outcome. */
export interface SpeechModelDownloads {
  model: string;
  started: number;
  completed: number;
  failed: number;
  canceled: number;
  /** Download time of completed downloads (p50/p95). */
  completedMs: LatencySummary;
}

export interface SpeechModelStats {
  /** Most started first. */
  downloads: SpeechModelDownloads[];
  /** The speech model people switched to (model_changed). */
  choices: Breakdown[];
  /** What key up did in dictations that decoded at pauses: reused, decoded or off. */
  pauseDecodes: Breakdown[];
}

export interface StatsResponse {
  rangeDays: number;
  /** The filters actually applied (post-sanitization) — the FE's source of truth. */
  appliedFilters: Filters;
  blocked: BlockedPanels;
  wordsPerDay: TimePoint[];
  activeInstallsPerDay: TimePoint[];
  newInstallsPerDay: TimePoint[];
  totalInstalls: number;
  asrModelBreakdown: Breakdown[];
  chipBreakdown: Breakdown[];
  ramBreakdown: Breakdown[];
  countryBreakdown: Breakdown[];
  /** null when there are no dictations in the window (render "—", not "0%"). */
  magicFormatAdoptionPct: number | null;
  fallbackReasons: Breakdown[];
  /** Per-stage p50/p95 incl. model_load (cold model start) and llm_prefill (local LLM prompt processing). */
  latency: LatencySummary[];
  /**
   * Share of local-LLM generations (llm_generation) whose prompt prefix was
   * served from llama-server's KV cache (%) — i.e. the prewarm probe primed it.
   * null (→ "—") when the window has no local generations.
   */
  llmCacheHitRatePct: number | null;
  errorsByType: Breakdown[];
  /**
   * Clean-session proxy (session_ends / launches), as crash-FREE %. null when
   * either stream is absent in the window (render "—").
   */
  crashFreeRatePct: number | null;
  audioBackends: Breakdown[];
  audioFallbackRatePct: number;
  /** Median post-insertion edit-rate bucket (%) over edited dictations. */
  editRateMedianPct: number;
  /**
   * Share of *finalized* dictations that were edited (%), derived from the
   * dictation_edited stream alone (edited / finalized) so it's bounded ≤ 100.
   * null (→ "—") when no edit sessions have finalized in the window.
   */
  editedSharePct: number | null;
  keepAliveEvictions: number;
  /** dictation_completed count in the window under the active filters. */
  segmentEventCount: number;
  onboarding: OnboardingStats;
  featureUse: FeatureUseStats;
  /** Why dictation starts were refused (wrong_phase, mic_denied, released_during_prompt, …). */
  dictationBlockedReasons: Breakdown[];
  commandLine: CommandLineStats;
  meetings: MeetingStats;
  speechModels: SpeechModelStats;
  /**
   * Selectable values per dimension, each with a contextual facet count
   * (dictations under the other active filters). Ordered by count, so the most
   * common values lead. See FilterOption.
   */
  filterOptions: Partial<Record<FilterDim, FilterOption[]>>;
}

/** Minimal D1 binding shape (read-only usage). */
export interface D1Result<T> {
  results: T[];
}
export interface D1Database {
  prepare(query: string): D1PreparedStatement;
}
export interface D1PreparedStatement {
  bind(...values: unknown[]): D1PreparedStatement;
  all<T = Record<string, unknown>>(): Promise<D1Result<T>>;
  first<T = Record<string, unknown>>(): Promise<T | null>;
}

export interface DashboardEnv {
  INSTALLS_DB?: D1Database;
  ASSETS?: { fetch(request: Request): Promise<Response> };
  CF_ACCOUNT_ID?: string;
  AE_API_TOKEN?: string;
  AE_DATASET?: string;
  AE_WEB_DATASET?: string;
  CF_ACCESS_TEAM_DOMAIN?: string; // e.g. myteam.cloudflareaccess.com
  CF_ACCESS_AUD?: string;
}
