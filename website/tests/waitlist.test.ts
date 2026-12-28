import { describe, expect, test } from "bun:test";
import { handleWaitlistRequest, type WaitlistEnv } from "../src/lib/waitlist";

function mkEnv(fail = false) {
  const writes: unknown[][] = [];
  const env: WaitlistEnv = {
    WAITLIST: {
      prepare: () => ({
        bind: (...values: unknown[]) => ({
          run: async () => {
            if (fail) throw new Error("d1 down");
            writes.push(values);
          },
        }),
      }),
    },
  };
  return { env, writes };
}
function post(body: unknown, contentType = "application/json") {
  return new Request("https://suniye.app/api/waitlist", {
    method: "POST",
    headers: { "Content-Type": contentType },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}
const now = new Date("2026-12-15T10:00:00Z");

describe("handleWaitlistRequest", () => {
  test("saves a trimmed, lowercased email", async () => {
    const { env, writes } = mkEnv();
    const res = await handleWaitlistRequest(post({ email: "  Alex@Example.com " }), env, now);
    expect(res.status).toBe(200);
    expect(writes).toEqual([["alex@example.com", "2026-12-15T10:00:00.000Z"]]);
  });

  test("rejects a bad email, bad JSON and a wrong content type without writing", async () => {
    const { env, writes } = mkEnv();
    expect((await handleWaitlistRequest(post({ email: "alex@example" }), env, now)).status).toBe(400);
    expect((await handleWaitlistRequest(post({ email: 42 }), env, now)).status).toBe(400);
    expect((await handleWaitlistRequest(post("{"), env, now)).status).toBe(400);
    expect((await handleWaitlistRequest(post({ email: "alex@example.com" }, "text/plain"), env, now)).status).toBe(415);
    expect(writes).toHaveLength(0);
  });

  test("rejects other methods and bodies over 4 KB without writing", async () => {
    const { env, writes } = mkEnv();
    const get = new Request("https://suniye.app/api/waitlist", { method: "GET" });
    expect((await handleWaitlistRequest(get, env, now)).status).toBe(405);
    expect((await handleWaitlistRequest(post({ email: `${"a".repeat(4100)}@example.com` }), env, now)).status).toBe(413);
    expect(writes).toHaveLength(0);
  });

  test("returns 500 when the database write fails", async () => {
    const { env } = mkEnv(true);
    const res = await handleWaitlistRequest(post({ email: "alex@example.com" }), env, now);
    expect(res.status).toBe(500);
  });
});
