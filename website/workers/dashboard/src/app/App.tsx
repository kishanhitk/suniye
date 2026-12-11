import { useCallback, useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import { AreaTrend } from "./components/AreaTrend";
import { BreakdownList } from "./components/BreakdownList";
import { EmptyState } from "./components/EmptyState";
import { FilterBar } from "./components/FilterBar";
import { LatencyBars } from "./components/LatencyBars";
import { MiniBars } from "./components/MiniBars";
import { QuantileList } from "./components/QuantileList";
import { Section } from "./components/Section";
import { Skeleton } from "./components/Skeleton";
import { KeyFigure, TotalsStrip } from "./components/TotalsStrip";
import { Sparkline } from "./components/Sparkline";
import { deltaPct, formatCount, formatMs, formatPct, relativeTime } from "./lib/utils";
import { FILTER_DIMS } from "./types";
import type { FilterDim, Filters, StatsResponse } from "./types";
import { WebView } from "./WebView";

const RANGES = [7, 30, 90];

/** "Not recorded under {dim}" copy — the server decides WHICH panels are blocked. */
const sharePct = (pct: number | null) => (pct === null ? "—" : formatPct(pct));
const notRecorded = (dim: FilterDim) => `Not recorded under the ${dim.replace("_", " ")} filter.`;

const clampRange = (n: number) => (RANGES.includes(n) ? n : 30);

/** Onboarding step wire names → the screen names people know. */
const STEP_LABELS: Record<string, string> = {
  welcome: "welcome",
  speak: "try first dictation",
  type_anywhere: "dictate anywhere",
  more: "there's more",
  completed: "finished",
};
const stepLabel = (step: string) => STEP_LABELS[step] ?? step;

/** dictation_completed source wire names → what the user did. */
const SOURCE_LABELS: Record<string, string> = {
  hotkey: "hold",
  hotkey_lock: "double-tap lock",
  manual: "pill",
};

/** A titled panel that shows the "not recorded" state when a filter blocks its event. */
function Panel({ title, blockedBy, children }: { title: string; blockedBy?: FilterDim; children: ReactNode }) {
  return (
    <div>
      <h3 className="mb-2 text-sm text-ink">{title}</h3>
      {blockedBy ? <EmptyState message={notRecorded(blockedBy)} /> : children}
    </div>
  );
}

/** "p50 / p95" for a duration pair, or an em dash when the window has none. */
const quantilePair = (p50: number, p95: number) =>
  p50 > 0 || p95 > 0 ? `${formatMs(p50)} / ${formatMs(p95)}` : "—";

/** Hydrate range + filters from the URL so a sliced view is shareable and
 *  survives reload. Multi-value dims arrive as repeated params. */
function stateFromUrl(): { range: number; filters: Filters } {
  if (typeof window === "undefined") return { range: 30, filters: {} };
  const p = new URLSearchParams(window.location.search);
  const filters: Filters = {};
  for (const dim of FILTER_DIMS) {
    const values = p.getAll(dim).filter(Boolean);
    if (values.length > 0) filters[dim] = values;
  }
  return { range: clampRange(Number(p.get("range"))), filters };
}

const initial = stateFromUrl();

export default function App() {
  const [tab, setTab] = useState<"app" | "web">("app");
  const [range, setRange] = useState(initial.range);
  const [filters, setFilters] = useState<Filters>(initial.filters);
  const [stats, setStats] = useState<StatsResponse | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [loading, setLoading] = useState(true);
  const [fetchedAt, setFetchedAt] = useState<number | null>(null);
  const [retryNonce, setRetryNonce] = useState(0);
  const rangeRefs = useRef<Array<HTMLButtonElement | null>>([]);
  // Monotonic request id: only the most recently *issued* fetch may apply its
  // result, so an overlapping silent refresh that resolves out of order can't
  // roll the dashboard back to stale data.
  const reqSeq = useRef(0);

  // Re-render each minute so the "updated Xm ago" stamp stays honest.
  const [, setTick] = useState(0);
  useEffect(() => {
    const id = setInterval(() => setTick((t) => t + 1), 60_000);
    return () => clearInterval(id);
  }, []);

  // `silent` = a background refresh (poll / tab-focus): update the data in place
  // without the loading skeleton or clobbering the view with a transient error.
  const fetchStats = useCallback(async (silent: boolean, signal: AbortSignal) => {
    if (!silent) {
      setLoading(true);
      setError(null);
    }
    const seq = ++reqSeq.current;
    const params = new URLSearchParams({ range: String(range) });
    for (const dim of FILTER_DIMS) {
      for (const value of filters[dim] ?? []) params.append(dim, value);
    }
    try {
      const r = await fetch(`/api/stats?${params}`, { signal });
      if (!r.ok) throw new Error(`HTTP ${r.status}`);
      const data = (await r.json()) as StatsResponse;
      if (seq !== reqSeq.current) return; // a newer request has since started — its result wins
      setStats(data);
      setFetchedAt(Date.now());
      setError(null);
    } catch (e) {
      if (!signal.aborted && !silent) setError(String(e));
    } finally {
      if (!signal.aborted && !silent) setLoading(false);
    }
  }, [range, filters]);

  // Foreground load: on range / filter change and manual retry.
  useEffect(() => {
    const controller = new AbortController();
    fetchStats(false, controller.signal);
    return () => controller.abort();
  }, [fetchStats, retryNonce]);

  // Keep it live: silently refresh every 15s while the tab is visible, and
  // immediately on tab focus / visibility, so returning to the tab is current.
  useEffect(() => {
    const controller = new AbortController();
    const refresh = () => {
      if (document.visibilityState === "visible") fetchStats(true, controller.signal);
    };
    const id = window.setInterval(refresh, 15_000);
    document.addEventListener("visibilitychange", refresh);
    window.addEventListener("focus", refresh);
    return () => {
      window.clearInterval(id);
      controller.abort();
      document.removeEventListener("visibilitychange", refresh);
      window.removeEventListener("focus", refresh);
    };
  }, [fetchStats]);

  // Mirror range + filters into the URL (canonical order, replaceState so the
  // back button isn't spammed) — the current slice is always shareable.
  useEffect(() => {
    const p = new URLSearchParams();
    if (range !== 30) p.set("range", String(range));
    for (const dim of FILTER_DIMS) {
      for (const value of filters[dim] ?? []) p.append(dim, value);
    }
    const qs = p.toString();
    window.history.replaceState(null, "", qs ? `?${qs}` : window.location.pathname);
  }, [range, filters]);

  // Add/remove one value within a dimension (OR within a dim). Dropping the last
  // value removes the dimension entirely.
  const toggleFilter = useCallback((dim: FilterDim, value: string) => {
    setFilters((prev) => {
      const current = prev[dim] ?? [];
      const nextValues = current.includes(value)
        ? current.filter((v) => v !== value)
        : [...current, value];
      const next = { ...prev };
      if (nextValues.length > 0) next[dim] = nextValues;
      else delete next[dim];
      return next;
    });
  }, []);

  const clearDim = useCallback((dim: FilterDim) => {
    setFilters((prev) => {
      const next = { ...prev };
      delete next[dim];
      return next;
    });
  }, []);

  // Defensive: a stale/cached response without `blocked` must degrade to
  // "nothing blocked", never crash the whole dashboard.
  const blocked = stats?.blocked ?? {};

  const totalWords = useMemo(
    () => stats?.wordsPerDay.reduce((sum, p) => sum + p.value, 0) ?? 0,
    [stats]
  );
  const newInstalls = useMemo(
    () => stats?.newInstallsPerDay.reduce((sum, p) => sum + p.value, 0) ?? 0,
    [stats]
  );
  const wordsDelta = stats ? deltaPct(stats.wordsPerDay, stats.rangeDays) : null;

  const onRangeKeyDown = (event: React.KeyboardEvent, index: number) => {
    if (event.key !== "ArrowLeft" && event.key !== "ArrowRight") return;
    event.preventDefault();
    const next = (index + (event.key === "ArrowRight" ? 1 : -1) + RANGES.length) % RANGES.length;
    setRange(RANGES[next]);
    rangeRefs.current[next]?.focus();
  };

  return (
    <div className="mx-auto max-w-6xl px-6 pb-16">
      <header className="sticky top-0 z-10 -mx-6 border-b border-line bg-paper/95 px-6 py-4 backdrop-blur">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <h1 className="font-mono text-sm uppercase tracking-[0.2em] text-ink">
            Suniye <span className="text-muted">·</span> Analytics
          </h1>
          <div className="flex items-center gap-4">
            <p className="hidden font-mono text-[11px] text-muted sm:block" aria-live="polite">
              {tab === "app"
                ? (loading ? "updating…" : fetchedAt ? `updated ${relativeTime(fetchedAt)}` : "loading…")
                : null}
            </p>
            <div role="tablist" aria-label="Dashboard section" className="flex rounded-lg border border-line p-0.5">
              <button
                role="tab"
                aria-selected={tab === "app"}
                onClick={() => setTab("app")}
                className={
                  tab === "app"
                    ? "rounded-md bg-ink px-3 py-1 font-mono text-xs text-paper"
                    : "rounded-md px-3 py-1 font-mono text-xs text-muted hover:text-ink"
                }
              >
                App
              </button>
              <button
                role="tab"
                aria-selected={tab === "web"}
                onClick={() => setTab("web")}
                className={
                  tab === "web"
                    ? "rounded-md bg-ink px-3 py-1 font-mono text-xs text-paper"
                    : "rounded-md px-3 py-1 font-mono text-xs text-muted hover:text-ink"
                }
              >
                Web
              </button>
            </div>
            <div role="radiogroup" aria-label="Time range" className="flex rounded-lg border border-line p-0.5">
              {RANGES.map((r, i) => (
                <button
                  key={r}
                  ref={(el) => { rangeRefs.current[i] = el; }}
                  role="radio"
                  aria-checked={r === range}
                  tabIndex={r === range ? 0 : -1}
                  onClick={() => setRange(r)}
                  onKeyDown={(e) => onRangeKeyDown(e, i)}
                  className={
                    r === range
                      ? "rounded-md bg-ink px-3 py-1 font-mono text-xs text-paper"
                      : "rounded-md px-3 py-1 font-mono text-xs text-muted hover:text-ink"
                  }
                >
                  {r}d
                </button>
              ))}
            </div>
          </div>
        </div>
      </header>

      <main>
        {tab === "web" && <WebView range={range} />}

        {tab === "app" && stats && (
          <FilterBar
            options={stats.filterOptions}
            filters={filters}
            segmentCount={loading ? null : stats.segmentEventCount}
            onToggle={toggleFilter}
            onClearDim={clearDim}
            onClear={() => setFilters({})}
          />
        )}

        {tab === "app" && error && (
          <div className="border-t border-line py-6" role="alert">
            <p className="text-sm text-ink">Couldn't load stats ({error}).</p>
            <button
              onClick={() => setRetryNonce((n) => n + 1)}
              className="mt-3 rounded-md border border-line px-3 py-1.5 font-mono text-xs text-ink hover:bg-surface"
            >
              Retry
            </button>
          </div>
        )}

        {tab === "app" && !stats && !error && (
          // First load: reserve the page's shape so data doesn't shift the layout.
          <div className="space-y-6 pt-6" aria-hidden>
            <div className="grid grid-cols-2 gap-8 md:grid-cols-4">
              {[0, 1, 2, 3].map((i) => <Skeleton key={i} className="h-20" />)}
            </div>
            <Skeleton className="h-52" />
            <Skeleton className="h-40" />
            <Skeleton className="h-40" />
          </div>
        )}

        {tab === "app" && stats && (
          <>
            <div className="border-t border-line py-7">
              <TotalsStrip>
                <KeyFigure
                  label="Words dictated"
                  value={formatCount(totalWords)}
                  accent
                  extra={<Sparkline data={stats.wordsPerDay} />}
                  detail={wordsDelta === null ? undefined : `${wordsDelta >= 0 ? "+" : ""}${wordsDelta.toFixed(0)}% vs prior half`}
                />
                <KeyFigure
                  label="Installs"
                  value={blocked.installs ? "—" : formatCount(stats.totalInstalls)}
                  detail={
                    blocked.installs
                      ? notRecorded(blocked.installs)
                      : newInstalls > 0 ? `+${formatCount(newInstalls)} new in window` : "all-time"
                  }
                />
                <KeyFigure
                  label="Magic Format"
                  value={stats.magicFormatAdoptionPct === null ? "—" : formatPct(stats.magicFormatAdoptionPct)}
                  detail={stats.magicFormatAdoptionPct === null ? "no dictations yet" : "of dictations polished"}
                />
                <KeyFigure
                  label="Crash-free"
                  value={blocked.crash || stats.crashFreeRatePct === null ? "—" : formatPct(stats.crashFreeRatePct, 1)}
                  detail={
                    blocked.crash ? notRecorded(blocked.crash)
                      : stats.crashFreeRatePct === null ? "not enough sessions yet"
                      : "clean session proxy"
                  }
                />
              </TotalsStrip>
            </div>

            <Section eyebrow="Usage" note="bucketed on device time · sampling-corrected">
              <div className="grid gap-8 md:grid-cols-3">
                <div>
                  <h3 className="mb-2 text-sm text-ink">Words / day</h3>
                  {stats.wordsPerDay.length > 0
                    ? <AreaTrend data={stats.wordsPerDay} tone="accent" label="Words dictated per day" />
                    : <EmptyState message="No dictations in this window yet." className="min-h-[200px]" />}
                </div>
                <div>
                  <h3 className="mb-2 text-sm text-ink">Active installs / day</h3>
                  {blocked.activeInstalls ? (
                    <EmptyState message={notRecorded(blocked.activeInstalls)} className="min-h-[200px]" />
                  ) : stats.activeInstallsPerDay.length > 0 ? (
                    <AreaTrend data={stats.activeInstallsPerDay} label="Active installs per day" />
                  ) : (
                    <EmptyState message="No activity in this window yet." className="min-h-[200px]" />
                  )}
                </div>
                <div>
                  <h3 className="mb-2 text-sm text-ink">New installs / day</h3>
                  {blocked.installs ? (
                    <EmptyState message={notRecorded(blocked.installs)} className="min-h-[200px]" />
                  ) : stats.newInstallsPerDay.length > 0 ? (
                    <MiniBars data={stats.newInstallsPerDay} />
                  ) : (
                    <EmptyState message="No new installs in this window." className="min-h-[200px]" />
                  )}
                </div>
              </div>
            </Section>

            {stats.onboarding && (
              <Section eyebrow="Onboarding" note="installs that reached each screen · sampling-corrected">
                <div className="grid gap-8 md:grid-cols-3">
                  <div>
                    <h3 className="mb-2 text-sm text-ink">Funnel</h3>
                    {blocked.onboardingFunnel ? (
                      <EmptyState message={notRecorded(blocked.onboardingFunnel)} />
                    ) : (
                      <BreakdownList
                        items={stats.onboarding.funnel.every((step) => step.installs === 0) ? [] : stats.onboarding.funnel.map((step) => ({
                          label: `${stepLabel(step.step)}${step.pctOfWelcome === null ? "" : ` · ${formatPct(step.pctOfWelcome)}`}`,
                          value: step.installs,
                        }))}
                        emptyMessage="No onboarding in this window."
                      />
                    )}
                  </div>
                  <div>
                    <h3 className="mb-2 text-sm text-ink">Built-in speech model</h3>
                    {blocked.systemModel ? (
                      <EmptyState message={notRecorded(blocked.systemModel)} />
                    ) : stats.onboarding.systemModelAdoptionPct === null ? (
                      <EmptyState message="No fresh installs checked in this window." />
                    ) : (
                      <>
                        <p className="font-mono text-2xl tabular-nums text-ink">{formatPct(stats.onboarding.systemModelAdoptionPct)}</p>
                        <p className="mb-3 mt-1 font-mono text-[11px] text-muted">
                          of fresh installs started without a download · check took {quantilePair(stats.onboarding.systemModelCheckMs.p50, stats.onboarding.systemModelCheckMs.p95)}
                        </p>
                        <BreakdownList items={stats.onboarding.systemModelReasons} emptyMessage="Every check adopted it." />
                      </>
                    )}
                  </div>
                  <div>
                    <h3 className="mb-2 text-sm text-ink">First dictation</h3>
                    {blocked.practice ? (
                      <EmptyState message={notRecorded(blocked.practice)} />
                    ) : (
                      <BreakdownList items={stats.onboarding.practiceOutcomes} emptyMessage="No practice attempts in this window." />
                    )}
                  </div>
                  <div>
                    <h3 className="mb-2 text-sm text-ink">How onboarding ended</h3>
                    {blocked.onboardingOutcome ? (
                      <EmptyState message={notRecorded(blocked.onboardingOutcome)} />
                    ) : (
                      <>
                        <p className="mb-3 font-mono text-[11px] text-muted">
                          took {quantilePair(stats.onboarding.durationMs.p50, stats.onboarding.durationMs.p95)} (p50 / p95)
                        </p>
                        <BreakdownList items={stats.onboarding.endedBy} emptyMessage="No finished onboarding in this window." />
                      </>
                    )}
                  </div>
                  <div>
                    <h3 className="mb-2 text-sm text-ink">Window closed on</h3>
                    {blocked.windowClosed ? (
                      <EmptyState message={notRecorded(blocked.windowClosed)} />
                    ) : (
                      <BreakdownList
                        items={stats.onboarding.windowClosedAt.map((b) => ({ ...b, label: stepLabel(b.label) }))}
                        emptyMessage="Nobody left onboarding early."
                      />
                    )}
                  </div>
                  <div>
                    <h3 className="mb-2 text-sm text-ink">Permission asks</h3>
                    {blocked.permissions ? (
                      <EmptyState message={notRecorded(blocked.permissions)} />
                    ) : (
                      <BreakdownList items={stats.onboarding.permissionAsks} emptyMessage="No permission asks in this window." />
                    )}
                  </div>
                </div>
              </Section>
            )}

            {stats.featureUse && (
              <Section eyebrow="Feature use" note="event counts · double-tap availability counts installs">
                <div className="grid gap-8 md:grid-cols-3">
                  <div>
                    <h3 className="mb-2 text-sm text-ink">How dictations start</h3>
                    <BreakdownList
                      items={stats.featureUse.dictationSources.map((b) => ({ ...b, label: SOURCE_LABELS[b.label] ?? b.label }))}
                      emptyMessage="No dictations in this window."
                    />
                    <p className="mt-2 font-mono text-[11px] text-muted">
                      {blocked.escCancels
                        ? `Esc cancels: ${notRecorded(blocked.escCancels).toLowerCase()}`
                        : `${formatCount(stats.featureUse.escCancels)} canceled with Esc`}
                    </p>
                  </div>
                  <div>
                    <h3 className="mb-2 text-sm text-ink">Double-tap availability</h3>
                    {blocked.launchSettings ? (
                      <EmptyState message={notRecorded(blocked.launchSettings)} />
                    ) : (
                      <>
                        <BreakdownList items={stats.featureUse.doubleTapAvailability} emptyMessage="No launches with this setting in this window." />
                        {stats.featureUse.doubleTapAvailability.length > 0 && (
                          <p className="mt-2 font-mono text-[11px] text-muted">installs · globe_* = macOS also acts on a Globe tap</p>
                        )}
                      </>
                    )}
                  </div>
                  <div>
                    <h3 className="mb-2 text-sm text-ink">Microphone stand-in</h3>
                    {blocked.audio ? (
                      <EmptyState message={notRecorded(blocked.audio)} />
                    ) : (
                      <BreakdownList items={stats.featureUse.micStandIns} emptyMessage="No stand-in microphone in this window." />
                    )}
                  </div>
                  <div>
                    <h3 className="mb-2 text-sm text-ink">Empty dictations</h3>
                    {blocked.emptyDictations ? (
                      <EmptyState message={notRecorded(blocked.emptyDictations)} />
                    ) : (
                      <BreakdownList items={stats.featureUse.emptyDictationReasons} emptyMessage="No empty dictations with a reason in this window." />
                    )}
                  </div>
                  <div>
                    <h3 className="mb-2 text-sm text-ink">Update actions</h3>
                    {blocked.updateActions ? (
                      <EmptyState message={notRecorded(blocked.updateActions)} />
                    ) : (
                      <BreakdownList items={stats.featureUse.updateActions} emptyMessage="No update actions in this window." />
                    )}
                  </div>
                  <div>
                    <h3 className="mb-2 text-sm text-ink">Original transcript</h3>
                    {blocked.rawTranscript ? (
                      <EmptyState message={notRecorded(blocked.rawTranscript)} />
                    ) : (
                      <BreakdownList items={stats.featureUse.rawTranscriptActions} emptyMessage="Nobody opened an original in this window." />
                    )}
                  </div>
                </div>
              </Section>
            )}

            {stats.commandLine && (
              <Section eyebrow="Command line" note="requests from the suniye tool · sampling-corrected">
                {blocked.commandLine ? (
                  <EmptyState message={notRecorded(blocked.commandLine)} />
                ) : (
                  <>
                    <p className="mb-4 font-mono text-[11px] text-muted">
                      {formatCount(stats.commandLine.requests)} requests from {formatCount(stats.commandLine.installs)} installs
                    </p>
                    <div className="grid gap-8 md:grid-cols-3">
                      <Panel title="Methods">
                        <BreakdownList items={stats.commandLine.methods} emptyMessage="No requests in this window." />
                      </Panel>
                      <Panel title="Results">
                        <BreakdownList items={stats.commandLine.results} emptyMessage="No requests in this window." />
                      </Panel>
                      <Panel title="Failed requests">
                        <BreakdownList items={stats.commandLine.failures} emptyMessage="No failed requests in this window." />
                      </Panel>
                    </div>
                  </>
                )}
              </Section>
            )}

            {stats.meetings && (
              <Section eyebrow="Meetings" note="event counts · times p50 / p95 · count">
                <div className="grid gap-8 md:grid-cols-3">
                  <Panel title="How recordings start" blockedBy={blocked.meetingStarted}>
                    <BreakdownList items={stats.meetings.sources} emptyMessage="No recordings in this window." />
                  </Panel>
                  <Panel title="Why recordings stop" blockedBy={blocked.meetingEnded}>
                    <p className="mb-3 font-mono text-[11px] text-muted">
                      recorded {quantilePair(stats.meetings.recordedMs.p50, stats.meetings.recordedMs.p95)} (p50 / p95)
                    </p>
                    <BreakdownList items={stats.meetings.stopReasons} emptyMessage="No finished recordings in this window." />
                  </Panel>
                  <Panel title="Audio tracks" blockedBy={blocked.meetingEnded}>
                    <BreakdownList items={stats.meetings.tracks} emptyMessage="No finished recordings in this window." />
                  </Panel>
                  <Panel title="Stop to final transcript, per model" blockedBy={blocked.meetingTranscribed}>
                    <QuantileList items={stats.meetings.transcriptMsByModel} emptyMessage="No finished transcripts in this window." />
                  </Panel>
                  <Panel title="Transcript outcomes" blockedBy={blocked.meetingTranscribed}>
                    <BreakdownList items={stats.meetings.transcriptOutcomes} emptyMessage="No transcripts in this window." />
                  </Panel>
                  <Panel title="Live transcript" blockedBy={blocked.meetingLiveTranscript}>
                    {stats.meetings.liveTranscript.live > 0 && (
                      <p className="mb-3 font-mono text-[11px] text-muted">
                        of {formatCount(stats.meetings.liveTranscript.live)} live: {sharePct(stats.meetings.liveTranscript.withLinesPct)} showed lines,{" "}
                        {sharePct(stats.meetings.liveTranscript.viewedPct)} opened the tab,{" "}
                        {sharePct(stats.meetings.liveTranscript.interruptedPct)} had a dictation stop a chunk ({formatCount(stats.meetings.liveTranscript.interrupts)} chunks)
                      </p>
                    )}
                    <BreakdownList items={stats.meetings.liveTranscript.outcomes} emptyMessage="No live transcripts in this window." />
                  </Panel>
                  <Panel title="Summaries" blockedBy={blocked.meetingSummarized}>
                    <BreakdownList items={stats.meetings.summaries} emptyMessage="No summaries in this window." />
                  </Panel>
                  <Panel title="Summary time, per provider" blockedBy={blocked.meetingSummarized}>
                    <QuantileList items={stats.meetings.summaryMsByProvider} emptyMessage="No finished summaries in this window." />
                  </Panel>
                  <Panel title="Failed summaries" blockedBy={blocked.meetingSummarized}>
                    <BreakdownList items={stats.meetings.summaryFailures} emptyMessage="No failed summaries in this window." />
                  </Panel>
                  <Panel title="ChatGPT sign-in" blockedBy={blocked.chatgptSignIn}>
                    <BreakdownList items={stats.meetings.chatgptSignIns} emptyMessage="No sign-ins in this window." />
                  </Panel>
                  <Panel title="Call cards" blockedBy={blocked.callCards}>
                    <BreakdownList items={stats.meetings.callCards} emptyMessage="No call cards closed in this window." />
                  </Panel>
                  <div>
                    <Panel title="Meeting edits" blockedBy={blocked.meetingEdits}>
                      <BreakdownList items={stats.meetings.edits} emptyMessage="No edits in this window." />
                    </Panel>
                    <p className="mt-2 font-mono text-[11px] text-muted">
                      {blocked.meetingPlays
                        ? `Audio plays: ${notRecorded(blocked.meetingPlays).toLowerCase()}`
                        : `${formatCount(stats.meetings.plays)} audio plays`}
                    </p>
                  </div>
                </div>
              </Section>
            )}

            {stats.speechModels && (
              <Section eyebrow="Speech models" note="download events · completed download time p50 / p95">
                <div className="grid gap-8 md:grid-cols-3">
                  <div className="md:col-span-2">
                    <Panel title="Downloads" blockedBy={blocked.modelDownloads}>
                      {stats.speechModels.downloads.length === 0 ? (
                        <EmptyState message="No speech model downloads in this window." />
                      ) : (
                        <table className="w-full font-mono text-xs tabular-nums">
                          <thead>
                            <tr className="text-left text-muted">
                              <th className="pb-2 font-normal">Model</th>
                              <th className="pb-2 text-right font-normal">Started</th>
                              <th className="pb-2 text-right font-normal">Completed</th>
                              <th className="pb-2 text-right font-normal">Failed</th>
                              <th className="pb-2 text-right font-normal">Canceled</th>
                              <th className="pb-2 text-right font-normal">Time</th>
                            </tr>
                          </thead>
                          <tbody>
                            {stats.speechModels.downloads.map((d) => (
                              <tr key={d.model} className="border-t border-line">
                                <td className="max-w-[14rem] truncate py-1.5 text-ink" title={d.model}>{d.model}</td>
                                <td className="py-1.5 text-right text-ink">{formatCount(d.started)}</td>
                                <td className="py-1.5 text-right text-ink">{formatCount(d.completed)}</td>
                                <td className={d.failed > 0 ? "py-1.5 text-right text-accent" : "py-1.5 text-right text-muted"}>{formatCount(d.failed)}</td>
                                <td className="py-1.5 text-right text-muted">{formatCount(d.canceled)}</td>
                                <td className="py-1.5 text-right text-muted">{quantilePair(d.completedMs.p50, d.completedMs.p95)}</td>
                              </tr>
                            ))}
                          </tbody>
                        </table>
                      )}
                    </Panel>
                  </div>
                  <Panel title="Switched to" blockedBy={blocked.modelChoices}>
                    <BreakdownList items={stats.speechModels.choices} emptyMessage="No model changes in this window." />
                  </Panel>
                  <Panel title="Key up after pause decodes">
                    <BreakdownList items={stats.speechModels.pauseDecodes} emptyMessage="No dictations with pause decodes in this window." />
                  </Panel>
                </div>
              </Section>
            )}

            <Section
              eyebrow="Pipeline latency"
              note={
                blocked.modelLoad
                  // model_load and llm_generation share blob17 = model, so every dim that
                  // blocks one blocks the other — one flag, name both streams.
                  ? `model load & llm prefill ${notRecorded(blocked.modelLoad).toLowerCase()}`
                  : [
                      stats.llmCacheHitRatePct !== null ? `${formatPct(stats.llmCacheHitRatePct)} prompt-cache hits` : null,
                      stats.keepAliveEvictions > 0 ? `${formatCount(stats.keepAliveEvictions)} keep-alive evictions` : null,
                    ].filter(Boolean).join(" · ") || undefined
              }
            >
              <LatencyBars stages={stats.latency} />
            </Section>

            <Section eyebrow="Quality">
              <div className="grid gap-8 md:grid-cols-3">
                <div>
                  <h3 className="mb-2 text-sm text-ink">Magic Format fallbacks</h3>
                  <BreakdownList
                    items={stats.fallbackReasons}
                    emptyMessage="No fallbacks — every polish ran."
                  />
                </div>
                <div>
                  <h3 className="mb-2 text-sm text-ink">Edits after insertion</h3>
                  {blocked.edits ? (
                    <EmptyState message={notRecorded(blocked.edits)} />
                  ) : stats.editedSharePct === null ? (
                    <EmptyState message="No edited dictations in this window yet." />
                  ) : (
                    <>
                      <p className="font-mono text-2xl tabular-nums text-ink">{formatPct(stats.editedSharePct)}</p>
                      <p className="mt-1 font-mono text-[11px] text-muted">
                        of dictations were edited after insertion · median edit reshaped {formatPct(stats.editRateMedianPct)} of the text
                      </p>
                    </>
                  )}
                </div>
                <div>
                  <h3 className="mb-2 text-sm text-ink">Audio backend</h3>
                  {blocked.audio ? (
                    <EmptyState message={notRecorded(blocked.audio)} />
                  ) : (
                    <>
                      <BreakdownList items={stats.audioBackends} emptyMessage="No capture data in this window." />
                      {stats.audioBackends.length > 0 && (
                        <p className="mt-2 font-mono text-[11px] text-muted">
                          fell back to a lower rung on {formatPct(stats.audioFallbackRatePct, 1)} of captures
                        </p>
                      )}
                    </>
                  )}
                </div>
              </div>
            </Section>

            <Section eyebrow="Fleet" note="installs active in window">
              <div className="grid gap-8 sm:grid-cols-2 md:grid-cols-4">
                <div>
                  <h3 className="mb-2 text-sm text-ink">ASR model</h3>
                  <BreakdownList items={stats.asrModelBreakdown} />
                </div>
                {(
                  [
                    ["Chip", stats.chipBreakdown],
                    ["RAM (GB)", stats.ramBreakdown],
                    ["Country", stats.countryBreakdown],
                  ] as const
                ).map(([title, items]) => (
                  <div key={title}>
                    <h3 className="mb-2 text-sm text-ink">{title}</h3>
                    {blocked.installs
                      ? <EmptyState message={notRecorded(blocked.installs)} />
                      : <BreakdownList items={items} />}
                  </div>
                ))}
              </div>
            </Section>

            <Section eyebrow="Reliability">
              <div className="grid gap-8 md:grid-cols-2">
                <div>
                  <h3 className="mb-2 text-sm text-ink">Errors</h3>
                  {blocked.errors ? (
                    <EmptyState message={notRecorded(blocked.errors)} />
                  ) : (
                    <BreakdownList items={stats.errorsByType} emptyMessage="No errors in this window." />
                  )}
                </div>
                <div>
                  <h3 className="mb-2 text-sm text-ink">Dictation starts refused</h3>
                  {blocked.blockedReasons ? (
                    <EmptyState message={notRecorded(blocked.blockedReasons)} />
                  ) : (
                    <BreakdownList items={stats.dictationBlockedReasons ?? []} emptyMessage="No refused starts in this window." />
                  )}
                </div>
              </div>
            </Section>
          </>
        )}
      </main>
    </div>
  );
}
