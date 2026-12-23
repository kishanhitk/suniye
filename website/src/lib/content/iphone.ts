import { SITE_URL, absoluteUrl } from "../site";

// The early access page's copy, shared by iphone.astro and its Markdown variant.

export const IPHONE_META = {
  title: "Suniye for iPhone: early access",
  description: "The iPhone keyboard you always wanted. Join the early access list for Suniye for iPhone.",
} as const;

export const IPHONE_HEADLINE = "Suniye for iPhone.";

export const IPHONE_TAGLINE = "The iPhone keyboard you always wanted.";

export const IPHONE_NOTE = "We'll only email you about Suniye for iPhone.";

export function iphoneMarkdown(): string {
  return `# ${IPHONE_HEADLINE}

${IPHONE_TAGLINE}

Suniye for iPhone is in early access. To join the list, open ${absoluteUrl("/iphone")} in a browser and enter your email. ${IPHONE_NOTE} How the list uses your address: [Privacy](${absoluteUrl("/privacy#early-access")}).

---

Home: ${SITE_URL}/ · Canonical: ${absoluteUrl("/iphone")}
`;
}
