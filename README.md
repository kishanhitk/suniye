<div align="center">

<img src="docs/assets/icon.png" width="84" alt="Suniye" />

<h1>Suniye</h1>

<p><strong>Private dictation for macOS. Hold a key, speak, and your words appear&nbsp;— right where your cursor is.</strong></p>

<p>Speech recognition runs entirely on your Mac. No cloud, no account, no audio ever leaves your machine.<br/>
<em>(Suniye is Hindi for “listen.”)</em></p>

<p>
  <a href="https://suniye.app"><strong>Website</strong></a> ·
  <a href="https://github.com/kishanhitk/suniye/releases/latest"><strong>Download</strong></a> ·
  <a href="#reporting-a-problem"><strong>Report a bug</strong></a>
</p>

<p>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-c4441a" alt="MIT License" /></a>
  <img src="https://img.shields.io/badge/status-alpha-e07a5f" alt="Status: Alpha" />
  <img src="https://img.shields.io/badge/macOS-14%2B-1a1a1a" alt="macOS 14+" />
</p>

<img src="docs/assets/dashboard.png" width="760" alt="Suniye's Transcripts view: dictation count, time saved, words per day, and a searchable history of every dictation — all stored locally on your Mac" />

</div>

> **Alpha** — expect rough edges and breaking changes while Suniye finds its feet.

## Talk instead of type

Typing is a bottleneck. Suniye turns the fastest thing you do — talking — into text in any app, without sending a single word to the cloud.

Hold your hotkey, say what you mean, release. Your words land at the cursor in Mail, Slack, your editor, a terminal — anywhere you can type.

- **Private by default.** Local speech models transcribe on-device. Your audio never touches a network, so there's nothing to store, leak, or train on.
- **Instant.** No round-trip to a server. The model is always loaded, so speech becomes text in milliseconds, not seconds.
- **Everywhere you type.** Text is inserted through the macOS Accessibility APIs, so it works in every app — not just a special editor.
- **Shortcuts that fit you.** Customize dictation, Edit Mode, and recovery shortcuts in Settings > Shortcuts.
- **Yours to inspect.** Open source under the MIT license — read every line, build it yourself, or send a patch.

## How it works

1. A small icon lives in your **menu bar** — that's Suniye, listening for its hotkey.
2. **Hold your hotkey** (default: Fn/Globe) and speak naturally.
3. **Release** — your speech is transcribed on-device and pasted at the cursor. When Suniye pastes through the clipboard, it marks the dictation so that clipboard history apps that follow the [nspasteboard.org](http://nspasteboard.org) markers do not save it, and your previous clipboard comes back after the app reads the paste. Both are settings in **Settings > Shortcuts**.
4. For long dictation, **double-tap** the hotkey to record hands-free, then press it once to finish. **Esc** cancels a recording.
5. If focus moved before insertion, focus a text field and press **Control + Command + V** to paste the last transcript. The recovery shortcut is customizable.

## Install

Requires **macOS 14 (Sonoma)** or later.

### Homebrew (recommended)

```bash
brew install --cask kishanhitk/tap/suniye
```

This taps [`kishanhitk/homebrew-tap`](https://github.com/kishanhitk/homebrew-tap) and installs the latest release. Update with `brew upgrade --cask suniye`, though Suniye also updates itself in the background.

> On Homebrew 6+ you may be asked to trust the tap on first install — Homebrew gates every third-party tap behind trust. The fully-qualified command above trusts just this cask.

### Direct download

1. Grab **Suniye.dmg** from the [latest release](https://github.com/kishanhitk/suniye/releases/latest).
2. Open it and drag **Suniye.app** into `/Applications`.

Suniye is signed with an Apple Developer ID and notarized by Apple, so macOS opens it without extra steps.

### First launch

A short onboarding takes you from Welcome to your first dictation. Suniye asks for **Microphone** when you start your first try, and for **Accessibility** (to type into other apps) once you have seen it work.

On macOS 26 Suniye starts on Apple's built-in on-device speech engine, so there is nothing to download. If that engine can't run on your Mac (older macOS, an unsupported language, or a setting from your organization), Suniye downloads its recommended model, **Parakeet TDT 0.6B v3**, instead. You can switch models any time in **Settings > Speech model**.

See [docs/INSTALL.md](docs/INSTALL.md) for checksum verification and detailed steps.

## What's inside

| | |
|---|---|
| **Transcripts** | Sessions, words dictated, time saved and where you dictate most, above a searchable log of every past transcription — copy or delete any entry |
| **Meetings** | Record a call or a meeting in the room, or import an audio or transcript file: after the stop, a transcript of your microphone and the call audio, then a summary from a template and your notes ([how it works](docs/MEETINGS.md)) |
| **Magic Format** | Optional AI cleanup for punctuation, capitalization, and formatting |
| **Per-app prompts** | Give each app its own Magic Format style — terse in chat, prose in notes |
| **Edit Mode** | Select text anywhere, hold a second shortcut, and speak an instruction (“make this formal”) to rewrite it in place |
| **Live preview** | Watch a partial transcript appear in the floating indicator as you speak |
| **Models** | Compare, install, and switch local speech models by speed, quality, size, and language |
| **Vocabulary** | Teach Suniye your names and jargon so it gets them right |
| **Your hotkeys** | Customize hold-to-talk, Edit Mode, and Paste Last Transcript recovery shortcuts |

### Magic Format — cleanup that can stay on your Mac

Turn a raw transcript into polished text on your terms. It's off until you turn it on; when enabled, it cascades and stays local wherever it can:

1. **Apple Intelligence** — on supported Macs, nothing leaves the machine.
2. **A local model** — a small on-device formatter (Gemma) that works fully offline.
3. **Your own provider** — bring an OpenAI-compatible key, which Suniye keeps in the macOS Keychain; only text (never audio) is sent, and only if you choose this.

## Choose your speech model

Suniye ships a curated catalog instead of a single fixed recognizer — from Apple's built-in engine to on-device Parakeet, Whisper, Cohere Transcribe 2, and Qwen3-ASR models. Pick the trade-off you want between speed, accuracy, size, and languages; everything runs offline, and you can switch instantly from the **Model** page.

| Model | Best for |
|---|---|
| **Apple Speech** | Built into macOS 26+ — no download, follows your system language |
| **Parakeet TDT 0.6B v3** | Recommended default — 25 European languages |
| **Parakeet TDT 0.6B v2** | Strong English-focused option |
| **SenseVoice** | Chinese, Japanese, Korean, English, Cantonese |
| **Moonshine Base** | Fastest lightweight English |
| **Whisper Large v3 Turbo · Distil · v3** | Broad multilingual coverage |
| **Whisper Tiny · Base · Small (English)** | Small, fast English downloads |
| **Cohere Transcribe 2** | Among the most accurate, 14 languages: 2B parameters, ~2.2 GB download. On an M3 or later with macOS 26 it runs on the GPU (~2× faster than Parakeet on an M5); on other Macs ~2× slower than Parakeet |
| **Cohere Transcribe 2 Nano** | 14 languages, more accurate than Parakeet in English: ~0.5 GB download. On an M3 or later with macOS 26 it runs on the GPU (~5× faster than Parakeet on an M5); on other Macs as fast as Parakeet |
| **Qwen3-ASR 1.7B** | Cohere-class accuracy in 30 languages and 22 Chinese dialects, detected automatically, and the best Hindi here — ~2.5 GB download, Apple Silicon only |

## Privacy

- Transcription happens **entirely on your Mac**. Audio is processed in memory and never sent anywhere.
- The only network calls are model downloads, update checks, optional pseudonymous usage stats (counts and timings — never your words, and opt-out in Settings), and issue reports you explicitly submit.
- With Magic Format's on-device options, cleanup stays local too. Only the optional API provider sends text (never audio) off your Mac — and it's off by default.
- Meetings stay on your Mac by default. Only when you choose ChatGPT or an API endpoint as the summary model, the transcript text and your notes go to that service, never the audio.

---

## Under the hood

Suniye is a native macOS app. The technical bits, for the curious and for contributors:

| | |
|---|---|
| **Platform** | macOS 14+ (Apple Silicon and Intel) |
| **UI** | SwiftUI |
| **Speech engine** | [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) with a curated local model catalog (Parakeet, Moonshine, SenseVoice, and Whisper variants), [cohere-metal](https://github.com/BradleyFarquharson/cohere-metal) on the GPU (M3 or later, macOS 26) or ONNX Runtime for Cohere Transcribe 2, and a bundled [llama.cpp](https://github.com/ggml-org/llama.cpp) helper for Qwen3-ASR |
| **Text insertion** | macOS Accessibility APIs |
| **Updates** | [Sparkle](https://sparkle-project.org) — Stable and Tip channels |
| **License** | [MIT](LICENSE) |

### Build from source

```bash
# Prerequisites: Xcode, XcodeGen (brew install xcodegen)
./scripts/setup_sherpa.sh
./scripts/setup_model.sh
./scripts/doctor.sh          # verify environment
./scripts/build_app.sh Release --output-dir ./dist
open ./dist/Suniye.app
```

For side-by-side local development, build the preview variant instead:

```bash
./scripts/build_app.sh Debug --preview --install-user --open
```

This installs `~/Applications/Suniye Preview.app` (bundle id `dev.suniye.app.preview`) so it can coexist with the release build. The preview variant disables Sparkle updates and shares the local ASR model cache under `~/Library/Application Support/Suniye/models`.

Run the tests:

```bash
./scripts/e2e_preflight.sh && ./scripts/e2e_smoke.sh
```

### Update channels

Suniye checks for updates in the background; **Stable** is the default. To ride the latest `main` build, open **General** settings and switch **Update Channel** to **Tip**. Switching back to Stable won't downgrade you — Sparkle waits for a stable build newer than your installed tip.

### Reporting a problem

Use **Report a Problem** from the menu bar, Settings > General, or the Help menu. Suniye sends your description and an optional, sanitized diagnostics bundle to the maintainer's private queue. Diagnostics are logs and metadata only — audio, transcripts, clipboard contents, API keys, and model files are never included.

## Contributing

Contributions are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) to get started, and browse [releases](https://github.com/kishanhitk/suniye/releases) for what's changed.

<details>
<summary><strong>Maintainer note — Sparkle signing key recovery</strong></summary>

<br/>

GitHub Actions secrets are write-only; `SPARKLE_PRIVATE_KEY` can't be read back after it's stored. The owner copy lives in the local macOS Keychain under Sparkle account `suniye`. To export it from a Sparkle distribution:

```bash
./bin/generate_keys --account suniye -x ./suniye-sparkle-private-key
```

Keep the export in a password manager or other secret store, then delete the local copy.

</details>

---

<div align="center">
<sub><strong>Suniye</strong> · MIT License · <a href="https://suniye.app">suniye.app</a></sub>
</div>
