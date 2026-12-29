# Command line tool

`suniye` reads and changes Suniye from a terminal, a script or a coding agent such as Claude Code or Codex.

- It ships inside the app: `Suniye.app/Contents/Helpers/suniye`. Suniye Preview has its own: `Suniye Preview.app/Contents/Helpers/suniye`, on PATH as `suniye-preview`.
- It talks to the running app. The app does every read and every write, so a change has the same effect as the same change in Settings, at once.
- When the app does not run, the tool starts it in the background, with no window. `--no-launch` fails instead.

## Set up

- Settings, General, **Command line access**: the switch turns access on and off.
- **Set Up…** links `/usr/local/bin/suniye` to the tool (it asks for the admin password only when needed), writes the agent skill, and turns access on.
- The Homebrew cask links `suniye` too.
- Without a link, run the tool by its full path.

## Access

- Off by default. Only a person turns it on, in Suniye.
- While it is off, every command except `status`, `version` and `skill` fails with `access_off`.
- It is a consent step, not a security boundary: a program that runs as you can read the meeting files on disk anyway.
- A coding agent sends what it reads to its own service.

## Commands

| Command | Does |
|---|---|
| `suniye status` | Version, setup, permissions, dictation model, Magic Format engine, whether an API key is set (never the key), meeting recording state, access |
| `suniye version` | Versions of the tool, the app and the protocol |
| `suniye open [page]` | Opens `dashboard`, `meetings`, `vocabulary`, `style`, `settings` or `settings/<pane>` |
| `suniye meetings list [--since 7d] [--limit N] [--all]` | Meetings, newest first. A meeting in the Trash is not listed. `durationSeconds` leaves out the time between an end and a continuation |
| `suniye meetings show <id> [--part summary\|notes\|transcript\|all] [--from 10:00] [--to 25:00]` | The text that the meeting page shows; `all` is the Markdown export. `--from` and `--to` need `--part transcript`; times are on the page's clock. When the meeting has speakers, each transcript line has one: "You", "Them", the 1:1 first name, the name of an imported transcript, or "Speaker" for a line with no name in a file with names. A summary or notes file that cannot be read gives `unreadable`. `--part transcript` of a meeting whose transcript **Keep transcripts** deleted gives `not_found`: "The transcript of this meeting was deleted." |
| `suniye meetings search <text>` | Meetings whose title, summary, notes or transcript has the text |
| `suniye meetings export <id> --out <file> [--force]` | Writes the Markdown export |
| `suniye meetings rename <id> <title>` | Sets the title |
| `suniye meetings notes append <id> (--text <text> \| --stdin)` | Adds a paragraph at the end of the notes; text typed on the open page stays |
| `suniye history list \| show <id> \| search <text>` | Dictation history, with the text before Magic Format |
| `suniye prompts list \| show \| set \| reset` | Magic Format prompts: `apple`, `local-gemma`, `api`, `app:<bundle id>`. `reset app:<bundle id>` removes the app's style, as Remove does in the app |
| `suniye vocabulary list \| add \| remove` | Vocabulary and learned words |
| `suniye templates list \| show \| set` | Meeting summary templates |
| `suniye settings list \| get \| set` | Settings by the names that Settings search uses |
| `suniye skill install \| status \| remove \| show` | The agent skill |

- A meeting is named by its ID, its first 4 or more characters, or `latest`. A dictation by its ID, its first 4 or more characters, or `last`.
- `--since` takes `7d`, `24h`, `30m`, a day such as `2026-11-20`, or an ISO 8601 time.

## Settings

- `settings list` shows each setting, its value, and which values a set takes now.
- A change that sends text off the Mac, records, or changes updates fails with `needs_approval` in this version: summary model ChatGPT or API endpoint, Magic Format on the API endpoint or on Automatic, Record Automatically, analytics on, update channel, automatic update checks off. Change those in Settings.
- `command-line-access` cannot change from the command line.
- `keep-transcripts` saves with no question, unlike Settings, and deletes nothing at once. The transcripts go at the app's next check: at launch, after a transcript or after an import.

## Output and exit status

- Text for people by default. `--json` (every command except `skill show`, which prints the guide as text) prints one JSON object: the result, or `{"error": {"code", "message", ...}}`. Errors can carry `matches` (IDs that an ID start fits) and `allowed` (values a setting takes).
- Exit status: 0 success, 1 failure, 2 wrong usage.
- Error codes: `usage`, `not_in_app`, `path_too_long`, `app_not_running`, `timeout`, `invalid_request`, `unknown_method`, `version_mismatch`, `access_off`, `starting`, `not_found`, `ambiguous_id`, `invalid_value`, `needs_approval`, `read_only`, `unreadable`, `save_failed`, `file_exists`, `internal`.

## Agent skill

- `suniye skill install` writes a short `SKILL.md` to `~/.claude/skills/suniye/` (Claude Code) and `~/.agents/skills/suniye/` (Codex, Cursor, Gemini CLI, GitHub Copilot, OpenCode). Preview writes `suniye-preview`.
- The skill tells the agent to run `suniye skill show`, which prints the guide of the installed version. An app update updates the guide.
- `skill status` reports each file as `current`, `outdated`, `missing` or `foreign` (a skill of the same name that Suniye did not write). Install and remove never touch a foreign skill, unless `install --force`.
- At launch, the app rewrites its own outdated skill files, for example after it moved. It creates none.

## Privacy

- Log: one line per request with the method and the result, no text.
- Analytics, when that setting is on: one `cli_request` event per request with the method and the result, never the text.

## Protocol

- Socket: `~/Library/Application Support/Suniye/run/stable.sock` (Preview: `preview.sock`), mode 0600 in a 0700 folder; the app answers only the same user. The first copy of a variant to take `run/stable.lock` serves it.
- One connection carries one JSON-RPC 2.0 request line and one response line. Each request carries `"protocol": 1`.
- Methods, params and results: `SuniyeControl/Sources/SuniyeControl`.
