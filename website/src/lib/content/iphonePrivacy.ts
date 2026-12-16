import { SITE_URL } from "../site";

// The iPhone privacy page's copy, shared by privacy/ios.astro and its Markdown
// variant. Paragraphs use Markdown emphasis, rendered with `emphasisToHtml`.

export const IPHONE_PRIVACY_META = {
  title: "Suniye for iPhone privacy policy",
  description:
    "Speech recognition in Suniye for iPhone runs on your iPhone. The app and its keyboard send no audio and no text. The app sends usage data, which you can turn off.",
} as const;

export const IPHONE_PRIVACY_HEADLINE = "What Suniye for iPhone collects";

export const IPHONE_PRIVACY_INTRO =
  "The Suniye app and the Suniye keyboard turn your speech into text **on your iPhone**. They send **no audio and no text** to us or to anyone else. To help us make Suniye better, the app sends **usage data**: counts, times, which settings are on, the type of iPhone and a random install ID. It is on by default, and you can turn it off in the app. There is no account and no advertising.";

export const IPHONE_PRIVACY_UPDATED = "December 17, 2026";

export const KEPT_ON_IPHONE_HEADING = "What stays on your iPhone";

export const KEPT_ON_IPHONE: readonly (readonly [term: string, detail: string])[] = [
  ["Your voice", "Suniye uses the microphone only while you dictate. Speech recognition runs on your iPhone, and Suniye does not save the audio."],
  ["Transcripts", "Suniye saves each dictation that you make in the app or with the keyboard. It saves the text, the date and time, and the words before Magic Format changed them. Swipe a transcript to delete it, or open Settings in the Suniye app and tap Delete all transcripts."],
  ["Suggestions", "To suggest words, the keyboard reads the text around the cursor, and the names and text replacements that iOS gives to every keyboard. It keeps them only in memory."],
  ["Typing", "The keyboard learns from what you type, so that it can suggest your own words. It remembers a word when you undo a correction or tap your own spelling in the suggestion bar. It counts each new word that you type, and suggests the word after 4 uses. It also counts which word you type after another word. It does not learn in password, code and card fields. It forgets a word or a word pair that you do not use for 63 days. To remove one word, hold it in the suggestion bar and tap Remove. The keyboard keeps a list of the suggestions that you removed, so that it does not show them again. To stop the learning, open Settings in the Suniye app, tap Typing, and turn off Personalized suggestions. To delete all learned words and removed suggestions, tap Reset learned words there. The keyboard also keeps your recent emoji and your settings. Usage data shows which settings are on."],
  ["Magic Format", "Apple Intelligence corrects and formats your dictated text on your iPhone. Magic Format is off until you turn it on."],
];

export const IPHONE_PRIVACY_SECTIONS: readonly { heading: string; paragraphs: readonly string[] }[] = [
  {
    heading: "Usage data",
    paragraphs: [
      "The Suniye app sends usage data to us, so that we can find problems and see which features people use. To stop it, tap **Turn off** on the first setup screen. After setup, open the Suniye app, tap the gear button on the Transcripts screen, and turn off **Share anonymous analytics**. The app then sends nothing more, and it deletes the usage data that waits to be sent. The app can send usage data from its first launch before you turn it off.",
      "For each dictation, usage data contains the number of words and characters, how long you spoke, how long each step took, whether you dictated in the keyboard or in the app, which speech model wrote the text, and why Apple's model took over. It also tells whether Magic Format formatted the text, or why it did not.",
      "Usage data also contains when you open the app and whether it is the first time, the setup steps that you reach, and how long each step took. It contains when the speech model download starts, how it ends, and how long it took. It contains why a dictation was empty, stopped or blocked, microphone problems, and error types without messages. It contains the settings that are on, when you turn Magic Format on or off, whether your iPhone can run Magic Format, whether the speech model is ready, the dictation language, and the time of each event. It also counts the events that wait to be sent, the sends that failed, and the events that the app dropped.",
      "Usage data **never contains your audio, the text that you dictate or type, your transcripts, the text around the cursor, or the app that you type in**.",
      "Usage data also carries a random install ID, a random session ID, a random ID for each event, the app version and build, your iPhone model, the iOS version, the language of your iPhone, the processor type, the memory size and the number of processor cores.",
      "Our server finds your country from your connection and stores it with each event. It does not store your IP address with your usage data. To limit abuse, it keeps a hash of your IP address for 10 minutes.",
      "The keyboard does not send usage data. With Full Access, it saves its usage data in a file that it shares with the Suniye app, and the app sends it with its own usage data.",
      "We keep each usage event for about 90 days. We also keep one small record for each install: its random ID, the first and last day that you opened the app, the app version, the iPhone model, the iOS version, the memory size, the number of processor cores and the country. We store the data in our Cloudflare account, and Cloudflare keeps it for us under its data processing terms. We do not sell it or share it with anyone.",
    ],
  },
  {
    heading: "What else goes over the internet",
    paragraphs: [
      "After you first open Suniye, two speech models download to your iPhone. iOS downloads Apple's model from Apple. Suniye downloads the second model from **models.suniye.app**, on Wi-Fi only, and downloads a new one when an update needs it. The download carries no account, no device ID and none of your data. Like any web request, it shows your IP address, your language and region, and the app and iOS versions to the server. Cloudflare serves this download for us. Its data processing terms with us let it use that information only to provide this service, and require it to protect that information as this policy does.",
      "If you turn on **Share With App Developers** in **Settings → Privacy & Security → Analytics & Improvements**, Apple sends us crash reports and usage statistics. Apple collects them, not Suniye. We use them only to find and fix problems in Suniye. You can turn off this setting at any time.",
    ],
  },
  {
    heading: "Full Access",
    paragraphs: [
      "The Suniye keyboard needs **Full Access** to use the microphone and to share transcripts and usage data with the Suniye app. Full Access also allows a keyboard to use the internet, but the Suniye keyboard **does not use the internet**. Without Full Access, the keyboard still types, but dictation does not work.",
    ],
  },
  {
    heading: "Keeping and deleting your data",
    paragraphs: [
      "Apart from usage data, Suniye does not send the data that it keeps on your iPhone to us or to anyone else. It keeps your transcripts until you delete them. Delete them in the app, or delete the app to remove all of its data. An iCloud or computer backup of your iPhone includes the data that Suniye keeps, as it does for other apps.",
      "Usage data has no name, email address or account, and we do not link it to you. You can turn off usage data on the first setup screen or in the app's settings, and the microphone or Full Access at any time.",
      "Suniye contains no advertising or tracking code.",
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
