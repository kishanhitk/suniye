import { SITE_URL } from "../site";

// The privacy page's copy, shared by privacy.astro and its Markdown variant.
// Prose paragraphs use Markdown emphasis; the HTML page renders that emphasis
// with `emphasisToHtml` so both representations carry the same stress.

export const PRIVACY_META = {
  title: "Suniye Privacy — What the App Collects",
  description:
    "Suniye's analytics are pseudonymous and opt-out. No audio, no transcribed text, no names — just counts, timings, and coarse hardware that help improve the app.",
} as const;

export const PRIVACY_HEADLINE = "What Suniye collects";

export const PRIVACY_INTRO =
  "Suniye runs entirely on your Mac. To improve it, the app sends a small amount of **pseudonymous usage data** — counts, timings, and hardware class. **No audio and no text ever leave your device.** It's on by default and you can turn it off any time in **Settings → Privacy**.";

export const COLLECTED: readonly (readonly [term: string, detail: string])[] = [
  ["How much you dictate", "Word and character counts per dictation — never the words themselves."],
  ["Timing", "How long each pipeline stage takes (speech recognition, AI cleanup, insertion) so we can make it faster."],
  ["Your Mac", "Hardware class — Mac model identifier (e.g. Mac15,3, not a serial), chip, CPU core counts, architecture (Apple Silicon / Intel), memory tier, and macOS version — so we know which on-device models run well on which hardware."],
  ["Language", "The interface language and the language coverage of the speech model you pick (e.g. “english”, “multilingual”) — a code only, never what you said."],
  ["What you use", "Which speech model is selected, whether AI cleanup is on, and other feature toggles — as on/off flags and counts. Also how you start a dictation (hold, double-tap, or the on-screen pill), whether you cancel one with Esc, whether you open or copy the original text of a history entry, whether you click Restart to Update, and which commands of the suniye command line tool run and whether they work (the command name and the result, never the text). These are counts only."],
  ["Where text lands", "A coarse category of the target app (email, editor, browser, terminal, …) — never the specific app or its identifier."],
  ["Setup", "Which first-run screens you reach and how long setup takes, whether permissions were granted, and whether the built-in speech engine works on your Mac — as steps, durations, and yes/no flags."],
  ["Meetings", "How a meeting recording starts (by hand, from the call offer, or by itself), whether it continues an earlier meeting (from the menu or when a call comes back), and why it stops, its length in whole minutes, which tracks it recorded (your microphone, the call audio), whether the transcript and the summary worked, how many transcript lines and summary parts it made, how long the transcript and the summary took, which speech model wrote the transcript, whether the transcript ran while it recorded (or why not), how many lines it showed then, whether you opened the Transcript tab then, how many times a dictation stopped it, which kind of model wrote the summary (Apple Intelligence, the local model, ChatGPT or an API endpoint), the kind of a summary failure, the result of a ChatGPT sign-in, which call card closes and how (by your answer or by itself), whether you edit a meeting's title, transcript or summary, whether you play its audio, and whether you check an action item (and where in the app), move a meeting to the Trash or restore it, import audio or a transcript, open the page of a person, or open a follow-up email in your email app. Also whether a meeting joins a folder (by you or by its series). For a question that you ask: which kind of model it used (if any), whether it was about one meeting, a person, a company, a folder or all meetings, how it ended, the kind of a failure, and how long it took. Never the audio, the transcript, your notes, the summary, your questions, the answers, the words you change, the names of people, folders or files, or which call app you use."],
  ["Reliability", "Error types (no messages), why a dictation came back empty (no speech heard, or no text from the speech model), why Suniye recorded from a different microphone than the one you chose (never the microphone's name), whether the macOS Globe key setting keeps double-tap off, and a coarse country. The country is derived from your connection's IP — the IP itself is never stored, but the country is kept as coarse metadata."],
];

export const NEVER_COLLECTED: readonly string[] = [
  "Your audio",
  "Any transcribed or corrected text",
  "Meeting notes and summaries",
  "Words you learn / custom vocabulary",
  "Your IP address",
  "Serial numbers or hardware IDs",
  "Your name, email, hostname, or username",
  "Precise location",
  "Which specific apps you use",
  "Anything you type",
];

export const HOW_IT_STAYS_PRIVATE: readonly string[] = [
  "Each install gets a random identifier so we can count returning users, but it maps to no name, email, or device serial — it can't identify you and isn't shared with anyone. This makes the data **pseudonymous**: we can see trends, never people. We collect it on a legitimate-interest basis, disclose it here, and let you opt out.",
  "Data is stored on our own Cloudflare infrastructure — never sold, never shared with third-party trackers. We keep one small record per install (its random id, the days it was first and last seen, coarse hardware — Mac model, chip, CPU cores, memory tier, macOS version — and coarse country). All per-event usage data — word counts, timings, feature flags, target-app category, error types, language, and the rest of the list above — is kept for about 90 days, after which only aggregate counts remain.",
  "Turn it off: **Settings → Privacy → Share Anonymous Analytics**. When off, nothing is sent and any queued data is discarded.",
  "When you choose ChatGPT or an API endpoint as the summary model, these go to that service to write summaries and to answer your questions, also during a recording: your meeting transcripts with the speaker names that Suniye knows, notes, summaries, your summary template, your questions and their answers, and the titles, dates, times and lengths of meetings. Suniye's own servers never get them.",
  "Meeting audio never leaves your Mac. Suniye deletes it when the transcript is ready, or 7 or 30 days after the meeting when you choose to keep it in **Settings → General → Meetings**.",
];

export const WEBSITE_ANALYTICS =
  "This website measures aggregate, non-identifying usage — page visits, where visitors come from, and download clicks — to understand what's working. It uses **no cookies** and shows **no consent banner** because the measurement stores no personal data and the site loads no third-party trackers. Unique visitors are counted with a daily-rotating, one-way hash; your IP address is never stored, and referrers are reduced to the site host only. The data lives on our own Cloudflare infrastructure and is retained about 90 days.";

export const EARLY_ACCESS_LIST =
  "If you join the early access list for Suniye for iPhone, we store **your email address and the time you joined**. We use it only to email you about Suniye for iPhone, and we never sell it. It lives on our own Cloudflare infrastructure until you leave the list. Every email we send has a link to leave the list.";

function escapeHtml(text: string): string {
  return text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
}

/** Renders `**strong**` spans as <strong>; everything else is escaped text. */
export function emphasisToHtml(text: string, strongClass = "text-ink"): string {
  return escapeHtml(text).replace(/\*\*(.+?)\*\*/g, `<strong class="${strongClass}">$1</strong>`);
}

export function privacyMarkdown(): string {
  const collected = COLLECTED.map(([term, detail]) => `- **${term}** — ${detail}`).join("\n");
  const never = NEVER_COLLECTED.map((item) => `- ${item}`).join("\n");
  return `# ${PRIVACY_HEADLINE}

${PRIVACY_INTRO}

## What we collect

${collected}

## What we never collect

${never}

## How it stays private

${HOW_IT_STAYS_PRIVATE.join("\n\n")}

## Website analytics

${WEBSITE_ANALYTICS}

## iPhone early access list

${EARLY_ACCESS_LIST}

---

Questions about this policy: [Contact](${SITE_URL}/contact). Home: ${SITE_URL}/
`;
}
