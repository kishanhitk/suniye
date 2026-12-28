import type { APIContext } from "astro";
import { env } from "cloudflare:workers";
import { handleWaitlistRequest, type WaitlistEnv } from "../../lib/waitlist";

export const prerender = false;

export async function ALL({ request }: APIContext): Promise<Response> {
  return handleWaitlistRequest(request, env as unknown as WaitlistEnv);
}
