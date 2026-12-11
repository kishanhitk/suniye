import { describe, expect, test } from "bun:test";
import {
  blockedDim, blockedDimD1, buildStats, safeLabel, safeNum, sanitizeFilters, sql, whereFiltersAE, whereFiltersD1,
  type AeRunner, type D1Runner,
} from "../src/worker/stats";
import type { Filters } from "../src/worker/types";

describe("sql builders", () => {
  test("time-series bucket on client event_ts (double1), never ingestion timestamp", () => {
    const q = sql.wordsPerDay("suniye_events", 1000);
    expect(q).toContain("toDateTime(double1"); // buckets on client event_ts
    expect(q).not.toContain("ingestion");
    expect(q).not.toContain("toUInt64"); // unsupported by the AE SQL API
    expect(q).toContain("SUM(double2 * _sample_interval)"); // sampling-correct
    expect(q).toContain("blob1 = 'dictation_completed'");
  });

  test("latency uses AE-supported quantileWeighted, not parametric quantile", () => {
    const q = sql.latency("ds", 0);
    expect(q).toContain("quantileWeighted(0.5, double5, _sample_interval)"); // level, value, weight
    expect(q).not.toContain("quantile(0.5)(");
  });

  test("LLM latency is scoped to polished dictations so non-polished zeros don't bias it", () => {
    const q = sql.llmLatency("ds", 0);
    expect(q).toContain("quantileWeighted(0.5, double7, _sample_interval)");
    expect(q).toContain("double16 = 1"); // was_llm_polished only
    expect(q).toContain("double7 > 0");
    // e2e/asr live in their own query and must not be filtered by polishing.
    expect(sql.latency("ds", 0)).not.toContain("double16");
  });

  test("each latency stage is filtered on its own column so missing stages don't bias it", () => {
    // e2e query is scoped to double5, never folding in double6/double7 zero rows.
    expect(sql.latency("ds", 0)).toContain("double5 > 0");
    expect(sql.latency("ds", 0)).not.toContain("double6");
    // ASR has its own double6 > 0 query.
    const q = sql.asrLatency("ds", 0);
    expect(q).toContain("quantileWeighted(0.5, double6, _sample_interval)");
    expect(q).toContain("double6 > 0");
  });

  test("model-load latency and evictions split on the load_ms discriminator", () => {
    expect(sql.modelLoadLatency("ds", 0)).toContain("double14 > 0"); // real loads only
    expect(sql.keepAliveEvictions("ds", 0)).toContain("double14 = 0"); // evictions carry load_ms 0
  });

  test("llm prefill latency and cache-hit rate read the llm_generation stream", () => {
    const prefill = sql.llmPrefillLatency("ds", 0);
    expect(prefill).toContain("blob1 = 'llm_generation'");
    expect(prefill).toContain("double14 > 0"); // prefill_ms rides the generic value_ms slot
    const hits = sql.llmCacheHitRate("ds", 0);
    expect(hits).toContain("blob1 = 'llm_generation'");
    expect(hits).toContain("SUM(double17 * _sample_interval) AS hits"); // cache_hit boolean slot
  });

  test("active installs uses COUNT(DISTINCT index1)", () => {
    expect(sql.activeInstallsPerDay("ds", 0)).toContain("COUNT(DISTINCT index1)");
  });

  test("breakdown sums the sample interval", () => {
    expect(sql.breakdown("ds", "blob5", "blob1 = 'dictation_completed'", 0)).toContain("SUM(_sample_interval)");
  });

  test("onboarding funnel counts distinct installs per step", () => {
    const q = sql.onboardingFunnel("ds", 0);
    expect(q).toContain("blob14 AS step");
    expect(q).toContain("COUNT(DISTINCT index1) AS installs");
    expect(q).toContain("blob1 = 'onboarding_step'");
    expect(q).toContain("GROUP BY step");
  });

  test("value_ms quantiles are scoped to one event and skip rows without a duration", () => {
    const q = sql.valueMsQuantiles("ds", "system_default_model", 0, " AND blob3 = '0.0.71'");
    expect(q).toContain("quantileWeighted(0.5, double14, _sample_interval) AS p50");
    expect(q).toContain("blob1 = 'system_default_model'");
    expect(q).toContain("double14 > 0");
    expect(q).toContain("AND blob3 = '0.0.71'");
  });

  test("permission asks group by kind and outcome, sampling-correct", () => {
    const q = sql.permissionAsks("ds", 0);
    expect(q).toContain("blob16 AS kind, blob15 AS outcome");
    expect(q).toContain("SUM(_sample_interval) AS value");
    expect(q).toContain("GROUP BY kind, outcome");
  });

  test("builders inject the filter fragment before GROUP BY", () => {
    const q = sql.wordsPerDay("ds", 1000, " AND blob16 = 'apple-m3-pro'");
    expect(q).toContain("double1 >= 1000 AND blob16 = 'apple-m3-pro' GROUP BY day");
  });
});

describe("filter sanitization", () => {
  test("safeLabel accepts SafeLabel-shaped values only", () => {
    expect(safeLabel("apple-m3-pro")).toBe("apple-m3-pro");
    expect(safeLabel("1.2.3")).toBe("1.2.3");
    expect(safeLabel("nemo_transducer")).toBe("nemo_transducer"); // snake_case is in the charset
    expect(safeLabel("x' OR '1'='1")).toBeNull();
    expect(safeLabel("a;DROP TABLE installs")).toBeNull();
    expect(safeLabel("two words")).toBeNull();
    expect(safeLabel("x".repeat(65))).toBeNull();
    expect(safeLabel(42)).toBeNull();
  });

  test("safeNum keeps fractional values and rejects non-finite", () => {
    expect(safeNum("36")).toBe(36);
    expect(safeNum("36.9")).toBe(36.9); // never truncate — a fractional option must still match its rows
    expect(safeNum("abc")).toBeNull();
    expect(safeNum("Infinity")).toBeNull();
  });
});

describe("whereFiltersAE (event-aware)", () => {
  test("tier-1 dims emit clauses on any event", () => {
    const w = whereFiltersAE({ version: ["0.0.51"], ram: ["36"] }, "dictation_completed");
    expect(w).toContain("AND blob3 = '0.0.51'");
    expect(w).toContain("AND double19 = 36");
  });

  test("injection payloads are dropped, not interpolated", () => {
    const w = whereFiltersAE({ chip: ["x' OR '1'='1"] } as Filters, "dictation_completed");
    expect(w).toBe("");
  });

  test("multiple values in a dim become an IN set (OR within the dim)", () => {
    expect(whereFiltersAE({ chip: ["apple-m1", "apple-m3-pro"] }, "dictation_completed"))
      .toBe(" AND blob16 IN ('apple-m1', 'apple-m3-pro')");
    // numeric IN is unquoted
    expect(whereFiltersAE({ ram: ["16", "36"] }, "dictation_completed"))
      .toBe(" AND double19 IN (16, 36)");
  });

  test("a set is sanitized element-wise: bad values drop, the dim survives on the rest", () => {
    // one poisoned element is dropped, collapsing to a single-value equality
    expect(whereFiltersAE({ chip: ["apple-m1", "x' OR 1=1"] }, "dictation_completed"))
      .toBe(" AND blob16 = 'apple-m1'");
    // every element invalid → the whole dim drops out (no clause at all)
    expect(whereFiltersAE({ chip: ["bad val!", "'; DROP TABLE installs"] }, "dictation_completed")).toBe("");
    // duplicates collapse
    expect(whereFiltersAE({ chip: ["apple-m1", "apple-m1"] }, "dictation_completed"))
      .toBe(" AND blob16 = 'apple-m1'");
  });

  test("device dims land on their aliased slots for dictation panels", () => {
    const w = whereFiltersAE({ chip: ["apple-m3-pro"], os: ["15.5"], mac_model: ["mac15-3"] }, "dictation_completed");
    expect(w).toContain("AND blob16 = 'apple-m3-pro'");
    expect(w).toContain("AND blob18 = '15.5'");
    expect(w).toContain("AND blob17 = 'mac15-3'");
  });

  test("a dim whose slot is occupied on the event yields an always-false guard", () => {
    // audio_backend_used: blob14 = backend, double18 = rung
    expect(whereFiltersAE({ arch: ["arm64"] }, "audio_backend_used")).toBe(" AND blob1 = ''");
    expect(whereFiltersAE({ cpu_cores: ["12"] }, "audio_backend_used")).toBe(" AND blob1 = ''");
    // model_load / llm_generation: blob17 = model
    expect(whereFiltersAE({ mac_model: ["mac15-3"] }, "model_load")).toBe(" AND blob1 = ''");
    expect(whereFiltersAE({ mac_model: ["mac15-3"] }, "llm_generation")).toBe(" AND blob1 = ''");
    // error: blob14 = type
    expect(whereFiltersAE({ arch: ["arm64"] }, "error")).toBe(" AND blob1 = ''");
  });

  test("dictation-scoped dims only apply to dictation_completed", () => {
    expect(whereFiltersAE({ asr_model: ["parakeet-v3"] }, "dictation_completed")).toBe(" AND blob5 = 'parakeet-v3'");
    expect(whereFiltersAE({ asr_model: ["parakeet-v3"] }, "error")).toBe(" AND blob1 = ''");
    expect(whereFiltersAE({ asr_model: ["parakeet-v3"] }, "*")).toBe(" AND blob1 = ''");
  });

  test("the speech model filter follows the model slot of each event that names it", () => {
    expect(whereFiltersAE({ asr_model: ["cohereTranscribe2"] }, "meeting_transcribed")).toBe(" AND blob5 = 'cohereTranscribe2'");
    expect(whereFiltersAE({ asr_model: ["cohereTranscribe2"] }, "model_download")).toBe(" AND blob17 = 'cohereTranscribe2'");
    expect(whereFiltersAE({ asr_model: ["cohereTranscribe2"] }, "model_changed")).toBe(" AND blob17 = 'cohereTranscribe2'");
    expect(whereFiltersAE({ asr_model: ["cohereTranscribe2"] }, "cli_request")).toBe(" AND blob1 = ''");
    expect(whereFiltersAE({ cleanup_model: ["gemma-3-4b"] }, "meeting_transcribed")).toBe(" AND blob1 = ''");
  });

  test("the event-unscoped query only accepts dedicated-slot dims", () => {
    // version lives on a dedicated slot → safe on the active-installs query.
    expect(whereFiltersAE({ version: ["0.0.51"] }, "*")).toBe(" AND blob3 = '0.0.51'");
    // chip/os/mac_model live on SHARED slots → they'd undercount distinct installs
    // on the unscoped query, so they block it instead.
    expect(whereFiltersAE({ chip: ["apple-m3-pro"] }, "*")).toBe(" AND blob1 = ''");
    expect(whereFiltersAE({ os: ["15.5"] }, "*")).toBe(" AND blob1 = ''");
    expect(whereFiltersAE({ mac_model: ["mac15-3"] }, "*")).toBe(" AND blob1 = ''");
  });
});

describe("sanitizeFilters (echoed appliedFilters)", () => {
  test("drops invalid elements, dedups, and stringifies", () => {
    expect(sanitizeFilters({ chip: ["apple-m1", "apple-m1", "bad value!"], ram: ["36"] }))
      .toEqual({ chip: ["apple-m1"], ram: ["36"] });
    // a dim with no surviving values disappears entirely
    expect(sanitizeFilters({ chip: ["!!"] })).toEqual({});
  });
});

describe("blocked-panel detection", () => {
  test("reports the first dim a panel's event cannot honor", () => {
    expect(blockedDim({ asr_model: ["parakeet-v3"] }, "app_launch")).toBe("asr_model");
    expect(blockedDim({ arch: ["arm64"] }, "error")).toBe("arch");
    expect(blockedDim({ mac_model: ["mac15-3"] }, "model_load")).toBe("mac_model");
    expect(blockedDim({ chip: ["apple-m3-pro"] }, "dictation_completed")).toBeNull();
    // Onboarding v1 events that put native fields on shared slots.
    expect(blockedDim({ chip: ["apple-m3-pro"] }, "permission_request")).toBe("chip");
    expect(blockedDim({ arch: ["arm64"] }, "system_default_model")).toBe("arch");
    expect(blockedDim({ arch: ["arm64"] }, "onboarding_window_closed")).toBe("arch");
    expect(blockedDim({ mac_model: ["mac15-3"] }, "system_default_model")).toBe("mac_model");
    expect(blockedDim({ chip: ["apple-m3-pro"] }, "onboarding_outcome")).toBeNull();
    expect(blockedDimD1({ asr_model: ["parakeet-v3"] })).toBe("asr_model");
    expect(blockedDimD1({ chip: ["apple-m3-pro"] })).toBeNull();
    // Invalid values are dropped before the check — they never block.
    expect(blockedDim({ asr_model: ["bad value!!"] }, "app_launch")).toBeNull();
  });
});

describe("whereFiltersD1", () => {
  test("interpolates sanitized values (no per-value binds → no 100-parameter ceiling)", () => {
    const { sql: w, binds } = whereFiltersD1({ chip: ["apple-m3-pro"], ram: ["36"] });
    expect(w).toBe(" AND chip = 'apple-m3-pro' AND ram_gb = 36"); // numeric unquoted
    expect(binds).toEqual([]);
  });

  test("a value set becomes an IN list", () => {
    expect(whereFiltersD1({ chip: ["apple-m1", "apple-m3-pro"] }).sql)
      .toBe(" AND chip IN ('apple-m1', 'apple-m3-pro')");
  });

  test("injection can't ride the interpolation — bad values are sanitized out first", () => {
    expect(whereFiltersD1({ chip: ["x' OR 1=1"] }).sql).toBe(""); // dropped, nothing interpolated
    expect(whereFiltersD1({ chip: ["apple-m1", "'; DROP TABLE installs"] }).sql).toBe(" AND chip = 'apple-m1'");
  });

  test("dims not in the install registry blank install cards honestly", () => {
    const { sql: w, binds } = whereFiltersD1({ asr_model: ["parakeet-v3"] });
    expect(w).toBe(" AND 1 = 0");
    expect(binds).toEqual([]);
  });
});

describe("buildStats", () => {
  const aeQueries: string[] = [];
  const ae: AeRunner = async (q) => {
    aeQueries.push(q);
    // Onboarding queries first: several share shapes with the generic matchers below.
    if (q.includes("blob14 AS step")) {
      return [{ step: "welcome", installs: 10 }, { step: "speak", installs: 8 }, { step: "type_anywhere", installs: 6 }, { step: "completed", installs: 5 }];
    }
    if (q.includes("blob16 AS kind")) return [{ kind: "microphone", outcome: "granted", value: 7 }, { kind: "accessibility", outcome: "overlay_dismissed", value: 2 }];
    if (q.includes("'system_default_model'") && q.includes("AS p50")) return [{ p50: 900, p95: 4000 }];
    if (q.includes("'onboarding_outcome'") && q.includes("AS p50")) return [{ p50: 70_000, p95: 240_000 }];
    if (q.includes("blob15 AS label") && q.includes("'system_default_model'")) return [{ label: "adopted", value: 6 }, { label: "unavailable", value: 2 }];
    if (q.includes("blob14 AS label") && q.includes("'system_default_model'")) return [{ label: "os_too_old", value: 2 }];
    if (q.includes("blob15 AS label") && q.includes("'onboarding_practice_result'")) return [{ label: "success", value: 9 }, { label: "empty_audio", value: 3 }];
    if (q.includes("blob15 AS label") && q.includes("'onboarding_outcome'")) return [{ label: "finish_button", value: 4 }, { label: "window_closed", value: 1 }];
    if (q.includes("blob14 AS label") && q.includes("'onboarding_window_closed'")) return [{ label: "speak", value: 2 }];
    if (q.includes("blob14 AS label") && q.includes("'dictation_blocked'")) return [{ label: "wrong_phase", value: 5 }, { label: "released_during_prompt", value: 1 }];
    if (q.includes("blob13 AS label")) return [{ label: "hotkey", value: 40 }, { label: "hotkey_lock", value: 8 }, { label: "manual", value: 2 }];
    if (q.includes("'dictation_cancelled'")) return [{ value: 4 }];
    if (q.includes("blob15 AS label") && q.includes("'audio_backend_used'")) return [{ label: "bluetooth_default", value: 6 }, { label: "lid_closed", value: 2 }];
    if (q.includes("blob15 AS label") && q.includes("'dictation_empty'")) return [{ label: "no_speech", value: 5 }, { label: "empty_transcript", value: 1 }];
    if (q.includes("blob16 AS label") && q.includes("'update_action'")) return [{ label: "restart_to_update", value: 3 }];
    if (q.includes("blob15 AS label") && q.includes("'raw_transcript'")) return [{ label: "opened", value: 7 }, { label: "copied", value: 2 }];
    if (q.includes("blob15 AS label") && q.includes("'app_launch'")) return [{ label: "available", value: 9 }, { label: "globe_shows_emoji", value: 3 }];
    if (q.includes("SUM(double2")) return [{ day: "2026-07-06 00:00:00", value: 100 }, { day: "2026-07-07 00:00:00", value: 150 }];
    if (q.includes("COUNT(DISTINCT index1)")) return [{ day: "2026-07-06 00:00:00", value: 5 }];
    // Breakdowns AND facet option lists both select "<slot> AS label" (facets add
    // LIMIT 100). These stay ahead of the broad dictation_completed aggregate
    // matcher below, which would otherwise swallow every facet query.
    if (q.includes("blob5 AS label")) return [{ label: "parakeet-v3", value: 42 }];
    if (q.includes("blob7 AS label")) return [{ label: "english", value: 42 }];
    if (q.includes("blob9 AS label")) return [{ label: "gemma-3-4b", value: 30 }];
    if (q.includes("blob11 AS label")) return [{ label: "editor", value: 12 }];
    if (q.includes("blob10 AS label")) return [{ label: "timeout", value: 2 }];
    if (q.includes("blob14 AS label") && q.includes("'audio_backend_used'")) return [{ label: "core_audio", value: 40 }];
    if (q.includes("blob14 AS label") && q.includes("'error'")) return [{ label: "transcription", value: 3 }];
    if (q.includes("blob14 AS label")) return [{ label: "arm64", value: 60 }]; // arch facet (dictation_completed)
    if (q.includes("blob3 AS label")) return [{ label: "0.0.51", value: 50 }];
    if (q.includes("blob4 AS label")) return [{ label: "stable", value: 50 }];
    if (q.includes("blob16 AS label")) return [{ label: "apple-m3-pro", value: 8 }, { label: "apple-m5", value: 2 }];
    if (q.includes("blob17 AS label")) return [{ label: "mac15-3", value: 7 }];
    if (q.includes("blob18 AS label")) return [{ label: "15.5", value: 30 }];
    if (q.includes("blob19 AS label")) return [{ label: "US", value: 9 }];
    if (q.includes("double18 AS label")) return [{ label: 12, value: 4 }];
    if (q.includes("double19 AS label")) return [{ label: 36, value: 5 }];
    if (q.includes("AS polished")) return [{ polished: 30, total: 50 }];
    if (q.includes("AS fell_back")) return [{ fell_back: 2, total: 40 }];
    if (q.includes("AS median")) return [{ median: 10 }];
    if (q.includes("llm_p50")) return [{ llm_p50: 100, llm_p95: 250 }]; // separate polished-only query
    if (q.includes("asr_p50")) return [{ asr_p50: 150, asr_p95: 300 }]; // separate double6>0 query
    if (q.includes("e2e_p50")) return [{ e2e_p50: 200, e2e_p95: 500 }];
    if (q.includes("'llm_generation'") && q.includes("AS p50")) return [{ p50: 95, p95: 1700 }]; // prefill, before the model_load matcher
    if (q.includes("AS hits")) return [{ hits: 45, total: 50 }];
    if (q.includes("double14, _sample_interval) AS p50")) return [{ p50: 800, p95: 1900 }];
    if (q.includes("double14 = 0")) return [{ value: 3 }];
    if (q.includes("'app_launch'")) return [{ value: 20 }];
    if (q.includes("'session_end'")) return [{ value: 16 }];
    if (q.includes("'dictation_completed'") && q.includes("SUM(_sample_interval) AS value")) return [{ value: 50 }];
    if (q.includes("'dictation_edited'") && q.includes("double20 > 0") && q.includes("SUM(_sample_interval) AS value")) return [{ value: 10 }]; // edited
    if (q.includes("'dictation_edited'") && q.includes("SUM(_sample_interval) AS value")) return [{ value: 40 }]; // finalized total
    return [];
  };

  const d1Binds: unknown[][] = [];
  const d1Queries: string[] = [];
  const d1: D1Runner = async (q, binds) => {
    d1Binds.push(binds);
    d1Queries.push(q);
    if (q.includes("COUNT(*) AS n")) return [{ n: 12 }];
    if (q.includes("first_seen AS day")) return [{ day: "2026-07-01", value: 2 }];
    if (q.includes("chip AS label")) return [{ label: "apple-m3-pro", value: 8 }];
    if (q.includes("ram_gb AS label")) return [{ label: 36, value: 5 }];
    if (q.includes("country AS label")) return [{ label: "US", value: 9 }];
    return [];
  };

  test("assembles the full response", async () => {
    const stats = await buildStats(ae, d1, { rangeDays: 30, nowMs: 1_700_000_000_000 });

    expect(stats.rangeDays).toBe(30);
    expect(stats.totalInstalls).toBe(12);
    expect(stats.wordsPerDay).toHaveLength(2);
    expect(stats.wordsPerDay[0].value).toBe(100);
    expect(stats.wordsPerDay[0].day).toMatch(/^\d{4}-\d{2}-\d{2}$/);
    expect(stats.asrModelBreakdown[0].label).toBe("parakeet-v3");
    expect(stats.chipBreakdown[0].label).toBe("apple-m3-pro");
    expect(stats.magicFormatAdoptionPct).toBe(60);
    expect(stats.crashFreeRatePct).toBeCloseTo(80, 5); // 16 clean / 20 launches
    expect(stats.latency.find((l) => l.stage === "end_to_end")?.p50).toBe(200);
    expect(stats.latency.find((l) => l.stage === "magic_format")?.p50).toBe(100);
    expect(stats.latency.find((l) => l.stage === "model_load")?.p50).toBe(800);
    expect(stats.latency.find((l) => l.stage === "llm_prefill")?.p50).toBe(95);
    expect(stats.llmCacheHitRatePct).toBeCloseTo(90, 5); // 45 hits / 50 generations
    expect(stats.errorsByType[0].label).toBe("transcription");
    // Magic Format fallbacks only count dictations that actually fell back —
    // empty cleanup_fallback_reason (successful/off/pre-v0.0.51) must be excluded,
    // else it collapses into a meaningless "unknown" bucket.
    expect(aeQueries.find((q) => q.includes("blob10 AS label"))).toContain("blob10 != ''");
    // New signals
    expect(stats.audioBackends[0].label).toBe("core_audio");
    expect(stats.audioFallbackRatePct).toBeCloseTo(5, 5); // 2/40
    expect(stats.editRateMedianPct).toBe(10);
    expect(stats.editedSharePct).toBeCloseTo(25, 5); // 10 edited / 40 finalized — bounded, from one stream
    expect(stats.keepAliveEvictions).toBe(3);
    expect(stats.segmentEventCount).toBe(50);
    // Options carry a live facet count and are ordered by it; numeric dims keep numbers.
    expect(stats.filterOptions.chip).toEqual([{ value: "apple-m3-pro", count: 8 }, { value: "apple-m5", count: 2 }]);
    expect(stats.filterOptions.asr_model).toEqual([{ value: "parakeet-v3", count: 42 }]);
    expect(stats.filterOptions.ram).toEqual([{ value: 36, count: 5 }]);
    expect(stats.filterOptions.version).toEqual([{ value: "0.0.51", count: 50 }]);
    // Onboarding: funnel in screen order with % of Welcome; a step nobody reached reads 0.
    expect(stats.onboarding.funnel.map((s) => s.step)).toEqual(["welcome", "speak", "type_anywhere", "more", "completed"]);
    expect(stats.onboarding.funnel.map((s) => s.installs)).toEqual([10, 8, 6, 0, 5]);
    expect(stats.onboarding.funnel[1].pctOfWelcome).toBeCloseTo(80, 5);
    expect(stats.onboarding.funnel[3].pctOfWelcome).toBe(0);
    expect(stats.onboarding.systemModelAdoptionPct).toBeCloseTo(75, 5); // 6 adopted / 8 checked
    expect(stats.onboarding.systemModelReasons).toEqual([{ label: "os_too_old", value: 2 }]);
    expect(stats.onboarding.systemModelCheckMs).toEqual({ stage: "system_default_model", p50: 900, p95: 4000 });
    expect(stats.onboarding.practiceOutcomes[0]).toEqual({ label: "success", value: 9 });
    expect(stats.onboarding.durationMs.p50).toBe(70_000);
    expect(stats.onboarding.endedBy).toEqual([{ label: "finish_button", value: 4 }, { label: "window_closed", value: 1 }]);
    expect(stats.onboarding.windowClosedAt).toEqual([{ label: "speak", value: 2 }]);
    expect(stats.onboarding.permissionAsks[0]).toEqual({ label: "microphone · granted", value: 7 });
    expect(stats.featureUse.dictationSources[1]).toEqual({ label: "hotkey_lock", value: 8 });
    expect(stats.featureUse.escCancels).toBe(4);
    expect(stats.featureUse.micStandIns).toEqual([{ label: "bluetooth_default", value: 6 }, { label: "lid_closed", value: 2 }]);
    expect(stats.featureUse.emptyDictationReasons[0]).toEqual({ label: "no_speech", value: 5 });
    expect(stats.featureUse.updateActions).toEqual([{ label: "restart_to_update", value: 3 }]);
    expect(stats.featureUse.rawTranscriptActions).toEqual([{ label: "opened", value: 7 }, { label: "copied", value: 2 }]);
    expect(stats.featureUse.doubleTapAvailability).toEqual([{ label: "available", value: 9 }, { label: "globe_shows_emoji", value: 3 }]);
    // Rows without the field (older app versions, the chosen microphone) stay out of the lists.
    expect(aeQueries.find((q) => q.includes("blob15 AS label") && q.includes("'dictation_empty'"))).toContain("blob15 != ''");
    expect(aeQueries.find((q) => q.includes("blob15 AS label") && q.includes("'audio_backend_used'"))).toContain("blob15 != ''");
    // A state of the install is counted in installs, not in launches.
    expect(aeQueries.find((q) => q.includes("blob15 AS label") && q.includes("'app_launch'"))).toContain("COUNT(DISTINCT index1)");
    expect(stats.dictationBlockedReasons[1]).toEqual({ label: "released_during_prompt", value: 1 });
    // Reasons exclude adopted rows (where blob14 falls back to the device arch);
    // ended_by excludes pre-v1 outcome rows with an empty blob15.
    expect(aeQueries.find((q) => q.includes("blob14 AS label") && q.includes("'system_default_model'"))).toContain("blob15 != 'adopted'");
    expect(aeQueries.find((q) => q.includes("blob15 AS label") && q.includes("'onboarding_outcome'"))).toContain("blob15 != ''");
  });

  test("threads sanitized filters into AE queries and D1 install queries, and echoes them", async () => {
    aeQueries.length = 0;
    d1Binds.length = 0;
    d1Queries.length = 0;
    const stats = await buildStats(ae, d1, {
      rangeDays: 30, nowMs: 1_700_000_000_000,
      filters: { chip: ["apple-m3-pro"], version: ["0.0.51"], asr_model: ["bad value!!"] },
    });

    expect(stats.appliedFilters).toEqual({ chip: ["apple-m3-pro"], version: ["0.0.51"] }); // invalid dropped
    // chip is on a shared slot → it blocks only the event-unscoped active-installs
    // query; every other panel (incl. dictation) applies it.
    // permission_request and update_action put `kind` on blob16, so chip can't
    // filter those panels either.
    expect(stats.blocked).toEqual({
      activeInstalls: "chip", permissions: "chip", updateActions: "chip",
      commandLine: "chip", meetingSummarized: "chip", callCards: "chip", meetingEdits: "chip",
      modelDownloads: "chip", modelChoices: "chip",
    });
    const words = aeQueries.find((q) => q.includes("SUM(double2"))!;
    expect(words).toContain("AND blob16 = 'apple-m3-pro'");
    expect(words).toContain("AND blob3 = '0.0.51'");
    expect(words).not.toContain("bad value");
    // model_load queries keep chip (blob16 free there) but the fragment differs per event
    const evict = aeQueries.find((q) => q.includes("double14 = 0"))!;
    expect(evict).toContain("AND blob16 = 'apple-m3-pro'");
    // D1 install queries carry the (sanitized) filter as interpolated SQL, and the
    // value is never a bind — so a large multi-select can't hit D1's parameter cap.
    expect(d1Queries.some((q) => q.includes("chip = 'apple-m3-pro'") && q.includes("app_version = '0.0.51'"))).toBe(true);
    expect(d1Binds.every((b) => !b.includes("apple-m3-pro"))).toBe(true);
  });

  test("dictation-only filters mark every non-dictation panel as blocked", async () => {
    const stats = await buildStats(ae, d1, {
      rangeDays: 30, nowMs: 1_700_000_000_000, filters: { asr_model: ["parakeet-v3"] },
    });
    // A blocked query returns zero rows; the response must say WHY so the FE
    // never renders a fake "100% crash-free" or "0 installs".
    expect(stats.blocked.crash).toBe("asr_model");
    expect(stats.blocked.edits).toBe("asr_model");
    expect(stats.blocked.installs).toBe("asr_model");
    expect(stats.blocked.activeInstalls).toBe("asr_model");
    expect(stats.blocked.audio).toBe("asr_model");
    expect(stats.blocked.errors).toBe("asr_model");
    expect(stats.blocked.modelLoad).toBe("asr_model");
    expect(stats.blocked.onboardingFunnel).toBe("asr_model");
    expect(stats.blocked.systemModel).toBe("asr_model");
    expect(stats.blocked.practice).toBe("asr_model");
    expect(stats.blocked.onboardingOutcome).toBe("asr_model");
    expect(stats.blocked.windowClosed).toBe("asr_model");
    expect(stats.blocked.permissions).toBe("asr_model");
    expect(stats.blocked.escCancels).toBe("asr_model");
    expect(stats.blocked.emptyDictations).toBe("asr_model");
    expect(stats.blocked.updateActions).toBe("asr_model");
    expect(stats.blocked.rawTranscript).toBe("asr_model");
    expect(stats.blocked.launchSettings).toBe("asr_model");
    expect(stats.blocked.blockedReasons).toBe("asr_model");
    // Dictation panels themselves stay live.
    expect(stats.segmentEventCount).toBe(50);
  });

  test("facet counts are contextual but exclude their own dimension", async () => {
    aeQueries.length = 0;
    await buildStats(ae, d1, {
      rangeDays: 30, nowMs: 1_700_000_000_000, filters: { asr_model: ["parakeet-v3"] },
    });
    // A dim's own option list must not be constrained by its own selection (else
    // it would collapse to just the picked value). The asr_model facet — the
    // LIMIT-100 blob5 query — therefore omits the asr_model filter…
    const asrFacet = aeQueries.find((q) => q.includes("blob5 AS label") && q.includes("LIMIT 100"))!;
    expect(asrFacet).not.toContain("blob5 = 'parakeet-v3'");
    // …while every OTHER dim's facet reflects it, so the counts track the slice.
    const chipFacet = aeQueries.find((q) => q.includes("blob16 AS label") && q.includes("LIMIT 100"))!;
    expect(chipFacet).toContain("blob5 = 'parakeet-v3'");
  });

  test("assembles the command line, meetings and speech model sections", async () => {
    const queries: string[] = [];
    const meetingAe: AeRunner = async (q) => {
      queries.push(q);
      if (q.includes("'cli_request'") && q.includes("AS first")) return [{ first: "meetings.show", second: "not_found", value: 2 }];
      if (q.includes("'cli_request'") && q.includes("COUNT(DISTINCT index1) AS installs")) return [{ installs: 3 }];
      if (q.includes("'cli_request'") && q.includes("blob16 AS label")) return [{ label: "meetings.list", value: 9 }, { label: "meetings.show", value: 5 }];
      if (q.includes("'cli_request'") && q.includes("blob15 AS label")) return [{ label: "ok", value: 12 }, { label: "not_found", value: 2 }];
      if (q.includes("'cli_request'")) return [{ value: 14 }];
      if (q.includes("'meeting_transcribed'") && q.includes("AS p50")) {
        return [{ label: "cohereTranscribe2", p50: 21_000, p95: 64_000, value: 6 }, { label: "parakeetV3", p50: 9_000, p95: 30_000, value: 4 }];
      }
      if (q.includes("'meeting_ended'") && q.includes("AS p50")) return [{ p50: 1_800_000, p95: 3_600_000 }];
      if (q.includes("'meeting_summarized'") && q.includes("blob15 = 'failed'")) return [{ first: "chatgpt", second: "plan_limit", value: 1 }];
      if (q.includes("'meeting_summarized'") && q.includes("AS first")) return [{ first: "local_model", second: "done", value: 5 }];
      if (q.includes("'meeting_played'")) return [{ value: 7 }];
      if (q.includes("'dictation_completed'") && q.includes("blob15 != ''")) return [{ label: "reused", value: 8 }, { label: "decoded", value: 2 }];
      if (q.includes("'model_download'") && q.includes("AS p50")) return [{ label: "cohereTranscribe2", p50: 90_000, p95: 240_000, value: 3 }];
      if (q.includes("'model_download'") && q.includes("AS first")) {
        return [
          { first: "cohereTranscribe2", second: "started", value: 5 },
          { first: "cohereTranscribe2", second: "completed", value: 3 },
          { first: "cohereTranscribe2", second: "failed", value: 2 },
          { first: "cohereTranscribe2Nano", second: "started", value: 1 },
        ];
      }
      return [];
    };
    const stats = await buildStats(meetingAe, async () => [], { rangeDays: 30, nowMs: 1_700_000_000_000 });

    expect(stats.commandLine).toEqual({
      requests: 14,
      installs: 3,
      methods: [{ label: "meetings.list", value: 9 }, { label: "meetings.show", value: 5 }],
      results: [{ label: "ok", value: 12 }, { label: "not_found", value: 2 }],
      failures: [{ label: "meetings.show · not_found", value: 2 }],
    });
    expect(queries.find((q) => q.includes("'cli_request'") && q.includes("AS first"))).toContain("blob15 != 'ok'");

    expect(stats.meetings.transcriptMsByModel[0]).toEqual({ label: "cohereTranscribe2", p50: 21_000, p95: 64_000, count: 6 });
    // Stop to final transcript counts finished transcripts only.
    expect(queries.find((q) => q.includes("'meeting_transcribed'") && q.includes("AS p50"))).toContain("blob15 = 'done'");
    expect(stats.meetings.recordedMs).toEqual({ stage: "meeting_recorded", p50: 1_800_000, p95: 3_600_000 });
    expect(stats.meetings.summaries).toEqual([{ label: "local_model · done", value: 5 }]);
    expect(stats.meetings.summaryFailures).toEqual([{ label: "chatgpt · plan_limit", value: 1 }]);
    expect(stats.meetings.plays).toBe(7);

    // One row per speech model; cleanup model downloads stay out.
    expect(stats.speechModels.downloads).toEqual([
      { model: "cohereTranscribe2", started: 5, completed: 3, failed: 2, canceled: 0, completedMs: { stage: "cohereTranscribe2", p50: 90_000, p95: 240_000 } },
      { model: "cohereTranscribe2Nano", started: 1, completed: 0, failed: 0, canceled: 0, completedMs: { stage: "cohereTranscribe2Nano", p50: 0, p95: 0 } },
    ]);
    expect(queries.filter((q) => q.includes("'model_download'")).every((q) => q.includes("blob16 = 'asr'"))).toBe(true);
    expect(stats.speechModels.pauseDecodes).toEqual([{ label: "reused", value: 8 }, { label: "decoded", value: 2 }]);
  });

  test("assembles the live transcript panel from live recordings only", async () => {
    const queries: string[] = [];
    const liveAe: AeRunner = async (q) => {
      queries.push(q);
      if (!q.includes("'meeting_live_transcript'")) return [];
      if (q.includes("blob15 AS label")) return [{ label: "live", value: 8 }, { label: "failed", value: 2 }];
      if (q.includes("AS interrupts")) return [{ total: 8, viewed: 6, interrupts: 5 }];
      if (q.includes("double15 > 0")) return [{ value: 7 }];
      if (q.includes("double18 > 0")) return [{ value: 2 }];
      return [];
    };
    const stats = await buildStats(liveAe, async () => [], { rangeDays: 30, nowMs: 1_700_000_000_000 });

    expect(stats.meetings.liveTranscript).toEqual({
      outcomes: [{ label: "live", value: 8 }, { label: "failed", value: 2 }],
      live: 8,
      withLinesPct: 87.5,
      viewedPct: 75,
      interruptedPct: 25,
      interrupts: 5,
    });
    // The shares count live recordings only: a failed one never shows a line.
    const shares = queries.filter((q) => q.includes("'meeting_live_transcript'") && !q.includes("blob15 AS label"));
    expect(shares).toHaveLength(3);
    expect(shares.every((q) => q.includes("blob15 = 'live'"))).toBe(true);
  });

  test("a failed live transcript count gives an unknown share, not 0%", async () => {
    const failing: AeRunner = async (q) => {
      if (!q.includes("'meeting_live_transcript'")) return [];
      if (q.includes("AS interrupts")) return [{ total: 8, viewed: 6, interrupts: 0 }];
      if (q.includes("double15 > 0")) throw new Error("boom: bad AE query");
      if (q.includes("double18 > 0")) return [{ value: 0 }];
      return [];
    };
    const stats = await buildStats(failing, async () => [], { rangeDays: 30, nowMs: 1_700_000_000_000 });
    expect(stats.meetings.liveTranscript.withLinesPct).toBeNull();
    expect(stats.meetings.liveTranscript.interruptedPct).toBe(0);
  });

  test("the live transcript panel keeps the speech model filter and blocks the cpu cores filter", async () => {
    const queries: string[] = [];
    const byModel = await buildStats(async (q) => { queries.push(q); return []; }, async () => [], {
      rangeDays: 30, nowMs: 1_700_000_000_000, filters: { asr_model: ["parakeetV3"] },
    });
    expect(byModel.blocked.meetingLiveTranscript).toBeUndefined();
    expect(queries.find((q) => q.includes("'meeting_live_transcript'"))).toContain("blob5 = 'parakeetV3'");

    // double18 holds `interrupts` on this event, not the device cpu_cores.
    const byCores = await buildStats(async () => [], async () => [], {
      rangeDays: 30, nowMs: 1_700_000_000_000, filters: { cpu_cores: ["12"] },
    });
    expect(byCores.blocked.meetingLiveTranscript).toBe("cpu_cores");
  });

  test("the speech model filter keeps the meeting and download panels, and blocks the command line panel", async () => {
    const queries: string[] = [];
    const stats = await buildStats(async (q) => { queries.push(q); return []; }, async () => [], {
      rangeDays: 30, nowMs: 1_700_000_000_000, filters: { asr_model: ["parakeetV3"] },
    });
    expect(stats.blocked.meetingTranscribed).toBeUndefined();
    expect(stats.blocked.modelDownloads).toBeUndefined();
    expect(stats.blocked.modelChoices).toBeUndefined();
    expect(stats.blocked.commandLine).toBe("asr_model");
    expect(stats.blocked.meetingSummarized).toBe("asr_model");
    expect(queries.find((q) => q.includes("'model_download'") && q.includes("AS first"))).toContain("blob17 = 'parakeetV3'");
  });

  test("handles empty data without dividing by zero", async () => {
    const empty: AeRunner = async () => [];
    const emptyD1: D1Runner = async () => [];
    const stats = await buildStats(empty, emptyD1, { rangeDays: 7, nowMs: 1_700_000_000_000 });
    expect(stats.magicFormatAdoptionPct).toBeNull(); // no dictations → "—", not "0%"
    expect(stats.crashFreeRatePct).toBeNull(); // no sessions → "—", not fake "100% crash-free"
    expect(stats.totalInstalls).toBe(0);
    expect(stats.audioFallbackRatePct).toBe(0);
    expect(stats.editedSharePct).toBeNull(); // no edit sessions → "—", not "0%"
    expect(stats.llmCacheHitRatePct).toBeNull(); // no local generations → "—", not "0%"
    expect(stats.onboarding.systemModelAdoptionPct).toBeNull(); // no checks → "—", not "0%"
    expect(stats.onboarding.funnel.every((s) => s.installs === 0 && s.pctOfWelcome === null)).toBe(true);
    expect(stats.onboarding.durationMs).toEqual({ stage: "onboarding", p50: 0, p95: 0 });
    // No live recording → "—" shares, not "0%".
    expect(stats.meetings.liveTranscript).toEqual({
      outcomes: [], live: 0, withLinesPct: null, viewedPct: null, interruptedPct: null, interrupts: 0,
    });
  });
});
