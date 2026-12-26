export const MAX_EMAIL_LENGTH = 254;
const MAX_BODY_BYTES = 4096;
export const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

export interface WaitlistDb {
  prepare(query: string): {
    bind(...values: unknown[]): { run(): Promise<unknown> };
  };
}

export interface WaitlistEnv {
  WAITLIST: WaitlistDb;
}

function parseEmail(raw: unknown): string | null {
  if (typeof raw !== "object" || raw === null) return null;
  const { email } = raw as Record<string, unknown>;
  if (typeof email !== "string") return null;
  const clean = email.trim().toLowerCase();
  if (clean.length > MAX_EMAIL_LENGTH || !EMAIL.test(clean)) return null;
  return clean;
}

function json(status: number, body: Record<string, unknown>): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
  });
}

// A repeat sign-up keeps the first row and still answers 200, so the response
// never tells anyone whether an address is already on the list.
const INSERT = `INSERT INTO waitlist (email, created_at) VALUES (?1, ?2)
ON CONFLICT(email) DO NOTHING`;

async function readCappedBody(request: Request): Promise<string | null> {
  if (!request.body) return "";
  const reader = request.body.getReader();
  const decoder = new TextDecoder();
  let size = 0;
  let text = "";
  for (;;) {
    const { done, value } = await reader.read();
    if (done) return text + decoder.decode();
    size += value.byteLength;
    if (size > MAX_BODY_BYTES) {
      await reader.cancel();
      return null;
    }
    text += decoder.decode(value, { stream: true });
  }
}

export async function handleWaitlistRequest(request: Request, env: WaitlistEnv, now = new Date()): Promise<Response> {
  if (request.method !== "POST") return json(405, { error: "method_not_allowed" });
  if (!(request.headers.get("content-type") ?? "").startsWith("application/json")) {
    return json(415, { error: "unsupported_media_type" });
  }
  const body = await readCappedBody(request);
  if (body === null) return json(413, { error: "too_large" });

  let raw: unknown;
  try {
    raw = JSON.parse(body);
  } catch {
    return json(400, { error: "invalid_json" });
  }
  const email = parseEmail(raw);
  if (!email) return json(400, { error: "invalid_email" });

  try {
    await env.WAITLIST.prepare(INSERT).bind(email, now.toISOString()).run();
  } catch (error) {
    console.error("waitlist save failed", error);
    return json(500, { error: "save_failed" });
  }
  return json(200, { ok: true });
}
