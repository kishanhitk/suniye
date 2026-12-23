import { describe, expect, test } from "bun:test";
import { handleIngestRequest, ingestConfigFromEnv } from "../src/ingest";
import { buildDataPoint } from "../src/eventSchema";
import type { AnalyticsEngineDataset, IngestEnv, RateLimitStore, WireBatch, WireEvent } from "../src/types";
import type { DataPoint } from "../src/eventSchema";

function mockEvents(): { binding: AnalyticsEngineDataset; points: DataPoint[] } {
  const points: DataPoint[] = [];
  return {
    binding: { writeDataPoint: (p) => points.push(p as DataPoint) },
    points,
  };
}

function mockDB() {
  const calls: Array<{ query: string; binds: unknown[] }> = [];
  const db = {
    prepare(query: string) {
      const stmt = {
        binds: [] as unknown[],
        bind(...values: unknown[]) { this.binds = values; return this; },
        async run() { calls.push({ query, binds: this.binds }); return {}; },
      };
      return stmt;
    },
  };
  return { db, calls };
}

class MemoryStore implements RateLimitStore {
  m = new Map<string, string>();
  async get(k: string) { return this.m.get(k) ?? null; }
  async put(k: string, v: string) { this.m.set(k, v); }
}

function event(name: string, props: Record<string, string | number | boolean> = {}): WireEvent {
  return { event_id: "e-" + name, event_ts: 1_700_000_000_000, session_id: "s1", name, props };
}

function batch(events: WireEvent[], overrides: Partial<WireBatch> = {}): WireBatch {
  return {
    schema_version: 1, install_id: "install-1", app_version: "0.0.8",
    build: "8", channel: "stable", is_debug: false, sent_at: 1_700_000_000_000,
    events, ...overrides,
  };
}

function request(body: unknown, headers: Record<string, string> = {}): Request {
  return new Request("https://ingest.example/api/v1/events", {
    method: "POST",
    headers: { "Content-Type": "application/json", "CF-IPCountry": "US", ...headers },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

const noRateLimit = { rateLimit: false as const };

describe("handleIngestRequest", () => {
  test("rejects non-POST", async () => {
    const res = await handleIngestRequest(new Request("https://x/api/v1/events"), {}, noRateLimit);
    expect(res.status).toBe(405);
  });

  test("rejects non-JSON content type", async () => {
    const res = await handleIngestRequest(request(batch([event("app_launch")]), { "Content-Type": "text/plain" }), {}, noRateLimit);
    expect(res.status).toBe(415);
  });

  test("rejects invalid JSON", async () => {
    const res = await handleIngestRequest(request("{not json"), {}, noRateLimit);
    expect(res.status).toBe(400);
  });

  test("rejects wrong schema version", async () => {
    const res = await handleIngestRequest(request(batch([event("x")], { schema_version: 2 })), {}, noRateLimit);
    expect(res.status).toBe(400);
  });

  test("rejects missing install_id", async () => {
    const res = await handleIngestRequest(request(batch([event("x")], { install_id: "" })), {}, noRateLimit);
    expect(res.status).toBe(400);
  });

  test("rejects non-scalar prop values", async () => {
    const bad = batch([{ ...event("x"), props: { nested: { a: 1 } as unknown as string } }]);
    const res = await handleIngestRequest(request(bad), {}, noRateLimit);
    expect(res.status).toBe(400);
  });

  test("rejects props objects with too many keys", async () => {
    const many: Record<string, number> = {};
    for (let i = 0; i < 41; i++) many["k" + i] = i;
    const res = await handleIngestRequest(request(batch([{ ...event("x"), props: many }])), {}, noRateLimit);
    expect(res.status).toBe(400);
  });

  test("rejects props whose JSON backstop would blow the AE blob budget", async () => {
    const big = { blob: "x".repeat(500), blob2: "y".repeat(500), blob3: "z".repeat(500), blob4: "w".repeat(500), blob5: "q".repeat(500), blob6: "r".repeat(500), blob7: "s".repeat(500) };
    const res = await handleIngestRequest(request(batch([{ ...event("x"), props: big }])), {}, noRateLimit);
    expect(res.status).toBe(400);
  });

  test("writes one data point per event", async () => {
    const events = mockEvents();
    const env: IngestEnv = { EVENTS: events.binding };
    const res = await handleIngestRequest(
      request(batch([event("dictation_completed", { word_count: 42 }), event("dictation_empty")])),
      env, noRateLimit
    );
    expect(res.status).toBe(200);
    expect(events.points.length).toBe(2);
    expect(events.points[0].indexes).toEqual(["install-1"]);
    expect(events.points[0].blobs[0]).toBe("dictation_completed");
    expect(events.points[0].blobs[18]).toBe("US"); // server-derived country
  });

  test("is_debug batch is accepted but dropped", async () => {
    const events = mockEvents();
    const res = await handleIngestRequest(request(batch([event("x")], { is_debug: true })), { EVENTS: events.binding }, noRateLimit);
    expect(res.status).toBe(200);
    expect(events.points.length).toBe(0);
  });

  test("app_launch upserts install with device fields", async () => {
    const events = mockEvents();
    const { db, calls } = mockDB();
    const env: IngestEnv = { EVENTS: events.binding, INSTALLS_DB: db };
    await handleIngestRequest(
      request(batch([event("app_launch", { os_version: "15.5", mac_model: "mac15-3", chip: "apple-m3-pro", ram_gb: 36, cpu_cores: 12 })])),
      env, noRateLimit
    );
    expect(calls.length).toBe(1);
    expect(calls[0].query).toContain("INSERT INTO installs");
    expect(calls[0].binds).toContain("install-1");
    expect(calls[0].binds).toContain("apple-m3-pro");
    expect(calls[0].binds).toContain(36);
  });

  test("non-app_launch does not upsert", async () => {
    const events = mockEvents();
    const { db, calls } = mockDB();
    await handleIngestRequest(request(batch([event("dictation_completed")])), { EVENTS: events.binding, INSTALLS_DB: db }, noRateLimit);
    expect(calls.length).toBe(0);
  });

  test("kill switch: disabled config drops and tells client to stop", async () => {
    const events = mockEvents();
    const res = await handleIngestRequest(request(batch([event("x")])), { EVENTS: events.binding }, { ...noRateLimit, disabled: true });
    expect(res.status).toBe(200);
    expect(await res.json()).toMatchObject({ disabled: true });
    expect(events.points.length).toBe(0);
  });

  test("returns sample_rate directive", async () => {
    const events = mockEvents();
    const res = await handleIngestRequest(request(batch([event("x")])), { EVENTS: events.binding }, { ...noRateLimit, sampleRate: 0.5 });
    expect(await res.json()).toMatchObject({ sample_rate: 0.5 });
  });

  test("503 when storage binding missing", async () => {
    const res = await handleIngestRequest(request(batch([event("x")])), {}, noRateLimit);
    expect(res.status).toBe(503);
  });

  test("rate limit enforced", async () => {
    const store = new MemoryStore();
    const cfg = { rateLimit: { store, maxRequests: 1, windowSeconds: 600 } };
    const env: IngestEnv = { EVENTS: mockEvents().binding };
    const first = await handleIngestRequest(request(batch([event("x")]), { "CF-Connecting-IP": "1.2.3.4" }), env, cfg);
    expect(first.status).toBe(200);
    const second = await handleIngestRequest(request(batch([event("x")]), { "CF-Connecting-IP": "1.2.3.4" }), env, cfg);
    expect(second.status).toBe(429);
  });
});

describe("buildDataPoint slot registry", () => {
  // A representative device block (as it rides the batch envelope).
  const device = { chip: "apple-m3-pro", mac_model: "mac15-3", os_version: "15.5", arch: "arm64", ram_gb: 36, cpu_cores: 12 };
  const b = (overrides: Partial<WireBatch> = {}) => batch([], overrides);

  test("maps core fields to fixed slots", () => {
    const ev = event("dictation_completed", {
      word_count: 42, char_count: 213, audio_duration_ms: 4200,
      asr_model: "parakeet-v3", language: "en", was_llm_polished: true,
      target_category: "editor", lat_end_to_end: 512,
    });
    const dp = buildDataPoint(ev, b(), "DE");
    expect(dp.indexes).toEqual(["install-1"]);
    expect(dp.blobs[0]).toBe("dictation_completed"); // blob1
    expect(dp.blobs[4]).toBe("parakeet-v3");          // blob5 asr_model
    expect(dp.blobs[10]).toBe("editor");              // blob11 target_category
    expect(dp.blobs[18]).toBe("DE");                  // blob19 country
    expect(dp.doubles[0]).toBe(1_700_000_000_000);    // double1 event_ts
    expect(dp.doubles[1]).toBe(42);                   // double2 word_count
    expect(dp.doubles[4]).toBe(512);                  // double5 lat_end_to_end
    expect(dp.doubles[15]).toBe(1);                   // double16 was_llm_polished
  });

  test("session_id/app_version/channel populate blob2/3/4 (dead-slot fix)", () => {
    const dp = buildDataPoint(event("dictation_empty"), b({ install_id: "i", app_version: "1.2.3", channel: "beta" }), "");
    expect(dp.blobs[1]).toBe("s1");    // blob2 = session_id (event top-level field)
    expect(dp.blobs[2]).toBe("1.2.3"); // blob3 = app_version (batch envelope)
    expect(dp.blobs[3]).toBe("beta");  // blob4 = channel (batch envelope)
    expect(dp.indexes).toEqual(["i"]);
  });

  test("device block fans out to slots on dictation_completed", () => {
    const dp = buildDataPoint(event("dictation_completed", { word_count: 5 }), b({ device }), "US");
    expect(dp.blobs[15]).toBe("apple-m3-pro"); // blob16 chip
    expect(dp.blobs[16]).toBe("mac15-3");      // blob17 mac_model
    expect(dp.blobs[17]).toBe("15.5");         // blob18 os_version
    expect(dp.blobs[13]).toBe("arm64");        // blob14 arch (dictation has no reason/type/etc.)
    expect(dp.doubles[17]).toBe(12);           // double18 cpu_cores
    expect(dp.doubles[18]).toBe(36);           // double19 ram_gb
    expect(JSON.parse(dp.blobs[19] as string).chip).toBe("apple-m3-pro"); // blob20 backstop
  });

  test("native per-event fields win their shared slots over device (precedence)", () => {
    // error uses blob14=type — arch must NOT clobber it; chip still lands (blob16 free)
    const err = buildDataPoint(event("error", { type: "transcription", code: "timeout" }), b({ device }), "");
    expect(err.blobs[13]).toBe("transcription");                       // blob14 = type (not arch)
    expect(err.blobs[14]).toBe("timeout");                            // blob15 = code
    expect(err.blobs[15]).toBe("apple-m3-pro");                       // blob16 = chip
    expect(JSON.parse(err.blobs[19] as string).arch).toBe("arm64");   // arch survives in blob20

    // audio_backend_used uses blob14=backend, double18=rung
    const audio = buildDataPoint(event("audio_backend_used", { backend: "core_audio", fallback_occurred: true, rung: 2 }), b({ device }), "");
    expect(audio.blobs[13]).toBe("core_audio"); // blob14 = backend (not arch)
    expect(audio.doubles[17]).toBe(2);          // double18 = rung (not cpu_cores)
    expect(audio.blobs[15]).toBe("apple-m3-pro"); // blob16 = chip
    expect(audio.blobs[17]).toBe("15.5");       // blob18 = os_version

    // model_load uses blob17=model — mac_model must NOT clobber it
    const ml = buildDataPoint(event("model_load", { model: "gemma-3-4b", load_ms: 800 }), b({ device }), "");
    expect(ml.blobs[16]).toBe("gemma-3-4b");    // blob17 = model (not mac_model)
    expect(ml.blobs[15]).toBe("apple-m3-pro");  // blob16 = chip
  });

  test("event props win over device on any key collision (blob7 stays spoken language)", () => {
    const dp = buildDataPoint(event("dictation_completed", { language: "fr" }), b({ device: { ...device, language: "de" } }), "");
    expect(dp.blobs[6]).toBe("fr"); // blob7 = the dictation's own language, not the device's
  });

  test("props JSON backstop is present", () => {
    const dp = buildDataPoint(event("error", { type: "transcription", code: "timeout" }), b({ install_id: "i" }), "");
    const backstop = JSON.parse(dp.blobs[19] as string);
    expect(backstop.code).toBe("timeout");
    expect(dp.blobs[13]).toBe("transcription"); // type -> blob14
    expect(dp.blobs[14]).toBe("timeout");       // code -> blob15
  });

  test("event_ts falls back to event timestamp when not in props", () => {
    const dp = buildDataPoint(event("dictation_empty"), b({ install_id: "i" }), "");
    expect(dp.doubles[0]).toBe(1_700_000_000_000);
  });

  test("edit_rate_bucket maps to double20", () => {
    const dp = buildDataPoint(event("dictation_edited", { edit_rate_bucket: 30 }), b({ install_id: "i" }), "");
    expect(dp.doubles).toHaveLength(20);
    expect(dp.doubles[19]).toBe(30);
  });

  test("audio-quality fields survive in the props JSON backstop (blob20)", () => {
    const dp = buildDataPoint(event("dictation_completed", { audio_backend: "core_audio", input_sample_rate: 48000 }), b({ install_id: "i" }), "");
    const backstop = JSON.parse(dp.blobs[19] as string);
    expect(backstop.audio_backend).toBe("core_audio");
    expect(backstop.input_sample_rate).toBe(48000);
  });

  test("dictation pause decode fields map to appended aliases", () => {
    const dp = buildDataPoint(
      event("dictation_completed", { pause_decode: "reused", pause_decodes: 3, kept_sentences: 1 }),
      b({ install_id: "i" }),
      "",
    );
    expect(dp.blobs[14]).toBe("reused");                               // blob15 = pause_decode
    expect(dp.doubles[14]).toBe(3);                                    // double15 = pause_decodes
    expect(JSON.parse(dp.blobs[19] as string).kept_sentences).toBe(1); // blob20 only
  });

  test("onboarding redesign events map to appended aliases", () => {
    // permission_request: kind → blob16, outcome → blob15; surface rides blob20 only.
    const pr = buildDataPoint(event("permission_request", { kind: "microphone", surface: "onboarding", outcome: "denied" }), b({ device }), "");
    expect(pr.blobs[15]).toBe("microphone"); // blob16 = kind (wins over device chip)
    expect(pr.blobs[14]).toBe("denied");     // blob15 = outcome
    expect(JSON.parse(pr.blobs[19] as string).surface).toBe("onboarding");

    // onboarding_practice_result: attempt → double15, outcome → blob15.
    const practice = buildDataPoint(event("onboarding_practice_result", { outcome: "empty_audio", attempt: 3 }), b({ device }), "");
    expect(practice.blobs[14]).toBe("empty_audio"); // blob15 = outcome
    expect(practice.doubles[14]).toBe(3);           // double15 = attempt

    // onboarding_step resumed → double17 (no granted on the same event).
    const step = buildDataPoint(event("onboarding_step", { step: "speak", resumed: true }), b({ device }), "");
    expect(step.blobs[13]).toBe("speak"); // blob14 = step (not device arch)
    expect(step.doubles[16]).toBe(1);     // double17 = resumed

    // onboarding_outcome: practiced → double17, duration_ms → double14; booleans in blob20.
    const outcome = buildDataPoint(
      event("onboarding_outcome", { duration_ms: 61_000, practiced: true, mic_granted: true, ax_granted: false, model_ready: true }),
      b({ device }),
      ""
    );
    expect(outcome.doubles[13]).toBe(61_000); // double14 = duration_ms
    expect(outcome.doubles[16]).toBe(1);      // double17 = practiced
    expect(JSON.parse(outcome.blobs[19] as string).ax_granted).toBe(false);
  });

  test("system_default_model maps outcome, reason, model and duration to shared slots", () => {
    const adopted = buildDataPoint(
      event("system_default_model", { outcome: "adopted", model: "appleSpeech", duration_ms: 940 }),
      b({ device }),
      ""
    );
    expect(adopted.blobs[0]).toBe("system_default_model");
    expect(adopted.blobs[14]).toBe("adopted");       // blob15 = outcome
    expect(adopted.blobs[16]).toBe("appleSpeech");   // blob17 = model (wins over device mac_model)
    expect(adopted.blobs[13]).toBe("arm64");         // blob14: no reason → device arch fills it
    expect(adopted.doubles[13]).toBe(940);           // double14 = duration_ms

    const unavailable = buildDataPoint(
      event("system_default_model", { outcome: "unavailable", reason: "unsupported_language", duration_ms: 12 }),
      b({ device }),
      ""
    );
    expect(unavailable.blobs[13]).toBe("unsupported_language"); // blob14 = reason (wins over device arch)
    expect(unavailable.blobs[14]).toBe("unavailable");          // blob15 = outcome
    expect(unavailable.blobs[16]).toBe("mac15-3");              // blob17: no model → device mac_model
    expect(unavailable.doubles[13]).toBe(12);
  });

  test("onboarding_window_closed maps step and elapsed_ms", () => {
    const closed = buildDataPoint(event("onboarding_window_closed", { step: "speak", elapsed_ms: 42_000 }), b({ device }), "");
    expect(closed.blobs[13]).toBe("speak");   // blob14 = step
    expect(closed.doubles[13]).toBe(42_000);  // double14 = elapsed_ms
  });

  test("onboarding v1 fields map to appended aliases", () => {
    // onboarding_step: advanced_by → blob15, elapsed_ms → double14; step stays blob14.
    const step = buildDataPoint(
      event("onboarding_step", { step: "more", advanced_by: "insertion", elapsed_ms: 75_000 }),
      b({ device }),
      ""
    );
    expect(step.blobs[13]).toBe("more");
    expect(step.blobs[14]).toBe("insertion");
    expect(step.doubles[13]).toBe(75_000);
    expect(step.doubles[16]).toBe(0); // no resumed on this event

    // onboarding_outcome: ended_by → blob15; practice_edited rides blob20 only.
    const outcome = buildDataPoint(
      event("onboarding_outcome", { duration_ms: 90_000, practiced: true, ended_by: "window_closed", practice_edited: true }),
      b({ device }),
      ""
    );
    expect(outcome.blobs[14]).toBe("window_closed");
    expect(outcome.doubles[13]).toBe(90_000); // duration_ms still wins double14
    expect(outcome.doubles[16]).toBe(1);      // double17 = practiced
    expect(JSON.parse(outcome.blobs[19] as string).practice_edited).toBe(true);

    // dictation_blocked: the new reason rides blob14 like the others.
    const blocked = buildDataPoint(event("dictation_blocked", { reason: "released_during_prompt" }), b({ device }), "");
    expect(blocked.blobs[13]).toBe("released_during_prompt");
  });

  test("feature-use fields map to blob15, and rows without them leave it empty", () => {
    const standIn = buildDataPoint(
      event("audio_backend_used", { backend: "voice_processing", fallback_occurred: false, rung: 0, input_stand_in: "bluetooth_default" }),
      b({ device }), ""
    );
    expect(standIn.blobs[13]).toBe("voice_processing"); // blob14 backend unchanged
    expect(standIn.blobs[14]).toBe("bluetooth_default");

    const empty = buildDataPoint(event("dictation_empty", { empty_reason: "no_speech" }), b({ device }), "");
    expect(empty.blobs[13]).toBe("arm64"); // blob14 keeps the device arch, as on older rows
    expect(empty.blobs[14]).toBe("no_speech");

    expect(buildDataPoint(event("raw_transcript", { action: "copied" }), b({ device }), "").blobs[14]).toBe("copied");
    expect(buildDataPoint(event("app_launch", { setting_double_tap: "globe_shows_emoji" }), b({ device }), "").blobs[14]).toBe("globe_shows_emoji");

    // Rows from app versions before these fields existed.
    expect(buildDataPoint(event("dictation_empty"), b({ device }), "").blobs[14]).toBeNull();
    expect(buildDataPoint(event("audio_backend_used", { backend: "voice_processing", fallback_occurred: false, rung: 0 }), b({ device }), "").blobs[14]).toBeNull();
  });

  test("llm_generation maps prefill_ms, cached_tokens and cache_hit to shared slots", () => {
    const gen = buildDataPoint(
      event("llm_generation", {
        model: "gemma-4-e2b", prompt_tokens: 38, cached_tokens: 2439, predicted_tokens: 31,
        prefill_ms: 94, decode_ms: 489, cache_hit: true,
      }),
      b({ device }),
      ""
    );
    expect(gen.blobs[16]).toBe("gemma-4-e2b"); // blob17 = model (not device mac_model)
    expect(gen.doubles[13]).toBe(94);          // double14 = prefill_ms
    expect(gen.doubles[14]).toBe(2439);        // double15 = cached_tokens
    expect(gen.doubles[16]).toBe(1);           // double17 = cache_hit
    // Everything else is recoverable from the props backstop.
    const props = JSON.parse(gen.blobs[19] as string);
    expect(props.prompt_tokens).toBe(38);
    expect(props.predicted_tokens).toBe(31);
    expect(props.decode_ms).toBe(489);

    const miss = buildDataPoint(event("llm_generation", { model: "gemma-4-e2b", prefill_ms: 1696, cached_tokens: 0, cache_hit: false }), b({ device }), "");
    expect(miss.doubles[13]).toBe(1696);
    expect(miss.doubles[16]).toBe(0);
  });

  test("meeting events map to typed slots", () => {
    const started = buildDataPoint(event("meeting_started", { source: "automatic", continued: "rejoin" }), b({ device }), "");
    expect(started.blobs[12]).toBe("automatic"); // blob13 = source
    expect(started.blobs[13]).toBe(device.arch);  // blob14 = device arch
    expect(started.blobs[14]).toBe("rejoin");    // blob15 = continued

    const ended = buildDataPoint(event("meeting_ended", { duration_ms: 2_280_000, tracks: "you_them", reason: "call_ended" }), b({ device }), "");
    expect(ended.blobs[13]).toBe("call_ended"); // blob14 = reason (not device arch)
    expect(ended.blobs[14]).toBe("you_them");   // blob15 = tracks
    expect(ended.doubles[13]).toBe(2_280_000);  // double14 = duration_ms

    const transcribed = buildDataPoint(
      event("meeting_transcribed", { outcome: "done", asr_model: "parakeetv3", segments: 412, duration_ms: 2100 }),
      b({ device }),
      ""
    );
    expect(transcribed.blobs[4]).toBe("parakeetv3"); // blob5 = asr_model
    expect(transcribed.blobs[14]).toBe("done");      // blob15 = outcome
    expect(transcribed.doubles[13]).toBe(2100);      // double14 = duration_ms
    expect(transcribed.doubles[14]).toBe(412);       // double15 = segments

    const live = buildDataPoint(
      event("meeting_live_transcript", { outcome: "live", asr_model: "parakeetv3", segments: 87, viewed: true, interrupts: 3 }),
      b({ device }),
      ""
    );
    expect(live.blobs[4]).toBe("parakeetv3"); // blob5 = asr_model
    expect(live.blobs[14]).toBe("live");      // blob15 = outcome
    expect(live.doubles[14]).toBe(87);        // double15 = segments
    expect(live.doubles[16]).toBe(1);         // double17 = viewed
    expect(live.doubles[17]).toBe(3);         // double18 = interrupts (wins over device cpu_cores)

    const noInterrupt = buildDataPoint(
      event("meeting_live_transcript", { outcome: "failed", asr_model: "coheretranscribe2", segments: 0, viewed: false, interrupts: 0 }),
      b({ device }),
      ""
    );
    expect(noInterrupt.blobs[14]).toBe("failed");
    expect(noInterrupt.doubles[16]).toBe(0);  // double17 = viewed
    expect(noInterrupt.doubles[17]).toBe(0);  // double18 = interrupts 0, not the device cpu_cores

    const summarized = buildDataPoint(
      event("meeting_summarized", { provider: "local_model", outcome: "done", parts: 3, duration_ms: 71_000 }),
      b({ device }),
      ""
    );
    expect(summarized.blobs[15]).toBe("local_model"); // blob16 = provider (wins over device chip)
    expect(summarized.blobs[14]).toBe("done");        // blob15 = outcome
    expect(summarized.doubles[14]).toBe(3);           // double15 = parts

    const hostedFailure = buildDataPoint(
      event("meeting_summarized", { provider: "chatgpt", outcome: "failed", reason: "plan_limit", duration_ms: 900 }),
      b({ device }),
      ""
    );
    expect(hostedFailure.blobs[15]).toBe("chatgpt");    // blob16 = provider
    expect(hostedFailure.blobs[14]).toBe("failed");     // blob15 = outcome
    expect(hostedFailure.blobs[13]).toBe("plan_limit"); // blob14 = reason (wins over device arch)

    const signIn = buildDataPoint(event("chatgpt_sign_in", { outcome: "connected" }), b({ device }), "");
    expect(signIn.blobs[14]).toBe("connected"); // blob15 = outcome

    const card = buildDataPoint(event("meeting_call_card", { kind: "offer", action: "not_now" }), b({ device }), "");
    expect(card.blobs[15]).toBe("offer");   // blob16 = kind
    expect(card.blobs[14]).toBe("not_now"); // blob15 = action
  });

  test("cli_request maps the method to blob16 and the result to blob15", () => {
    const ok = buildDataPoint(event("cli_request", { kind: "meetings.list", outcome: "ok" }), b({ device }), "");
    expect(ok.blobs[15]).toBe("meetings.list"); // blob16 = method (wins over device chip)
    expect(ok.blobs[14]).toBe("ok");            // blob15 = result

    const refused = buildDataPoint(event("cli_request", { kind: "unknown", outcome: "version_mismatch" }), b({ device }), "");
    expect(refused.blobs[15]).toBe("unknown");
    expect(refused.blobs[14]).toBe("version_mismatch");
  });
});

describe("ingestConfigFromEnv", () => {
  test("reads kill switch and sample rate from env", () => {
    expect(ingestConfigFromEnv({ ANALYTICS_DISABLED: "1" }).disabled).toBe(true);
    expect(ingestConfigFromEnv({ ANALYTICS_SAMPLE_RATE: "0.25" }).sampleRate).toBe(0.25);
    expect(ingestConfigFromEnv({}).disabled).toBe(false);
  });
});
