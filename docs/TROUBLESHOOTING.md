# Troubleshooting

## "App is damaged" / blocked by macOS
Suniye releases are signed with an Apple Developer ID and notarized, so macOS opens them without extra steps. If macOS still blocks the app, read the exact alert:
- "Apple could not verify…" or "is damaged": the copy is older than the first Developer ID release, or the download is incomplete. Download the latest release from GitHub and install it again.
- Any other alert: open **System Settings > Privacy & Security** and check the message in the Security section.

## Model download fails
- Run `./scripts/setup_model.sh` manually.
- Check network access to GitHub Releases.
- Ensure enough disk space in `~/Library/Application Support/Suniye/models`. After you make room, try again: Suniye reads the free space at each try. To see the two figures that macOS gave, search `~/Library/Application Support/Suniye/logs/app.log` for `free disk space`. Suniye uses the larger one.

## Update check fails
- Check network access to `https://suniye.kishans.in/appcast.xml`.
- If you use the Tip channel, also check network access to `https://suniye.kishans.in/appcast-tip.xml`.
- If the appcast is unavailable, check that the latest GitHub release includes `appcast.xml`.

## Onboarding downloaded a speech model on macOS 26
- Suniye uses Apple's built-in speech engine only when it works on your Mac. If it does not (unsupported language, a setting from your organization, or the system speech files cannot be installed), Suniye downloads `Parakeet TDT 0.6B v3` instead.
- `~/Library/Application Support/Suniye/logs/app.log` names the reason on the line `system default model unavailable`.
- To use a different model, open `Settings > Speech model`, install it, then click `Use Model`.

## Holding the dictation key did nothing after the microphone prompt
- If you let go of the key while macOS asks for Microphone access, Suniye does not start recording. The floating indicator shows `Hold again to dictate`. Hold the key again.

## Double-tap does not lock the recording with the Globe shortcut
- With Globe as the shortcut, double-tap works only when Keyboard settings say "Press 🌐 key to: Do Nothing". Any other choice also runs on each Globe tap: Show Emoji & Symbols (the macOS default), Change Input Source, or Start Dictation, which records at the same time as Suniye. Settings > Shortcuts shows a notice.
- Open System Settings > Keyboard and set "Press 🌐 key to" to Do Nothing. Or choose a key-combo shortcut in Suniye.

## Esc did not cancel the recording
- Esc cancels a recording only until you type or click in another app. After that, Esc goes to that app, so an Esc for a dialog cannot discard your dictation. Press the shortcut to finish the recording.
- Esc with another key held (for example while you hold Control + Option + D) goes to the app.

## Nothing was pasted and Suniye played the error sound
- Suniye heard no speech. It checks each recording for speech before it transcribes it, so room noise, key clicks or a silent pause do not become invented text.
- Speak closer to the microphone, or check the input in **Settings > Microphone**.
- `~/Library/Application Support/Suniye/logs/app.log` has the line `transcribe skipped: no speech` for each such recording.

## The clipboard after a dictation
- In apps where Suniye cannot type the text directly (browsers, Electron apps, terminals), it pastes through the clipboard.
- **Restore clipboard after paste** (on by default): your previous clipboard comes back 200 ms after the first app reads the paste, or after 8 seconds if no app reads it. A copy you make in that time is kept. When it is off, the dictation stays on the clipboard.
- **Hide dictations from clipboard history** (on by default): the dictation carries the [nspasteboard.org](http://nspasteboard.org) markers. Clipboard history apps that follow them do not save it. An app that ignores the markers can still save it.
- With **Hide dictations from clipboard history** off, a clipboard history app can read the dictation before the app you paste into. Suniye cannot tell the two reads apart, so the restore can come before a slow app reads the paste.
- If macOS does not let Suniye read the previous clipboard, the dictation stays on the clipboard. The log has the line `clipboard could not be read`.
- `~/Library/Application Support/Suniye/logs/app.log` has a `clipboard after paste:` line for each paste.

## Local Model download failed
- Dictation keeps working without Magic Format.
- Open `Magic Format`, select `Local Model`, and retry the download.
- The Local Model is optional and separate from the speech model used for transcription.

## Model is installed but won’t load
- Open `Settings > Speech model` and try switching to another installed model.
- If the current model still fails, delete it from the model library and download it again.
- Check `~/Library/Application Support/Suniye/logs/app.log` for the failing model name and validation error.

## Missing dylibs
Rebuild the pinned sherpa-onnx release and copy the runtime libs:
```bash
./scripts/setup_sherpa.sh
```

## Permission errors while dictating
Grant and re-check:
- Microphone access
- Accessibility permissions

If this happened right after the update to the first Developer ID release, grant the permissions once more. macOS ties the grants to the app's signing identity, and that identity changed once. If Accessibility shows Suniye as already on, use `Reset access` in the setup screen or in Settings > Permissions. If the reset does not work, select Suniye in the Accessibility list, remove it with the minus button, add it again with the plus button, and turn it on.

## Bluetooth audio drops to call quality while dictating
- Bluetooth headphones switch to their call-quality profile whenever their microphone is used. This is a Bluetooth limitation, not an audio-quality setting Suniye can override.
- With **System Default**, Suniye does not record from a Bluetooth default input. It uses the built-in microphone, else another wired microphone, and uses Bluetooth only when nothing else can record. **Settings > Microphone** names the microphone in use.
- To dictate into the headset on purpose, choose it in **Settings > Microphone**. Suniye then shows the call-quality warning and offers a local microphone.
- Echo Cancellation uses Apple's Voice Processing only when both the input and output route support it. Suniye bypasses it for Bluetooth routes.
- Voice Processing records only from the system default input. With another microphone, or when Voice Processing cannot start, Suniye records without Echo Cancellation.

## Saved microphone is not connected
- Suniye keeps the saved microphone and records from the **System Default** choice until it is connected again. **Settings > Microphone** names the microphone that stands in.
- The disconnected microphone stays in the picker as unavailable until you make a different choice.

## Dictation with the lid closed
- A MacBook switches its built-in microphone off in hardware while the lid is closed. Suniye then records from another microphone and names it in **Settings > Microphone**.
- With no other microphone, dictation shows `The built-in microphone is off while the lid is closed.`
- Closing the lid during a dictation is not detected; the rest of that recording is silent.

## Dictation stops after an audio-device change
- A dictation keeps its microphone when the default input changes or another microphone connects. The next dictation picks again.
- Suniye stops the current dictation if its microphone disconnects, changes its sample rate after the audio started, is muted, or Core Audio restarts. While Voice Processing runs, a change of the default input or output also stops it.
- Check the current route in **Settings > Microphone**, then start the dictation again.
