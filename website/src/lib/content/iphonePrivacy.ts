import { SITE_URL } from "../site";

// The iPhone privacy page's copy, shared by privacy/ios.astro and its Markdown
// variant. Paragraphs use Markdown emphasis, rendered with `emphasisToHtml`.

export const IPHONE_PRIVACY_META = {
  title: "Suniye for iPhone privacy policy",
  description:
    "Suniye for iPhone collects no data. Speech recognition runs on your iPhone, and the app and its keyboard send no audio, text or usage data.",
} as const;

export const IPHONE_PRIVACY_HEADLINE = "Suniye for iPhone collects no data";

export const IPHONE_PRIVACY_INTRO =
  "The Suniye app and the Suniye keyboard turn your speech into text **on your iPhone**. They send **no audio, no text and no usage data** to us or to anyone else. There is no account, no analytics and no advertising. If you allow it in iOS, Apple sends us crash reports and usage statistics.";

export const IPHONE_PRIVACY_UPDATED = "December 13, 2026";

export const KEPT_ON_IPHONE_HEADING = "What stays on your iPhone";

export const KEPT_ON_IPHONE: readonly (readonly [term: string, detail: string])[] = [
  ["Your voice", "Suniye uses the microphone only while you dictate. Speech recognition runs on your iPhone, and Suniye does not save the audio."],
  ["Transcripts", "Suniye saves each dictation that you make in the app or with the keyboard. It saves the text, the date and time, and the words before Magic Format changed them. Swipe a transcript to delete it, or open Settings in the Suniye app and tap Delete all transcripts."],
  ["Suggestions", "To suggest words, the keyboard reads the text around the cursor, and the names and text replacements that iOS gives to every keyboard. It keeps them only in memory."],
  ["Typing", "When you undo a correction, or tap your own spelling in the suggestion bar, the keyboard remembers that word and stops correcting it. It also keeps your recent emoji and your settings. It does not keep anything else that you type."],
  ["Magic Format", "Apple Intelligence corrects and formats your dictated text on your iPhone. Magic Format is off until you turn it on."],
];

export const IPHONE_PRIVACY_SECTIONS: readonly { heading: string; paragraphs: readonly string[] }[] = [
  {
    heading: "What goes over the internet",
    paragraphs: [
      "After you first open Suniye, two speech models download to your iPhone. iOS downloads Apple's model from Apple. Suniye downloads the second model from **models.suniye.app**, on Wi-Fi only, and downloads a new one when an update needs it. The download carries no account, no device ID and none of your data. Like any web request, it shows your IP address, your language and region, and the app and iOS versions to the server. Cloudflare serves this download for us. Its data processing terms with us let it use that information only to provide this service, and require it to protect that information as this policy does.",
      "If you turn on **Share With App Developers** in **Settings → Privacy & Security → Analytics & Improvements**, Apple sends us crash reports and usage statistics. Apple collects them, not Suniye. We use them only to find and fix problems in Suniye. You can turn off this setting at any time.",
    ],
  },
  {
    heading: "Full Access",
    paragraphs: [
      "The Suniye keyboard needs **Full Access** to use the microphone and to share your settings and transcripts with the Suniye app. Full Access also allows a keyboard to use the internet, but the Suniye keyboard **does not use the internet**. Without Full Access, the keyboard still types, but dictation does not work.",
    ],
  },
  {
    heading: "Keeping and deleting your data",
    paragraphs: [
      "Suniye does not send the data that it keeps to us or to anyone else. It keeps your transcripts until you delete them. Delete them in the app, or delete the app to remove all of its data. An iCloud or computer backup of your iPhone includes the data that Suniye keeps, as it does for other apps.",
      "We collect no data that identifies you, so we have nothing to delete. You can turn off the microphone or Full Access in the Settings app at any time.",
      "Suniye contains no analytics, advertising or tracking code. If this changes, we will update this page first.",
    ],
  },
];

export function iphonePrivacyMarkdown(): string {
  const kept = KEPT_ON_IPHONE.map(([term, detail]) => `- **${term}**: ${detail}`).join("\n");
  const sections = IPHONE_PRIVACY_SECTIONS.map(
    ({ heading, paragraphs }) => `## ${heading}\n\n${paragraphs.join("\n\n")}`,
  ).join("\n\n");
  return `# ${IPHONE_PRIVACY_HEADLINE}

${IPHONE_PRIVACY_INTRO}

## ${KEPT_ON_IPHONE_HEADING}

${kept}

${sections}

Last updated ${IPHONE_PRIVACY_UPDATED}.

---

Suniye for Mac and this website: [Privacy](${SITE_URL}/privacy). Questions about this policy: [Contact](${SITE_URL}/contact). Home: ${SITE_URL}/
`;
}
