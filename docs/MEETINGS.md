# Meetings

Suniye records a call or a meeting in the room. It writes the transcript while the meeting records, and the summary after the recording stops. Capture and transcription run on the Mac. The summary runs on the Mac unless you choose a hosted summary model.

## Privacy

- No audio leaves the Mac.
- No transcript, notes or summary leaves the Mac while **Summary model** is Automatic, **Command line access** is off and **Save a copy as Markdown** is off, the defaults.
- With **Save a copy as Markdown** on, each summarized meeting is a Markdown file in the folder that you chose: its summary, notes, transcript and the names of its attendees (a name can be an email address). A synced folder (iCloud Drive, Dropbox and others) sends these files to that service. Turning it on saves every summarized meeting at once.
- A hosted summary model (ChatGPT or an API endpoint) gets your meeting transcripts, notes, summaries, titles and dates, and your questions, to write summaries and to answer your questions, also during a recording. Its sheet says this before you agree. Users who agreed to the earlier text are not asked again.
- With **Command line access** on, a coding agent or a script that runs the `suniye` command can read meeting text, and an agent sends what it reads to its own service. See [CLI.md](CLI.md).
- With **Summary model** set to ChatGPT or API endpoint, the transcript text and your notes go to that service after each meeting, to write the summary. See [Summary model](#summary-model).
- The calendar stays on the Mac: Suniye reads it through EventKit and sends no event anywhere. A Markdown copy in a synced folder holds the attendee names of the linked event. A meeting record keeps a copy of its event (title, times, people, call link). A hosted summary model gets the titles and dates of meetings and the first name of the other person of a 1:1 meeting (of a person with no name, the part of the email address before "@"), which can come from events.
- The audio stays on the Mac until the transcript is ready, or up to 30 days when you choose it (see [Meeting audio](#meeting-audio)).
- Transcripts stay until you delete them, or for the period that **Keep transcripts** says (see [Meeting transcripts](#meeting-transcripts)).
- Anonymous counts go to analytics when that setting is on: how a recording starts and stops, whether it continues a meeting from the menu or from a call that came back, its length in whole minutes, the tracks, whether the transcript and the summary worked, the speech model, the number of transcript lines and summary parts, the times, whether the live transcript ran or why not, its line count, whether the Transcript tab showed during the recording, the number of transcript chunks that a dictation stopped, the kind of summary model (never a model name or an address), the kind of a summary failure, the result of a ChatGPT sign-in, which call card closes and how, the part of a meeting's text that you edit (title, transcript or summary, once for each part in a visit of the page), the first play of its audio in a visit, when you check an action item and where, when you move a meeting to the Trash or restore it, when a meeting joins a folder (by you or by its series), when you import audio or a transcript, when you open the page of a person, when you open a follow-up email in the email app, and for an Ask the kind of model (if any), the kind of request, its scope (one meeting, a person, a company, a folder or all meetings), how it ended, the kind of a failure and its time (never the question or the answer). The [privacy page](https://suniye.app/privacy) lists them.

## Tracks

| Track | Source | Needs |
|---|---|---|
| You | The microphone that dictation uses | Microphone access |
| Them | The sound of every other app on the Mac | macOS 14.4 or later, and System Audio Recording access (macOS asks at the first recording) |

- Other sounds that play on the Mac go into "Them" too: music, videos, notification sounds.
- At the first recording, "You" records while macOS asks for System Audio Recording access. "Them" starts when you allow it, and has silence up to then.
- A track that stops giving audio starts again by itself, for example after another app changes the sample rate of the microphone, or when macOS restarts its audio service. The gap is silence. While a track cannot start, for example with no microphone connected, and for about a second after the call track stopped giving audio, the meeting page shows a warning triangle at "You" or "Them", and Suniye tries again a second after each failed start. When the meeting page is not on screen in Suniye, a toast says "The microphone stopped" or "Call audio stopped" once.
- On macOS 26, an app whose sound is late once, for example on a busy Mac, can be silent in "Them" until it starts its sound again. So while "Them" is fully silent and another app plays, Suniye opens its recording device again: 1 s after the last sound, and then after 2, 4, 8 and at most 10 s more. What the app played up to then is not in the recording. While another app still has sound in "Them", Suniye cannot see that one app went silent.
- The mute button of the call app does not mute Suniye. When you mute yourself in the call, Suniye still records your microphone.
- **Mute Microphone** (the microphone button on the pill, between Pause and Stop, and on the meeting page) makes the "You" track record silence. "Them" keeps recording. It does not mute the call app: the call still hears you.
  - The pill shows a crossed microphone in place of the meter, the meeting page shows "You muted", and the transcript shows the line "Microphone muted" at that time.
  - A second click ends the mute. The mute also ends when the meeting stops.
  - A dictation during a mute works, and the mute stays on after it.
- When "You" has no speech for 3 minutes of recorded audio while the recorded call goes on, and the call app records from one other microphone, "You" moves to that microphone. The card "Switched to …" shows for 20 s with **Undo**, which moves "You" back to the microphone of the recording's start. When "You" also had no sound in those 3 minutes, the card "No sound from …" asks first, with **Switch** and **Not Now**. Undo and Not Now end this for the recording. The dictation microphone setting does not change. The count starts again after speech, a mute, a dictation or a device change.
- During a Suniye dictation, the "You" track records silence: the dictated words do not go into the meeting. The call app still sends your voice to the call unless you mute it there. The transcript shows one line at that time with the length of the silence, for example "Dictation, 14 s". A dictation during a mute adds no line. When the mute ends during a dictation, the dictation line starts at the unmute.
- On macOS before 14.4, Suniye records the microphone only, and the transcript has no speaker labels.
- On speakers, the microphone also hears the call. Suniye removes "You" lines that repeat a "Them" line. Headphones give the best transcript.

## Start

- Menu bar: **Record Meeting**.
- Meetings page: **Record Meeting**.
- Meetings page: **Import…** or a dropped audio or transcript file (see [Import](#import)).
- A call (see [Calls](#calls)).
- An event of the calendar: **Join and Record** or **Record** (see [Calendar](#calendar)).
- A finished meeting: **Continue Recording** (see [Continue Recording](#continue-recording)).

Suniye does not tell the other people in a call that you record it. Some places need the consent of every person in a call: you are responsible for telling them.

## Import

- Meetings page: **Import…** opens a panel for one audio or transcript file. A file dropped on the Meetings page does the same; of a drop of several files, Suniye imports the first one.
- A file with the extension `vtt`, `srt`, `txt`, `md` or `markdown`, or another plain-text file (read as `txt`), is a transcript (see [Transcript files](#transcript-files)). Every other file is audio.
- Audio: any format that macOS reads: MP3, M4A, WAV, AIFF and others. The file must have at least 8 kHz audio and be 4 hours or shorter.
- Suniye mixes all channels of the file into one "You" track at 16 kHz, then writes the transcript on the Mac with the transcript model, as after a recording. The file stays as it is; Suniye keeps no copy of it.
- A card for each import shows "Preparing interview.m4a…", then "interview.m4a: waiting for another transcript…" while another transcript is written or a meeting records, then "Transcribing interview.m4a…" with the minutes done.
- **Cancel** on the card ends the import, at each step. The meeting joins the list only when its transcript is done, so a Cancel or a failure removes nothing from your meetings.
- When the transcript is done, the meeting is on the list with the file name as its title until the summary gives one. Its date is the file's creation date, else its modification date. It has one track, so its transcript has no speaker names.
- **Keep meeting audio** applies to the converted track from the meeting's date: with **7 Days**, a file from last month keeps no audio. The audio is a copy of a file that you still have.
- **Keep transcripts** counts from the day of the import, not from the file's date: the transcript is new.
- A file that cannot be imported shows a toast "Couldn’t import “interview.m4a”" with the cause: "Suniye can’t read audio from this file.", "The file has no audio.", "The file is longer than 4 hours.", "Your Mac doesn’t have enough free space." (Suniye needs twice the size of the 16 kHz track), or the error of the transcript model.
- An import that a quit stopped is gone at the next launch.

### Transcript files

| File | What Suniye reads |
|---|---|
| WebVTT (`.vtt`: Zoom, Teams) | Each cue: its start and end, its text, and the speaker from `<v Name>`, else from a "Name: " start. Tags, `NOTE`, `STYLE` and `REGION` blocks are not read. |
| SubRip (`.srt`, also Otter) | Each cue: its start and end and its text. A "Name: " start names the speaker of the cue and of the cues after it, up to the next name. |
| Otter text (`.txt`) | "Name  0:16" rows, each with the text rows after it. The "Transcribed by https://otter.ai" row is not read. |
| Timed text (`.txt`, `.md`, `.markdown`) | "Name [00:05]: text", "[00:05] Name: text" and "[00:05] text" rows. A row with no time joins the line before it. In Markdown, heading and list marks are removed, and the bold and italic marks of the time and the name. A heading, a code fence or a rule with no time is not read. |

- A "Name: " start names a speaker only in a file that names its speakers: its first line has such a start, or at least two lines and one line in ten have a speaker. In any other file the start stays in the text: "And a last question: who owns the copy?" names no speaker.
- In a file that names its speakers, a "Name: " start in a cue names a speaker when the name has 1 to 4 words, at most 40 characters, and no "?". A word may end in "." only as an initial or a title ("Priya S.", "Dr. Priya Shah"); a "." inside a word is allowed ("priya.shah"). "Note: the price holds" reads as the speaker "Note".
- In timed text of such a file, "[00:05] We have three options: ship or wait." reads as the speaker "We have three options".
- Text must be UTF-8, or UTF-16 with a byte order mark.
- A line with no end, or with an end before its start, ends where the next line starts, else 2 s after its start. A line of more than 60 words is stored as lines of at most 60 words: whole sentences, and a longer sentence is cut between words. Each stored line has the time of its line. Copy, Export and the summary join them into one turn.
- The meeting has the file name as its title, without an Otter "_otter_ai" ending, until the summary gives one. Its date is the file's creation date, else its modification date. It lasts until the last line ends.
- The transcript, Copy, Export, the Markdown copy, Ask and the command line show the speaker names of the file. A line with no name in a file with names shows "Speaker". A file with no names shows no names. A calendar event link does not change the names.
- The meeting has no audio: no play and no **Transcribe Again…**. Suniye runs no transcript model. The summary runs as after a recording; a file with fewer than 25 words gets no summary.
- Ask: the model reads the names. The search in a long meeting and in **Ask your meetings**, and the times of an answer, use the spoken text only, so "What did Priya say?" can find no lines.
- A file that cannot be imported shows the toast with "Suniye couldn’t find a transcript with times in this file." (no timed line, text that is not UTF-8 or UTF-16, or a file larger than 32 MB) or "The file is longer than 4 hours." (the last line ends after 4 hours).
- Not read: Granola CSV and text without times.

## Calls

Suniye finds a call from the apps that hold the microphone:

| App | A call after |
|---|---|
| Zoom, Microsoft Teams, FaceTime, Slack, Webex, Discord, WhatsApp, Skype, Telegram | 2 s |
| A browser whose window title names Google Meet, Zoom, Microsoft Teams, Webex, Jitsi or Whereby | 2 s |
| Any other browser | 20 s, and only the offer, never an automatic start |

**Settings → Meetings → When a call starts**:

- **Ask** (default): a card asks "Record this Zoom call?", or "Record Weekly product sync?" when the call belongs to a calendar event. It closes after 20 s. Its ··· menu has **Never Ask for Zoom** and **Meeting Settings…**.
- **Record Automatically**: the recording starts, and the card shows **Cancel** for 5 s. Cancel deletes the recording. When the recording took the notes of a calendar event, the event and its notes stay. A call that continues a meeting of the same calendar event (see below) shows no card. When the call lets go of the microphone before the recording starts, nothing records and no alert shows.
- **Do Nothing**: no offer and no automatic start. A meeting that records still follows its call: the call-ended card and the no-sound warning work as with the other choices.

**Never ask for** lists the apps that get no offer and no automatic start.

A call ends when the call app releases the microphone, or holds it with its audio output off for 2 minutes. Then a card shows:

- A recording that started by itself: "Recording stops in 30 s." with **Stop Now** and **Keep Recording**. With no click, it stops after 30 s. It keeps at most a few seconds after the call ended. A call that leaves the microphone during a dictation counts as ended when the dictation ends.
- A recording that you started: "Suniye is still recording." with **Stop Recording** and **Keep Recording**. The recording goes on until you choose. **Stop Recording** stops it at that moment and keeps the talk after the call.

When a call starts while a meeting records and its call goes on, the card asks "Record this Microsoft Teams call?" (or names its event), "This stops the recording of Weekly product sync.", with **Stop and Record** and **Keep Recording**, and no ··· menu. It asks also with **Record Automatically**, and does not show with **Do Nothing**. **Stop and Record** stops the recording, which gets its transcript and summary, and records the new call. The new recording links to the event that the card names, or to none. When the new recording cannot start, a call that waited for the stop gets its card.

A call that starts while a meeting starts waits for the start. Then it gets the card above, the recording follows it, or, when the start failed, it gets its own card or recording. Two calls that start together with **Record Automatically** record one; the other asks with **Stop and Record**. A call that starts while a meeting stops waits for the stop, and then gets its card or its recording.

A recording that starts for a calendar event with a call link (from the reminder, Coming up, the event page or the menu bar) follows only a call of the event's call service, such as Zoom for a Zoom link, or a call in a browser. Another call asks with **Stop and Record**, as above.

When the call that ended comes back while its card shows, the recording follows it and the card closes. The call must be of the same app, a call app or a browser whose window title names a call service, and not for another calendar event, by the rules below. The audio between the end and the return stays in the meeting.

When a call starts while the call-ended card of another call shows, the recording does not follow the new call, and the new call's card (or its automatic start) waits until the recording stops. When more than one call waits, only the newest gets its card or its recording. **Keep Recording** makes the recording follow the newest of these calls instead, and no card shows for them. A stop for a full disk, a write error or a quit shows no card for them. After a stop for sleep, the newest of these calls gets its card or its recording after the wake, unless the recording was paused (see [Stop](#stop)).

A recording that stopped because its call ended (the countdown, **Stop Now** or **Stop Recording**) continues when the same call comes back:

- The call is of the same app, a call app or a browser whose window title names a call service.
- It starts 2 minutes or less after the end of the meeting: when Suniye sees the call, or when the offer card shows, the click on **Record**.
- It is not for another calendar event. The event of the meeting counts while it runs, also when the next event starts nearer. Two events back to back stay two meetings. Another event that has not started counts only when the call app runs its call link: a call that runs late into lunch is not for lunch.
- The transcript of the meeting is finished. A summary that runs stops, and one summary covers both parts after the stop.

With **Record Automatically** and the same event, the meeting continues with no card. In two cases the offer card shows, also with **Record Automatically**, and **Record** continues the meeting:

- Neither call has an event: two calls of one app back to back could be two meetings.
- The meeting has an event and the call has none, for example because the event has ended: meetings often run late.

With **Record Automatically**, when nobody answers this card in 20 s, the call gets a new meeting with no event. With **Ask**, the card closes and nothing records.

With **Ask**, **Record** on the offer card continues the meeting. When the call lets go of the microphone before the recording starts, nothing records and the meeting does not change. When the meeting cannot continue, for example because some of its audio is missing, the call gets a new meeting. Every other stop, another recording, a sleep and a quit end this.

Call detection reads the Core Audio process list. It reads nothing while no input device runs, nothing during a dictation, every second while an app waits for its delay or a call waits for a start or a stop, and every 5 s otherwise. It opens no audio device.

### No sound from the call

When the "Them" track of a recording that follows a call gets no sound (below about -60 dBFS) for 2 minutes while the meeting is not paused, a banner shows above the tabs of the meeting page, and the pill shows a warning triangle in place of the level meter or the crossed microphone:

- The track had sound before: "Call audio stopped", "No sound from the call since 00:08." with the recorded time from which no sound came (after **Resume**, the time when the call audio started again), and **Restart Call Audio**.
- The track never had sound: "No sound from the call for 2 minutes", "If people are talking, Suniye may need permission to record system audio.", and **Open System Settings**, which opens Screen & System Audio Recording.

When the meeting page is not on screen in Suniye, a toast with the recorded time shows too: "Call audio stopped" with **Restart Call Audio**, or "No sound from the call" with **Open Meeting**.

The recording goes on. The banner goes when sound comes back, or when the call audio starts again after **Restart Call Audio**. It can show with the call-ended card.

## Calendar

Suniye reads the calendar accounts of the Mac (iCloud, Google, Exchange and the others in Calendar) through EventKit. It needs full calendar access: macOS asks at **Connect Calendar**. It reads no account by its own sign-in.

**Settings → Meetings**:

- **Calendar**: **Connect Calendar**, then "N calendars". The Calendars sheet lists the calendars by account, with a checkbox for each, and **Stop Using Calendar**. When macOS has access off, the row shows **Open System Settings**.
- **Remind me before meetings** (on): a card shows 1 minute before an event with other people or a call link.
- **Show next meeting in menu bar** (off): "Weekly product sync · in 12 min" next to the icon.

The Meetings page shows "Connect your calendar" once, with **Connect Calendar** and **Not Now**. When access is off in System Settings, it shows "Suniye can’t read your calendar" with **Open System Settings**.

Suniye reads the calendar at launch, every 30 s, and when Calendar reports a change. It reads today and tomorrow, and leaves out all-day events, events that you declined and canceled events.

### Coming up

- Above the search field, while the field is empty: the events of today and tomorrow that did not end, 3 at most, then **Show All · N**. Tomorrow's events are under "Tomorrow".
- A row: start time, title, the call service or the place, the other people (3 names, then "+N"), and the length.
- The event that runs, or starts in 5 minutes or less, has a tint, a countdown and **Join and Record** (with a call link) or **Record**. The buttons hide while a meeting records.
- A click on a row opens the event page, or the meeting when the event recorded.

### Event page

- Title, "Today · 2:30 to 3:00 PM · Zoom · in 4 min", and "With" and every other person. The name of a person who has a page opens it (see People).
- Notes: what you type before the meeting is saved in a meeting record with the status "planned". The recording of the event takes that record, so the notes are in the meeting. A planned record with no notes is deleted when its page closes, and at launch, unless it has a follow-up link (below).
- A planned record shows under Coming up while its event shows there. After that, it shows in the meetings list ("Not recorded." when it has no notes line). The `suniye` command does not list planned records.
- An event that does not repeat keeps its notes when it moves to another time.
- "Earlier in this series": the last 5 meetings of the same repeating event, without the meeting of the Last time card.

### Last time

- The event page shows **Last time** and the day of the last meeting, with **Open Meeting**, between the people and the notes.
- The meeting is the follow-up link of the event, else the last recorded meeting of the same repeating event. A meeting in the Trash does not count.
- **Open action items**: the open items of its summary, with checkboxes. A check writes that summary. A checked row stays, struck through, until the page closes.
- **Open questions**: the items of its **Open questions** sections.
- The card shows only when the meeting's summary is written and has open items or open questions.

### Follow-up link

- The ··· menu of the event page: **Link as Follow-up…**, or **Change Follow-up Link…** and **Remove Follow-up Link**. The sheet lists the recorded meetings before the event, newest first; the search field searches titles.
- The link also works for an event that does not repeat. It changes only the meeting of the Last time card, not the summary or the Ask.
- A link to a meeting in the Trash counts again after Restore. A link to a deleted meeting counts as no link.
- A link on an event with no notes goes when the event leaves Coming up. With notes, it stays with the notes.
- The recording of the event does not keep the link.

### Link

- A recording links to an event that runs, or starts in 15 minutes or less. With more than one, for a call, the event whose call link the call app opens wins, then an event with other people or a call link, then an event that runs. Last, the nearest start wins. A recording that you start yourself takes the nearest start.
- Example: Planning runs 10:00 to 11:00 and Standup starts at 11:00, both on Zoom with other people. A Zoom call at 10:50 links to Planning. A Zoom call at 9:57 for a meeting with Bob at 10:00 with no call link links to that meeting, also while a focus block with no other people runs.
- The meeting takes the event's title. A title that you typed stays. A summary title does not replace the event's title.
- The meeting page shows "With" and the other people.
- The ··· menu: **Link to Event…** (or **Link to Another Event…**), **Unlink Event** and **Earlier in This Series**. Link to Event lists the events near the meeting; **Show All of Today** lists the whole day. Unlink gives back "Meeting" or the call name, unless you typed the title.

### Reminder

- 1 minute before an event with other people or a call link: "Weekly product sync", "Starts in 1 min · Zoom", **Join and Record** (or **Record**) and **Not Now**. It stays until an answer, until the event records, or 5 minutes after the start. It closes when the event leaves the calendar or when reminders are turned off.
- In the first minute after the start, it says "Starts now". After that, it says "Started 2 min ago" with the whole minutes that have passed.
- While another card shows, the reminder waits until that card closes, and then shows, until 5 minutes after the start. The "Only a few words were recorded" card is the exception: the reminder takes its place, and that card waits. A "Suniye is still recording" card that comes while the reminder shows waits for the reminder.
- The ··· menu: **Record Without Joining**, **Join Without Recording**, **Don’t Remind for This Event** and **Meeting Settings…**.
- During another recording: "Starts in 1 min · Google Meet. This stops the recording of Weekly product sync." with **Stop, Join and Record** and **Keep Recording**, and no ··· menu. The stopped meeting gets its transcript and summary.
- **Join and Record** opens the call link and starts the recording at once, before the call connects. A meeting that never starts stops after 15 minutes with no speech.
- When the event's call starts, the call card for the event takes the place of its reminder.

### Menu bar

- Today's next event, when the calendar is connected and nothing records: its title, "Today · 2:30 PM · in 12 min", and **Join and Record** or **Record**.

### Speaker names

- In a 1:1 calendar meeting (one other person) with a call track, the first name of the other person replaces "Them": the transcript, Copy, Export, the command line, the summary and an Ask. Group calls keep "Them"; the model of an Ask about one meeting reads "Others".
- An imported transcript keeps the names of its file (see [Transcript files](#transcript-files)).

## Pause

- The pill (**Pause**), the menu bar (**Pause Recording**) or the meeting page (**Pause**). The button then says **Resume** (**Resume Recording** in the menu bar).
- A pause stops both tracks. Talk during the pause is not recorded and is not in the transcript. The audio files hold no paused time, and `meeting.json` keeps each pause with its start and end.
- While paused, the pill shows a pause icon in place of the level meter, the menu bar shows "Paused · 00:30", and the list row shows "Paused". The recorded time does not count.
- A pause closes the cards about the microphone ("Switched to …" and "No sound from …"). The no-sound warning does not count during a pause, and its 2 minutes start again at **Resume**.
- When no track can start again, **Resume** keeps the meeting paused.
- A call that ends during a pause gets its call-ended card. A stop during a pause ends the pause at the end of the meeting.

## Stop

- The pill, the menu bar or the meeting page: **Stop**.
- The call-ended card.
- 15 minutes with no speech on any track. The speech detector checks the audio in 10 s windows. Then a card says "No speech for 15 min" and "Recording stops in 30 s.", with **Stop Now** and **Keep Recording**. With no click, the recording stops after 30 s. **Keep Recording** counts the 15 minutes again from then. Speech during the 30 s closes the card. While the call-ended card counts down to its own stop, no card shows. The card shows over the call-ended card of a recording that you started, and that card comes back after it.
- 4 hours of recorded time.
- Sleep, or a closed lid with no external display. When the screen is unlocked after the wake, a toast says "Recording stopped because the Mac went to sleep", with **Open Meeting**. A call that goes on then gets its card or its recording, as a new meeting: the newest call that waited for the stop, or else the call that the recording followed. A call whose card you closed, the call of a recording that you stopped, and the call of a recording that was paused at the sleep get nothing. A card that asks to record a call closes at the sleep, and its call gets its card or its recording after the unlock, unless the call that the recording followed, or a call that waited for its stop, comes back instead. Call detection does not run from the sleep to the unlock: no card shows and no call starts a recording on the lock screen, so the seconds of the call before the unlock are not recorded. With no password after sleep, this happens at the wake.
- A full disk.
- **Quit Suniye** asks first: "Quitting stops the recording. Finish the transcript when you open Suniye again." A logout, restart or shutdown stops and saves with no question.

After the stop, when the final transcript has fewer than 20 words and the meeting has no notes (notes that Suniye cannot read count as notes), a card says "Only a few words were recorded" with the title and the recorded time, and **Keep Meeting** and **Move to Trash**. With no click, the card closes after 20 s and keeps the meeting. While another card shows, it waits. The count uses the final transcript, not the live lines.

After a quit or a crash, the next launch writes no transcript by itself: it does not load a speech model and run for minutes with no click. A recording that a quit or a crash stopped shows on the list with **Finish Transcript** and **Move to Trash**, and its row has a "Not finished" tag and its first saved line, or "No transcript yet." when no line was saved. A transcript that a quit or a crash cut short shows **Finish Transcript**.

When Suniye cannot write the record of a meeting, for example on a full disk, the page keeps the change: the end time, the status or the title. The next record write of any meeting saves it, and so does a quit. A crash before then loses it, and the next launch shows the meeting with **Finish Transcript**. At a quit, Suniye also tries each failed save of a title, notes or a transcript edit once more. When that fails again, the quit goes on.

## Continue Recording

**Continue Recording**, in the ··· menu of a meeting and in the context menu of its row, records new audio into the meeting.

- It shows for a recorded meeting whose transcript is finished and kept, and that is not in the Trash. It is off while a meeting records or starts, while a transcript of the meeting is written, and while **Regenerate** runs for it.
- The start ends every text edit and saves it, and stops the summary work, as **Move to Trash** does. A failure shows "Couldn’t start the recording" with the cause, and the meeting does not change.
- The recording records the tracks that the meeting has, and follows a call as **Record Meeting** does. An imported audio file has one track: the recording records the microphone only.
- The page shows "Recording continues this meeting." The timer goes on from the recorded time of the meeting. The no-speech card and the 4-hour limit count this recording only. When the files keep earlier audio, the recording also stops a minute before a file reaches 37 hours, the most that a WAV header can count.
- The Transcript tab and the pill show the earlier lines, then the new ones. Ask while recording reads both.
- After the stop, the transcript is written for the new audio only. The earlier lines stay as they were, also your edits, and the new lines follow them.
- A meeting with a summary keeps it, and no summary runs: the Summary tab shows "The transcript changed after this summary." with **Regenerate**. A meeting with no summary gets one, as after a first recording.
- The meeting length leaves out the time between the end and the continuation. Line times count from the meeting start and include that time.
- When the audio of every track is on the Mac, the new audio goes at the end of the same files: **Play** and **Transcribe Again** cover the whole meeting. When no audio is left, the new audio goes in new files: the meeting has no player, no times to click and no **Transcribe Again**. When only some files are left: "Some of this meeting’s audio is missing, so Suniye can’t add to it."
- A meeting that stopped at a call end loses the talk after that end from its files, and an Ask answer that read that talk.
- After a quit or a crash, **Finish Transcript** writes the new part and keeps the earlier lines.

## Transcript

- While the meeting records, the meeting page has two tabs: **Notes** (first) and **Transcript**. The Transcript tab shows the lines a few seconds after the speech, with "You" and "Them". It follows new lines while it is scrolled to the end. The lines have no copy, edit, player or time links until the meeting ends.
- A shown line never changes, moves or goes during the call. It waits until no earlier line can come and no more words can join it. While one track has failed or still starts, the other track holds back its last second of audio. When the call plays on speakers, a "You" line also waits until the "Them" lines near it are written; a "You" line that repeats them (the microphone heard the call) never shows.
- The words of a dictation are not in the transcript: the microphone track gets silence while the dictation records. A line "Dictation, 14 s" shows in its place, after the dictation ends.
- A line "Dictation" or "Microphone muted" cannot be edited, has no time link and is not in Copy Transcript or Export as Markdown.
- Lines are saved as they show. After a quit or a crash, **Finish Transcript** starts after the last saved line.
- When Suniye cannot read the saved lines, the transcript fails and the saved lines stay. A recording shows "Suniye can’t read the transcript." with **Finish Transcript**, an import ends with that cause, and **Transcribe Again** says that the transcript did not change.
- When Suniye cannot read the transcript of a finished meeting, the Transcript tab shows "Suniye can’t read the transcript.", and Ask, the matching lines and the change notices are off. Export fails with that cause, and `suniye meetings show` fails with an unreadable error. Search does not match its lines.
- When the transcript model cannot load at the start, the Transcript tab says "The transcript comes after you stop." with the cause, and the stop tries the model again.
- The pill shows a red dot, the recorded time and one level meter for the louder track. **Settings → Indicator → Show meeting time** (on by default) shows or hides the time. With the pointer over the pill, it shows Pause, Mute Microphone, Stop and Open Notes, and the last 3 lines of the live transcript above it (below it when the pill is at the top of the screen). The lines have no scroll and no copy.
- After the stop, the transcript model writes the rest of the transcript from the audio files: the audio after the last saved line of each track. The meeting page shows "Finishing the transcript…" with the minutes done. Lines shown during the call stay, with two exceptions. The echo filter drops a "You" line when the call moved to speakers. When a recording followed a call, a piece of audio that reaches past the end of the call is written again up to that end, and later pieces go.
- **Settings → Meetings → Transcript model**:
  - **Same as Dictation** (default): the dictation model, on the dictation engine.
  - A model you pick, the dictation model too: it loads on an engine of its own when the meeting starts and unloads after the transcript, so a switch of the dictation model does not change it. Dictation keeps its model. The Mac holds both models in memory for the whole meeting.
  - The meeting uses the transcript model that was set when it started.
- A dictation goes first: from the key-down to the end of the dictation, no piece of audio decodes. Cohere Transcribe, Qwen3-ASR and Apple Speech stop the piece that decodes at the key-down, and it decodes again after the dictation. A sherpa-onnx model (Parakeet and the other downloaded ONNX models) finishes it.
- While a transcript model you picked is loaded, the key-down also warms the dictation model with a short decode of silence. While the transcript model runs, macOS takes back the memory pages of the idle dictation model, and the dictation would wait for them: 44,000 page faults and 100 ms more for a 1 s Parakeet dictation after 20 s of Cohere Transcribe 03-2026. Cohere Transcribe 2 and 2 Nano caused no page faults in the same test. sherpa-onnx models and Cohere Transcribe warm up; Apple Speech and Qwen3-ASR run outside the app.
- One transcript at a time: when two meetings wait for a transcript, the second one starts after the first one ends, with the transcript model that was set when it was asked for. Until then its page shows "Waiting for another transcript…". A meeting that starts while another transcript is written shows its live lines after that transcript ends. A transcript asked for during a recording (Finish Transcript, Transcribe Again) starts after that recording's transcript.
- Picking a model that is not on the Mac downloads it. It becomes the transcript model when the download is done.
- When the transcript model is not on the Mac at the stop, the meeting shows that cause and **Finish Transcript**.
- The audio goes to the model in pieces of 6 to 12 s, cut at pauses. From the moment the call plays on speakers, the "You" pieces are 2 to 12 s, so a reply right after the call's echo is not dropped with it.
- The text of a piece is divided at each pause of 0.5 s or more. The place is an estimate: the word that has the same share of the text before it as the pause has of the sound. A reply in that pause shows between the two parts. Parts of one piece with no line of the other side between them are one line. The echo rule checks each part by itself.
- The time of a line is the time of its first sound.
- The audio files go when the transcript is final, or later when you keep them (see [Meeting audio](#meeting-audio)).

Measured on 14 Nov 2026 with one hour of a real meeting: AMI Meeting Corpus IN1016, 60.1 min, 4 people in a room. "You" is one person's headset and "Them" the other three; each headset is silent outside its speaker's annotated speech. The dictation model is Parakeet TDT 0.6B v3. The pieces were 2 to 12 s.

Limits of this measurement: one meeting, in English, with four speakers; each track holds only its own speakers' speech; talk that overlaps in the Them track counts as errors.

| Transcript model | Pass for 60.1 min | Load | Peak memory of the app | One 6 s dictation: alone → during the pass | Word error rate |
|---|---|---|---|---|---|
| Parakeet TDT 0.6B v3 (Same as dictation) | 5.4 min (9% of the meeting length) | none: already loaded | 1.85 GB | 488 ms → 406 ms | 33.1% |
| Qwen3-ASR 1.7B | 12.6 min (21% of the meeting length) | 17.8 s | 1.64 GB app + 2.85 GB helper | 361 ms → 358 ms (at most 368) | 18.8% |
| Apple Speech | 2.8 min (5% of the meeting length) | 0.2 s | 1.85 GB | 367 ms → 329 ms (at most 489) | 22.6% |

- Peak memory is the whole app with the dictation model loaded (about 1.8 GB). Apple Speech runs in a macOS service, so its model is not in the app's number. Qwen3-ASR runs in its llama-server helper; the helper's number includes its mapped model file (measured on 5 minutes of the same audio).
- The dictation column for a model other than the dictation model is the median of 4 dictations during the pass, with the hold from the key-down (measured on 15 minutes of the same meeting for Qwen3-ASR). Before the hold, a 6 s dictation took 546 to 761 ms beside Qwen3-ASR.
- The longest piece of audio decodes in 2.55 s on Qwen3-ASR and 0.52 s on Apple Speech, so the piece in flight at the key-down ends while you speak.
- Word error rate: each track against the AMI reference words, lowercase, with no punctuation, no filler words and digits as words. Overlapping talk in the Them track counts as errors.

Measured on an M5 on 8 Dec 2026 (GPU rows: 11 Dec 2026) with the same meeting by `testMeetingPass` in `SuniyeTests/ASRModelComparisonTests.swift`. It writes the tracks to a temporary meeting as the app records them and runs the app's transcript pass (see `evals/README.md`). The pieces were 2 to 12 s. Its word error rate comes from `evals/asr-compare/score.py`, so compare it only inside this table.

| Transcript model | Pass for 60.1 min | Load | Memory the model adds | Word error rate |
|---|---|---|---|---|
| Parakeet TDT 0.6B v3 (Same as dictation) | 2.6 min (4% of the meeting length) | none: already loaded | not measured | 33.6% |
| Cohere Transcribe 2, ONNX | 5.8 min (10% of the meeting length) | 5.3 s | 3.38 GB | 21.7% |
| Cohere Transcribe 2 Nano, ONNX | 2.5 min (4% of the meeting length) | 0.9 s | 0.75 GB | 22.2% |
| Cohere Transcribe 2, GPU | 1.4 min (2% of the meeting length) | 0.5 s | not measured | 21.8% |
| Cohere Transcribe 2 Nano, GPU | 0.6 min (1% of the meeting length) | 0.1 s | not measured | 22.1% |

- Cohere runs on the GPU with cohere-metal on a Mac with an M3 or later and macOS 26 or later, and with ONNX Runtime on the CPU on other Macs.
- Three passes of Cohere Transcribe 2 on the GPU took 1.2, 1.4 and 1.5 min, with the same text. The table shows the middle one.
- Memory the model adds: the peak footprint of the test process minus its footprint with the dictation model loaded. With Parakeet and with Cohere on the GPU, the pass stays below the peak of the dictation model's load, so their memory is not measured. Cohere on the GPU reads its weights from the model file that it maps into memory, which macOS can free and read again; on 200 LibriSpeech clips it adds 0.19 GB (Nano) and 0.22 GB (2.0) to the footprint.
- With ONNX, Cohere decodes each piece greedily. A piece whose text reaches 2 tokens per 80 ms of audio before it ends is decoded again with a 4-beam search. If no beam text ends within that limit, the piece gives no text. In this meeting, that happens once: Nano on a 6.5 s piece of overlapping talk in the Them track.
- On the GPU, a piece is also decoded again with a 4-beam search when its greedy text repeats a phrase of 1 to 4 words 8 or more times in a row. When the beam text fails too, the piece is cut at its quietest point near the middle, and each half whose greedy text passes keeps its text.

## Meeting audio

**Settings → Meetings → Keep meeting audio**:

- **Until the Transcript Is Ready** (default): the audio goes when the transcript is final.
- **7 Days** or **30 Days**: the audio goes that long after the end of the meeting.
- **Keep transcripts** deletes the audio with the transcript, also before this time.

Suniye checks at launch, after each transcript and after each import, with no timer. A change of the setting applies at the next check, so a wrong click deletes nothing at once. A meeting with no finished transcript keeps its audio for **Finish Transcript**, and the meeting whose audio plays keeps it until the next check. An open player that does not play closes, and the audio goes. A meeting in the Trash keeps its audio as this setting says. **Empty Trash** and **Delete Immediately** delete the audio at once.

### Play

While the audio is on the Mac, covers the whole meeting, the transcript is finished and **Keep meeting audio** still keeps the audio, the Transcript tab has a player above the lines: play or pause, a position bar, and the time as the lines show it.

- A click on the time of a line plays from there. Space plays and pauses while no text that you can edit has the keyboard.
- The lines that play get a light band: two lines when two people talk at once, and between lines the line that started last. The transcript scrolls to the band until you scroll; play, a click on a time or a move of the position bar starts it again.
- The playback pauses when you open another tab or start a dictation, and it does not start again by itself. It stops when you leave the meeting page, when a recording starts and when you move the meeting to the Trash. Play is off while a meeting or a dictation records.
- A player that is open stays until you leave the page, a recording starts or the next check, also when **Keep meeting audio** no longer keeps the audio.
- The audio files hold no paused time: the playback goes from the moment of a pause to the moment of the resume, and the time jumps by the length of the pause.
- Playback only sends sound to the output and opens no input, so call detection does not see it.

While the audio is on the Mac and covers the whole meeting, **Transcribe Again…** in the meeting's ··· menu writes the transcript again with the current **Transcript model**. Suniye asks first. The current transcript stays until the new one is complete: a failure or a quit keeps it. The notes and the summary stay; **Regenerate** writes the summary again. A new transcript replaces your edits to the transcript; the question says so.

## Meeting transcripts

**Settings → Meetings → Keep transcripts**: **Until You Delete Them** (default), **7 Days**, **30 Days**, **90 Days**, **180 Days** or **1 Year** after the transcript was last written: after the recording, a continued recording, **Finish Transcript** or the import. **Transcribe Again** does not start the time again.

- Past that time, Suniye deletes the transcript, the audio and the last Ask answer of the meeting. The summary and the notes stay. The audio goes also when **Keep meeting audio** keeps it longer, because the audio could write the transcript again.
- It applies to meetings with a finished transcript and summary run: summarized, or with too little speech. A meeting that waits for its summary keeps its transcript, also while the summary model is not downloaded. A meeting whose summary failed keeps its transcript for **Try Again**, unless an earlier summary is on disk and can be read. A meeting in the Trash keeps its transcript; the Trash deletes the whole meeting after 30 days.
- Suniye checks at launch, after each transcript and after each import, with no timer. A meeting whose page is open, whose audio plays, whose transcript or summary is written keeps its transcript until the next check.
- A choice that deletes transcripts now asks first: "Delete 14 transcripts?", "Transcripts written more than 30 days ago are deleted. The summaries and notes stay. The audio of these meetings is deleted too." **Delete Transcripts** deletes them at once; **Cancel** keeps the setting. A choice that deletes none saves with no question. `suniye settings set keep-transcripts` asks nothing and applies at the next check.
- A meeting whose transcript was deleted shows "The transcript was deleted on January 12, 2027." on the Transcript tab, with **Meeting Settings…**, and "The transcript was deleted, so Ask can’t answer about this meeting." in place of the Ask field. Regenerate is off, and no summary line has matching lines. **Ask your meetings** and search skip its transcript. Copy, Export as Markdown and the Markdown copy have no transcript part.
- A summary that failed after a good one (a failed Regenerate) shows the good summary again when the transcript goes.

## Summary

| Model | Needs |
|---|---|
| The local model (Gemma) | The Magic Format local model download, Apple Silicon |
| Apple Intelligence | macOS 26 with Apple Intelligence on |

- Suniye uses the local model when it is installed, and Apple Intelligence only when it is not. This is **Summary model: Automatic**.
- The summary can miss facts. The transcript has all the words.
- The summary of a call says "you" and "they" or "them", also when the model writes the speaker labels "You" and "Them" ("Them will send the deck" becomes "They will send the deck"). The first name of the other person of a 1:1 calendar meeting stays. The lines of your notes, and lines in a language other than English, keep their words.

### Summary model

**Settings → Meetings → Summary model**.

| Choice | Model | Where the text goes |
|---|---|---|
| Automatic (default) | The local model, else Apple Intelligence | Nowhere |
| ChatGPT | Your ChatGPT plan, default GPT-6.1 Sol | OpenAI |
| API endpoint | The Magic Format endpoint and key, with a model ID for summaries | That service |

- A hosted model (ChatGPT, API endpoint) gets the transcripts, your notes, the saved summaries, the titles and dates of the meetings, and your questions about them. It never gets audio.
- Suniye uses a hosted model only after you choose it and agree in its sheet. Automatic never uses one.
- A hosted model writes the summary from the whole transcript in one request, for a meeting up to about 4 hours of talk. A longer one goes to notes on parts first.
- A dictation does not stop a hosted summary.
- A meeting that waits for its summary uses the choice at the time it starts.

ChatGPT:

- **Continue with ChatGPT** opens the browser for Sign in with ChatGPT. Suniye registers itself with your account and keeps the sign-in in the macOS Keychain.
- Summaries use your ChatGPT plan. A Plus plan has one five-hour limit for all apps. **Manage usage** opens ChatGPT Settings → Usage.
- **Model** lists the models of your account.
- **Disconnect** deletes the sign-in from the Mac, asks OpenAI to end it, and sets **Summary model** to Automatic. When OpenAI does not confirm, remove the access in ChatGPT Settings → Security and login → Sign in with ChatGPT.
- A sign-in that you do not use for 30 days ends. Connect again.
- Suniye and Suniye Preview have separate sign-ins.

API endpoint:

- The endpoint and the key are the ones of Magic Format (**Edit Endpoint…**). The model ID is for summaries only.
- You agree for one endpoint host. After a change of the host, open the sheet and agree again.
- A free Gemini API key lets Google use the text to train its models. Use a paid key for meetings.
- A local server (Ollama, LM Studio) with a small context can cut a long transcript with no error, in a summary and in an Ask. Suniye plans a hosted request for a context of 128,000 tokens.

When Suniye cannot read the transcript, a summary or **Regenerate** fails with "Suniye can’t read the transcript." and **Try Again**, and the saved summary stays on disk. No model runs.

When Suniye cannot read the notes, a summary, **Regenerate** and the summary after the final transcript of a recording (also after **Finish Transcript**) fail with "Suniye can’t read the notes." and **Try Again**. The saved summary stays on disk, and no model runs.

The card of a failed summary (except when Suniye cannot read the notes), and the card "Summaries need a model", name only the texts that are not empty: "Your transcript and notes are saved.", "Your transcript is saved." or "Your notes are saved." A transcript that Suniye cannot read counts as none.

When a hosted summary fails, the meeting page shows the cause. Suniye does not switch to another model by itself. **Summarize on this Mac** writes that one summary with the Automatic rule and leaves the setting as it is.

| Cause | Buttons |
|---|---|
| No connection, the service took too long, the service returned an error, the answer was cut short or empty | Try Again, Summarize on this Mac |
| The API key was rejected, the summary model is not set up | Meeting Settings…, Summarize on this Mac |
| Connect ChatGPT again, the account cannot use its plan in Suniye | Meeting Settings…, Summarize on this Mac |
| The ChatGPT plan limit is reached | Manage Usage, Try Again, Summarize on this Mac |

After a plan limit, Suniye sends no new ChatGPT request until you click Try Again, open the ChatGPT sheet, or start Suniye again.

### Measured limits

17 Dec 2026, with `evals/meeting-summary`: synthetic meetings of 45 and 120 minutes, two sets, each with 6 planted facts in talk that is mostly filler, General template. The notes have a heading and 4 typed tasks. Set A says each fact plainly; set B says it in passing. The local model runs on llama.cpp `7e960f40` with the drafter ([LOCAL_GEMMA.md](LOCAL_GEMMA.md)); Apple Intelligence on macOS 27.2.1. "Before" is `7bc79136`, before the summary kept your notes word for word.

| Model | Meeting | Facts in the summary, of 6 (before / after) | Other items (before / after) | Typed tasks word for word, of 4 (before / after) | In their section, of 4 (before / after) | Seconds (before / after) |
|---|---|---|---|---|---|---|
| The local model | A, 45 min | 4 / 4 | 1 / 1 | 4 / 4 | 4 / 4 | 14-22 / 9-18 |
| The local model | A, 120 min | 3 / 3 | 2 / 2 | 4 / 4 | 4 / 4 | 19-30 / 11-25 |
| The local model | B, 45 min | 2 / 2 | 0 / 0 | 4 / 4 | 4 / 4 | 11-13 / 7-12 |
| The local model | B, 120 min | 1 / 1 | 0 / 0 | 4 / 4 | 4 / 4 | 22-26 / 12-25 |
| Apple Intelligence | A, 45 min | 6 / 6 | 7 / 7 | 4 / 4 | 4 / 4 | 18-19 / 19-23 |
| Apple Intelligence | A, 120 min | 6 / 6 | 18 / 18 | 4 / 4 | 4 / 4 | 37-40 / 37 |
| Apple Intelligence | B, 45 min | 5 / 5 | 11 / 11 | 4 / 4 | 4 / 4 | 18-20 / 20-21 |
| Apple Intelligence | B, 120 min | 6 / 6 | 19 / 19 | 4 / 4 | 4 / 4 | 38-40 / 40-43 |

- "Other items" are list items with no whole planted fact: filler talk, or a part of a fact without its key words.
- "In their section" counts the typed tasks under **Action items**.
- The heading of the notes is a summary line in no run.
- Seconds are the range over 2 or 3 runs on a loaded Mac; the ranges of the two versions overlap.
- Hosted models are not measured: they need a user account.
- An Ask on Apple Intelligence fails with "This meeting is too long to ask about." when the notes pass about 4,700 words. This is computed, not measured: the request may use 0.9 × (8,192 − 400) = 7,012 tokens; the rules, the facts about the meeting and the question use about 400, and the transcript lines at least 500; English is about 1.3 tokens a word.

22 Dec 2026, 21 real conversations: 8 public meetings (QMSum, 19 to 96 minutes), 8 written calls, and 5 short talks, General template, context 16,384 tokens.

| Model | Summaries (before / after) | Overview words, median / most |
|---|---|---|
| The local model | 17 / 21 | 33 / 51 |
| Apple Intelligence | 21 / 21 | 46 / 145 |

- "Before" is `0a13235a`: the overview request held the whole template, and the local model failed with "The model stopped before it finished." on 4 conversations of 20 to 96 minutes.

26 Dec 2026, the same 21 conversations as calls, General template. A second model compares each summary with a list of the tasks, two times. "Before" is `da69520f`, before the summary said "you" and "they" in place of the speaker labels.

| Model | Lines with a speaker label (before / after) | Tasks with the right owner (before / after) | Tasks with a wrong owner (before / after) |
|---|---|---|---|
| The local model | 31 / 0 | 28, 26 / 30, 28 | 28, 28 / 16, 15 |
| Apple Intelligence | 38 / 3 | 27, 27 / 30, 30 | 16, 16 / 7, 7 |

- The facts, the tasks and the claims with no support in the transcript are the same before and after: only the words for the speakers change.
- The 3 lines that keep a label are in Hindi and Hinglish.
- The 16 and 15 wrong owners of the local model are tasks that the model gives to the wrong person. The words cannot change them.

18 Dec 2026, memory and time with a transcript, Asks and dictations at the same time, on an Apple M5 with 24 GB and macOS 27.2.1. Dictation model Parakeet TDT 0.6B v3; transcript model Cohere Transcribe 2 on the GPU; the local model on llama-server. A transcript pass over a 60-minute meeting stands in for the live transcript: it decodes the same pieces with the same engine, faster than real time. During the pass, 6 Asks on a 45-minute transcript ran, each with a 5.8 s dictation 2 s after it started. Samples every 250 ms; GB is 1024³ bytes.

| Measure | Models loaded, no recording | During the transcript pass, with Asks and dictations |
|---|---|---|
| App footprint, peak | 1.99 GB | 2.03 GB |
| llama-server footprint, peak | 0.61 GB | 0.69 GB |
| llama-server resident (mapped weights), peak | 3.71 GB | 3.73 GB |
| Mac used memory, peak (14.1 GB before) | 18.3 GB | 19.1 GB |
| Swap | no increase | no increase |
| Dictation of a 5.8 s clip | 0.49-0.84 s | 0.72-1.27 s |

- The dictation goes first: an Ask on the Mac waits while you dictate, and Asks run one at a time.
- The 60-minute pass took 245 s with the Asks and dictations running.

### Templates

- Templates: General, 1:1, Stand-up, Interview, and your own (**Settings → Meetings → Summary templates**).
- **Default template** is **Automatic** at first. Automatic picks Interview or Stand-up by words in the title ("interview"; "stand-up", "standup", "stand up", "daily scrum"), then 1:1 for an event with one other person, else General. The meeting keeps "Automatic", so the pick follows a later link or title change.
- You can rename and edit a built-in template. **Reset to Default** brings back its shipped name and text.
- When you delete the template that is the **Default template**, General is the default again. Automatic stays.
- A template's "## " headings are the sections of the summary. A section named Overview or Summary is a short paragraph; every other section is a list.
- An item that only says that its section has nothing is no item, such as "None.", "No decisions were made.", "No dates or numbers were mentioned." or "No explicit decisions were made in this part of the transcript.". It starts with "no", "none", "nothing", "not" or "n/a", also after "There is", "There are", "There was" or "There were", and every other word is a word of the section's name, of a built-in section, or a word such as "were", "made", "mentioned" or "specified". "No decision about the budget yet", "No agreement was reached on recording all meetings", "No further meetings.", "No future meeting.", "No deadline for the follow-up.", "No further discussion." and "There is no follow-up meeting." stay. "meeting" is an empty word only after "this" or "the": "No decisions were made in this meeting." goes.
  - "No decision was made, but the team meets on Monday" and "No tasks were assigned in this part of the transcript, except Priya will send the contract." stay.
- An item that is the name of a part in the request, such as "2 of 3", is no item. Before ": ", the name goes and the fact stays: "2 of 3: Berlin migration completed on Friday." shows as "Berlin migration completed on Friday.". "2 of 3: Transcript part reference.", "2 of 3: No decisions were made." and "2 of 3:" go. "2 of 5: ..." in a summary of 3 parts and "2 of 3 phones: ..." stay.
- On the Mac, the transcript is read in parts of at most about 4,000 tokens. Apple's model gets each part with a request for at most three items for each section. For an English part, the local model gets a request for at most 10 facts in all, each on its own line after the label of its section, and a rule that a task goes to the person who said they will do it, not to the person who asked for it. With three items for each section, it kept about half as many facts of a long meeting. For a part in another language, it gets the request of Apple's model: with fact lines, it wrote the facts of a Spanish and a Hindi call in English. The model sorts the lines of your notes into the sections. Suniye joins the items in meeting order, your notes first, and drops exact repeats; the model then writes only the title and the paragraph section (Overview or Summary), from the items. The request asks for one paragraph of at most 60 words, and it holds only the template lines about that section: the lines that start with "Under <name>,", and the lines under its heading when another heading comes after them. With the whole template, the local model wrote the whole summary again and stopped at its limit. No last step can drop an item: when the title and the overview fail, the summary has the items with no title and no overview.
- When the local model stops at its output limit in the items reply for a part, the items before the cut stay and the cut last item goes: the text up to the last line break. In a request with three items for each section, a ";" also ends an item. A cut reply that keeps no item fails the summary with "The model stopped before it finished.", also when the other parts gave items. An item that says its section has nothing and an open question that no transcript sentence asks are not kept.
- The built-in sections (Decisions, Action items, Dates and numbers, Open questions) have fixed rules for what goes in them. A template that you wrote or edited goes to each part as a guide to its sections.
- On the Mac, an item under **Open questions** stays only when a transcript sentence asks it. The lines of your notes stay. A hosted model's open questions are not checked.
  - The check looks at the transcript sentences that share the most words with the item. One of them must hold a "?", or in English "whether", "wonder", "the question is", "know if" or "know whether". "whether or not" alone is no question: "We will ship the app whether or not legal approves." does not ask "Will we ship the app?". "We do not know whether or not the vendor renews the contract." asks a question.
  - "We still do not know if the Osaka office needs its own instance." asks a question. "Is the Berlin rollout scheduled for Friday?" does not show when the sentence with most of its words is "The Berlin rollout is scheduled for Friday.", also when "Who owns the Berlin rollout?" comes after it.
  - A question that speech to text writes without "?" and without these words does not show under Open questions.
- The built-in templates have a **Dates and numbers** section for the dates and numbers that fit no other section.
- A template with no list section is summarized by the model in one step, or from notes on the parts when the transcript is long. So is a template so long that a part would hold less than 1,000 tokens of transcript.
- A model on the Mac can write a list where your template asks for a paragraph.
- **Regenerate** (the arrow at the right of the tabs, on the Summary tab) opens the templates; the current one has a checkmark. The menu lists **Automatic** first. The template that you pick writes the summary again, with the model of **Summary model**. Another template also becomes the **Default template**, unless the default is Automatic. A summary that you edited is replaced only after you answer "Replace your edited summary?".
- While the meeting records, **Template:** next to the meters shows the template of its summary, or Automatic. The template that you pick there writes the summary after the stop, and becomes the **Default template**, unless the default is Automatic.

### Your notes in the summary

- The summary keeps each line of your notes word for word. Your lines show in full ink; the lines that the model wrote show lighter.
- The headings of your notes are not lines of the summary. The model reads them with the notes.
- On the Mac, the model lists the lines of your notes under the sections. Each line goes first in the section of the item with its words, in the order of the notes. A line that no item holds goes under **Notes** at the end of the summary.
- A hosted model, and a template with no list section, write the whole summary in one step. The model copies each line into the section where it fits. A line of its summary with the same words as a line of your notes gets your exact words. A line of your notes that the summary does not hold goes under **Notes**.
- A line that you type or change in the summary is yours, and shows in full ink.
- The summary text has no marks for this: Copy, Export and the command line give the text only. `summary-source.json` lists the lines that the model wrote.
- A summary that an older version wrote has no lighter lines.

### Changes after the summary

- When your notes or the transcript change after the summary, the Summary tab shows "Your notes changed after this summary.", "The transcript changed after this summary." or "Your notes and the transcript changed after this summary.".
- **Regenerate** writes the summary again with its template. A summary that you edited is replaced only after you answer "Replace your edited summary?".
- The close button keeps the summary: the notice shows again only after a new change.
- `summary-source.json` keeps a SHA-256 digest of the notes and of the transcript that the summary is up to date with, not their text.

### Action items

- When a model writes the summary, each list item under an **Action items**, **Next steps** or **Next** heading (case ignored) gets a checkbox. The section runs until the next heading of the same or a higher level. General and 1:1 have **Action items**, Stand-up has **Next**, Interview has **Next steps**. A template of yours gets checkboxes when it uses one of these names.
- A saved summary with no checkbox, such as one from before the checkboxes, gets them under these headings when Suniye reads it. All its action items are then open. The file changes with the next check or edit.
- A line that you type as `- [ ] text` is an action item in any section.
- Without such a section, a model adds no checkboxes. The model leaves out an empty section.
- `summary.md` holds the state as GFM tasks: `- [ ] text` is open, `- [x] text` is done. A numbered item keeps its number: `1. [ ] text`. Copy, Export and the command line give the same text.
- A check is no edit of the summary: Regenerate does not ask "Replace your edited summary?" because of it, and a line that the model wrote stays lighter.
- Regenerate keeps the checks. An item of the new summary is done when an item with the same text was done before. The comparison ignores case, diacritics, extra spaces and a final period. A reworded item comes back open.
- Lines with the same text in one summary are one item. A check sets all of them, and a line that you change to the text of an item takes its state.
- Text in a fenced code block is never an item.
- From the click on Regenerate until the new summary is written, the checkboxes of the meeting are off.
- When the summary cannot be read, Regenerate does not replace it: the page shows "Couldn’t write the summary".
- When a save of the summary fails, the page keeps your text until a save works, also after you leave the page. Suniye saves it again when you leave the page and when you quit. Regenerate then asks "Replace your edited summary?". A check from the list that fails to save goes back.

### Open action items

- The button left of the search field on the Meetings page shows what the page lists: **All meetings**, **Open action items**, a folder's name, **People** or **Trash**. Its menu shows the number of open items.
- **Open action items** lists the open items of every meeting, by meeting, newest first, with the meeting's title and day. The search field searches the item text only.
- A click on a checkbox checks the item in its summary. The row stays, struck through, until you leave the list; a second click opens the item again.
- A click on a meeting's title or on an item's text opens the meeting on its Summary tab.
- While a model writes a summary again, and after a new summary failed, the list shows the items of the summary before it, without checkboxes.
- The list keeps its choice while a meeting page is open.

### Reminders

- An open action item shows **Add to Reminders** at its end while the pointer is on it: on the Summary tab, also while the line holds the caret and in the line's context menu, in **Open action items**, and on a person or company page.
- The first click asks for access to Reminders. Without access, the alert "Suniye can’t use Reminders" opens **System Settings › Privacy & Security › Reminders**.
- The reminder goes to the default list for new reminders. Its title is the item text, its notes are "From “<meeting title>”, <day>." It has no due date.
- After the add, the toast "Added to Reminders" has **Open**, which opens the Reminders app. The item shows "In Reminders" at its end.
- On the Summary tab, the button and the label show only where the line leaves room for them next to its text. The line's context menu always has **Add to Reminders**. Only task lines (`- [ ]`) get it.
- Checks follow in both directions. A check in Suniye completes the reminder. A completion in Reminders, on any device, checks the item when Suniye next reads Reminders: when Reminders changes, when the app becomes active and at launch. The side that changed since the last sync sets the other side.
- A reminder that you delete: the item loses "In Reminders" and keeps its check. A reworded item loses its link at the next sync, and its old reminder stays in Reminders.
- While Suniye cannot read Reminders or the summary, or the summary has text that is not saved yet, nothing changes, and the links stay.
- A meeting in the Trash does not sync. Move to Trash waits for a Reminders write that runs, and keeps its result. Restore syncs the meeting at once.
- A meeting that the Trash deletes keeps its reminders in Reminders.

### Matching lines

- A lighter line shows a search button when you point to it or put the cursor in it. The button opens **Matching lines**: at most 3 transcript lines, in time order. **Matching lines** is also the first item of the line's context menu.
- Suniye finds the lines on the Mac with a text match. The model does not choose the lines.
  - Apple's language tagger gives the base form of each word, and drops words such as "the", "we" and "to".
  - A transcript line must share 2 words with the summary line, or 1 when the summary line has only 1 word. A word in more than 2 transcript lines, and in more than half of them, does not count.
  - A rare word weighs more than a common word. The shared words must hold at least a quarter of the summary line's weight. The 3 lines with the most weight show.
- A line with no matching transcript lines has no button.
- While the Transcript tab has a player (see [Play](#play)), **Play** and a line's time play the audio from that line on the Transcript tab. Without it, **Play** does not show, and a line's time shows that line in the transcript.
- **Show in Transcript** opens the Transcript tab, marks the matching lines and scrolls to the first one. The mark stays until the audio plays or moves.

## Ask

- A finished meeting's page has **Ask about this meeting** under its tabs. ⌘J puts the cursor in it. Return asks.
- The model of **Summary model** reads the transcript and your notes, and it decides if they answer the question. When they do not, the answer is "This meeting does not say.", or the model says it in its own words, such as "The transcript does not say who approves it." or "The price is not mentioned in the provided transcript." When the model read only a part of the transcript, the page says "No answer found. Suniye read only part of the transcript. Try other words."
- The model also gets the title, the date and the length of the meeting. A model on the Mac also gets the names of the people whom the calendar event invites, up to 20. A hosted model does not get this list.
- In a call whose other people have no name in the transcript, the local model gets a first name for you for two kinds of questions: a general question about your tasks and words or about theirs, such as "What do I have to do?", and a question about who does something, such as "Who sends the deck?". The meeting does not hold this name, for example "Alex". The model reads "What does Alex have to do?", and your lines have the name too. So it keeps your tasks apart from the tasks of the others. In the answer, Suniye changes the name back to "you", and the label "Others" to "they" or "them". For every other question, such as "When do I send the deck?", your lines have the label "User".
- A model on the Mac reads the whole transcript of about 25 minutes of talk. Apple Intelligence on macOS 26 has a smaller context and reads about 10 minutes. Of a longer one it reads the lines that share words with the question, or with search words that it writes for the question, up to about 7 minutes of talk. When no line does, it reads the end of the transcript. So an answer about a long meeting can leave something out. An English question that holds only words that frame it or ask for a report, such as "What did we decide?" or "Summarize this meeting.", is about the whole meeting: a model on the Mac reads the whole transcript for it when it fits the model's context. A hosted model reads the whole transcript when it fits the model's context.
- When the whole transcript does not fit, a question about the whole meeting reads the transcript in 2 parts of about the same size. That holds about 1.5 hours of talk for the local model. For Apple Intelligence it holds about 40 minutes with a context of 8,192 tokens, and about 20 minutes with the 4,096 tokens of macOS 26. The model answers the question about each part, in time order. Only the last part gets your notes. When both parts answer, one more request writes one answer from the answers of the parts, with the time of each fact. The time of a fact in that answer can only be the time of a line that the answer of a part cites. When no part answers, the answer is "This meeting does not say."
- A longer meeting reads the lines that share words with the question, as other questions do: more parts take too long. The question also reads those lines when the reply of a part or of the join holds no complete sentence, or when the answers of the parts do not fit one request together.
- With a model on the Mac, "What did I miss?" and "Catch me up" ask for the main points of the meeting. When the transcript is read in 2 parts, three things are different from the rules above. Suniye asks for the 5 most important points of each part. The two requests hold the title of the meeting, but not the day, the length and the list of invited people: a small model counts them among the points. No request joins the two answers: a small model keeps mostly the points of the first part. The answer lists the points of the first part, then the points of the second part, at most 5 of each: after them, a small model can add wrong tasks.
- A request for the follow-up email of the meeting, such as "Write a follow-up email.", opens the **Follow-up Email** sheet and no Ask runs. See [From the Ask field](#from-the-ask-field).
- When a model on the Mac says that the meeting does not answer the question, Suniye asks it once more with the same lines, and the model first copies the line that comes closest to an answer. When that gives no answer about a long meeting, Suniye asks with other lines that share words with the question. A request that does not fit the model's context does not run. Suniye shows such an answer only when a transcript line or a note behind it shares a word with the question or with the search words, and holds a word that the answer adds to the question. The name of the line's speaker counts as a word of the line. Else the first answer stays. For a question about the whole meeting, such as "What did we decide?", the line or note needs no word of the question. When the model did not read the whole transcript in one request, such a question gets no second request after a refusal. A hosted model never gets one.
- When the model writes the same sentence again directly after it, the answer shows the sentence one time.
- When three or more lines of only a time and a label that names nobody, such as "[00:13] Others", follow the last sentence of an answer, those lines do not show: a small model lists the lines that it used. **Ask your meetings** does the same.
- A sentence of the answer has the time of its transcript line. Sentences next to each other in one list item or paragraph with the same time show it once, after the last one. Click the time to play the audio from that line, or, without the audio, to show the line. Point to the time to read the line.
- Suniye finds that line on the Mac, among the lines that the model read: the line at the model's time when it shares words with the sentence, else the line that shares most of the sentence's words. Such a line shares at least two words, or the only one when the sentence has one; verbs such as "is" and "will" do not count. A date has the same words in its short and its full form: "Fri 8 Jan" and "Friday, January 8th" share "Friday", "8" and "January". A line that holds nearly all the words of the sentence is its line also when the model wrote the time of another line that holds far fewer of them, such as the reply after it. When no line shares its words, such as for an English answer about talk in Hindi, it is the line at the model's time. A fact from your notes, a fact about the meeting itself, such as its date, a line that starts a list, and a sentence with no such line show with no time. When the answer and the line at the model's time are in different languages, a fact from your notes keeps that time, because the line can hold the same fact. A line that is too short to tell its language counts as the language of the talk. The line can also be about something else. A time at which no line starts never shows.
- An answer of a model on the Mac has at most 400 tokens for each request, also in **Ask your meetings**. An answer there to a question that asks for everything has at most 800 for each request. When this limit cuts an answer of the local model, its whole sentences stay and the cut one goes. Apple Intelligence gives no sign of the cut, so its cut sentence shows. A reply with no sentence is a failure: "The model wrote nothing."
- One Ask runs at a time. **Cancel** or Esc stops it. A new Ask of another meeting or of **Ask your meetings** also stops it. A stopped Ask gives its question back to its field, also when you open its page later. A summary and an Ask run on different models; an Ask on the Mac waits while you dictate.
- A long answer scrolls in its card. Some lines of the page above the card stay in view.
- **Copy** copies the answer with its times. **Add to Notes** adds it, under its question, at the end of your notes.
- The page keeps the last answer of each meeting in `answer.json` until the close button or a new Ask. An answer with no sentence, such as "This meeting does not say.", does not come back after Suniye quits or after **Restore** from the Trash. When your notes or the transcript change after it, the page says "Your notes changed after this answer.", "The transcript changed after this answer." or "Your notes and the transcript changed after this answer.", with **Ask Again**.
- When Suniye cannot write or remove `answer.json`, the page says "Couldn’t save this answer." or "Couldn’t remove the last answer.", with **Try Again**.
- A failure shows its cause and its buttons, as a summary failure does: **Try Again**, and **Ask on this Mac** when a hosted model failed and a model on the Mac is ready. **Try Again** asks the question again over the notes and the transcript as they are now, on the model that **Summary model** names at that moment, also when you changed it after the failure, or on the Mac when you chose **Summarize on this Mac** for the meeting. After the recording stops, **Try Again** is off until the final transcript is ready. When that model is not ready, the page shows why no model can answer, as for a new question. **Ask your meetings** does the same.

### Ask your meetings

- The Meetings page has **Ask your meetings** at the bottom. ⌘J puts the cursor in it.
- A question for the open work of people, of a day or of meetings gets a list of the open action items of the saved summaries. No model runs. Examples: "What does Tom have to do this week?", "What is due today?", "What are my action items from the standup?", "Which of last week's action items are still open?". English only.
  - The owner of an item is the name at its start ("Tom will", "Arjun and Tom to", "Lena:", "Will will") or after its last comma ("Write the release note, Tom by Friday"). A list of names after "to", "with", "for", "from" or "between" names no owner: "Send the minutes to Alice, Bob and Carol." "You", "The user" and your first name in the calendar are you. "They" and "Them" are the other person of a call with one other person.
  - The due day of an item is the day that it names, from the day of its meeting: "today", "tomorrow", "by Friday", "Monday the twenty second", "next week". An item has no due day when it names two times ("today or next week", "by Friday and follow up next week"), a day after "before", "after" or "from", a weekday, "today", "tomorrow" or "tonight" right after "about" ("ask Nina about Tuesday at five"), a day directly after a past form ("the report sent on Monday", "the feedback received today", "last Friday"), a date with a year or a range ("March 3-5"), a month date with no "on", "by" or "due" before it ("the December 31st numbers"), or a weekday before a noun ("the Monday sales figures"). "Today's", "this morning's" and "Friday's" name a thing, except after "for", "by" or "on" ("for Friday's review"). A clock time needs a mark such as "5pm", "17:00", "o'clock" or "noon": "cap the price at 10" names no time. For a question about a day, an item with no due day does not show, and neither does an item with a longer due time, such as "this week" for "today". A line counts these items: "3 open items do not give a due day. They can be due today." For a question about today or a later time, a line counts the open items with a due day before today: "2 open items give a due day before today." A question about an owner counts the items that name no owner in the same way: "They can be Tom’s."
  - A question for the coming deadlines gets the open items with a due day from today on, the nearest first: "any deadlines coming up?", "What are my upcoming deadlines?", "When is the next deadline?", "What is due soon?", "What are the deadlines?". "this week" from an earlier meeting shows until the week ends. A line counts the items with a due day before today and the items with no due day. "deadlines this week", "deadlines tomorrow" and "Tom's deadlines on Friday" get the items due in that time from today on. A question that names two people ("my deadlines for Tom") goes to the model. A question about deadlines with a time that is over ("deadlines last week"), with a subject or a meeting ("the deadline for the pricing page", "deadlines from the standup"), or with two times goes to the model. The list holds action items only, not the lines of "Dates and numbers".
  - "from yesterday" and "from the standup" pick the meetings. The times are today, tomorrow, yesterday, this week, next week, last week and a weekday. A question with another time, such as "this morning" or "last month", goes to the model. "What are my open tasks from the Monday meetings?" goes to the model too: "the Monday meetings" can be a weekly meeting. "Monday's meetings" and "from Monday" pick one Monday. A question with "all" or "every" before the work noun, such as "all action items", with a time of meetings, no due time, and no word such as "open", "left", "pending" or "still" gets the list of all action items, the done ones too: "List all action items from last week". If such a question also names a meeting title, it goes to the model. The meetings of a title stay the same when you rename a meeting. A meeting with too little speech for a summary is a meeting of its time, and a line counts it: "No summary was read for 1 meeting." When no meeting is from that time, the page says "You have no meetings from last week.", or "You have no meetings named Standup from yesterday." for a title and a time.
  - The list reads the saved summaries, also of a meeting whose transcript Keep transcripts deleted and of a meeting whose new summary failed. A line counts the picked meetings whose summary was not read: "No summary was read for 1 meeting."
  - While Suniye reads the question, the page shows "Reading your meetings…" with **Cancel**. While the rows load, the answer shows "Reading your meetings…", and you can close the answer.
  - The list shows at most 20 rows, each with the title and day of its meeting and its due day. A day word of an earlier meeting shows its date, as in the lists of one kind: "Tom will send the deck tomorrow" from yesterday shows today's date. Copy uses the same text. Check a row to set the item done. The row stays, struck through, until the answer closes or you leave the page. Click the text of a row to open the summary of its meeting. When a line counts items that the list does not show, **Open action items** opens the full list.
  - An empty list tells what the summaries do not hold: "No open action item of yours in the summaries of 8 meetings says that it is due today." A summary can leave out an item or a due day that the transcript holds.
  - Only a question in one of a few complete forms gets the list, such as "What does Tom have to do this week?", "What is due by Friday?", "my open tasks from the standup" or "What's on my plate?", with each owner, time and meeting title in a fixed place. Any other question goes to the model as below, such as "What do I need to send today?" or "What do I need to do for Tom?". In "What did I promise to do today?" the time can belong to the promise or to the task, so it goes to the model too; "What did I promise today?" gets the list.
- A question about the meetings themselves gets an answer from their titles, starts, lengths and invitations. No model runs. Examples: "How many meetings did I have last week?", "How much time did I spend in meetings in the last 30 days?", "Which meetings did I have yesterday?", "What was my longest call in December?", "Who did I meet in January?". English only.
  - Only a question in one of a few complete forms gets the answer, with "meetings" or "calls", a past form or no verb. A question that names a person, a company, a title or a kind of meeting ("How many calls with Priya?", "how long was the design sync", "how many 1:1s"), "recorded meetings", the calendar, or a present form ("What meetings do I have today?") goes on as below. So does a question with a part of a day ("this morning"), with a weekday before "meeting" or "call" ("Which Monday call was the longest?": it can be a weekly call), with a time for one meeting or call ("How long have I been on the call?": it can be the call that records), with two times, with "recently", or with a time that has its own last day after "since" or before "until now" ("since 1 until 7 January").
  - The time is read as for the lists of one kind below. "since", and "so far", "until now" or "to date" after the time, run it up to today. The time must have begun. The answer reads the finished meetings of the list page with a transcript or a saved summary that started in the time, also imported ones. A meeting that records, or that has no transcript and no saved summary, does not count. A meeting with too little speech for a summary counts, as in the lists of one kind.
  - A count or a list: "5 meetings from last week, 3 h 20 min in all:". A time: "3 h 20 min in 5 meetings from last week:". The longest or shortest: "The longest meetings from December:", with the 3 longest or shortest meetings that have a length, in that order. A folder, person or company page adds "in this folder" or "with Priya Shah". Each meeting row has its title, day, start time and length, and **Open Meeting**, which opens the meeting as the meeting list does. The rows of a count, a list or a time are newest first. The length is the one of the meeting list. A line counts the meetings with no length: "1 meeting has no length."
  - "Who did I meet" lists the names of the invitations of the meetings, the most meetings first: "The invitations of 3 of the 4 meetings from last week list 5 names:", "Priya Shah, 3 meetings". Lines count the meetings with no invitation and the invitations with no other name. The last line is "Invitations do not show who joined." A name in the transcript does not count.
  - When no meeting started in the time, the answer is "No meetings from last week." At most 20 rows show, with "Shows 20 of 41.". The answer shows the titles and invitations as they are now: a rename shows at once. **Copy** copies the text.
- A question for all items of one kind gets a list from the saved summaries. No model runs for it. The kinds are decisions, action items, open questions, and dates and numbers: the sections "Decisions", "Action items", "Next steps", "Next", "Open questions" and "Dates and numbers" of the templates. Action items are also the checkbox items of other sections, as in Open action items. Examples: "What did we decide last week?", "List the action items from January", "Any open questions from December?", "What is still open?", "What did we decide?". English only.
  - Only a question in one of a few complete forms gets the list, in English. A question in another language goes to the model, so the answer keeps its language. A question for a part of a kind, such as "Which risks came up?" or "What money amounts came up?", goes to the model. So does a question for one item or a choice of items, such as "What was the decision?", "What was our biggest decision?" or "What are the most important tasks?", but "Any decision last week?" gets the list. A question for numbers or figures, such as "What numbers came up last week?", also goes to the model, because a summary writes a number that fits another section in that section. So does a question that names the length of its answer, such as "in two sentences". "Dates and numbers" with a time gets the list only with words such as "were mentioned" or "came up", as in "What dates and numbers came up in December?": "the December dates and numbers" can come from a later meeting. "Send" asks for a list only in "send me" or "send us": "Send a follow-up" goes to the model.
  - With a time, the list reads the meetings of that time: the times below, "the last two weeks", and "since yesterday", "since last week" or "since last month" up to today. The time must have begun. For action items, a time that holds today or a weekday needs a past form, "from" or "since": "What did I promise to do today?" and "What did I say I'd do today?" can ask for work that is due, so they go to the model. "Tasks this week" gets the list of open work that is due this week. A weekday before "meetings" or "calls", as in "the Monday meetings", can be a weekly meeting, and a month name after "from", as in "Action items from Jan", can be a person: both go to the model.
  - With no time, or with "recently", "lately" or "so far", the list reads the meetings that a question with no subject reads: those of the last 14 days, and at least the newest 8.
  - "What is still open?" lists the open questions and the action items that are not checked as done. "What changed?" goes to the model: a stand-up has "Done" and a 1:1 has "Updates".
  - "my" and "I", as in "What did I agree to do last week?", keep your action items. "others", "other people" and "they" keep the action items of other people. The owner is read as for open action items, and an item that starts with "They" or "Them" is never yours. A line counts the items that name no owner: "2 action items do not say who does them. They can be yours."
  - The list has a heading, such as "Decisions in the summaries of 5 meetings from last week:". Then each meeting with items, newest first, shows its title as a row with its day and a link to its summary, and below it its items as the summary has them, also in another language. For a question of two kinds, such as "What is still open?", each kind has a row of its own under the title, in the order of the question. An item under two sections shows once. Copy gives the same lines, with a blank line before each title.
  - A list shows at most 400 rows of titles, kind names and items. It stops before the meeting that would pass them, and a line under the heading says so: "Shows the newest 100 of 300 meetings." The second number counts the meetings with items. The newest meeting always shows all its items. The number is fixed, so that a question gives the same list on each Mac.
  - A checked action item ends with "(done)": "Tom will send the invoice (done)." In an item of a meeting of another day, the date takes the place of "tomorrow" and the other day words, as in the request to the model: "Tom will send the contract tomorrow." of Tue 23 Dec is "Tom will send the contract Wed 24 Dec." When no summary of the picked meetings is read, a model answers from the transcripts. Lines count the summaries with no item of the kind and the meetings with no saved summary: "Found none listed in 3 other summaries.", "No summary was read for 1 meeting." These lines go below the list. When no summary has an item, the answer is "Found no listed decisions in the summaries of 5 meetings from last week."
  - With the local model, a question with no subject whose short request (see below) gets "tasks" also gets the list of action items, of the meetings that the model would read. With "still", "open", "left", "yet", "not" or a similar word, only the open items show. English only, and not for a question that names its length or also asks for another kind of content, such as "What are my tasks and open questions?".
  - The list needs no model: it shows also when no model is ready and while a summary runs. With no model ready, the field of a list page still takes a question; a question that the lists and the facts of the meetings do not answer then shows "Answers need a model" and stays in the field. As any new Ask, it stops an Ask that works. While Suniye reads the summaries, the page shows "Reading your meetings…" with **Cancel**.
- A question for the meetings in which a subject came up gets the title and the day of each meeting that holds it. No model runs for it. Examples: "When did we talk about the wedding catering?", "In which meeting did we talk about parking?", "When did we last discuss the kitchen leak?", "When did we talk about the offsite last?", "When was the science fair discussed?", "What day did we discuss the test phones?". English only.
  - A meeting holds the subject when its title, one transcript line or one line of its saved summary holds all words of the subject; the headings and link addresses of a summary do not count. "kitchen cabinets" and "bathroom leak" in two lines of a meeting are no "kitchen leak". A name of the subject must be in the same text: an invited Priya and a line on a wedding are no "Priya's wedding". A title with all words comes first, then the meeting that holds the words most, then the newest. With "last", "most recently", "recently" or "the last time", the newest meeting comes first.
  - The answer is "Meetings that mention the kitchen leak:" ("..., newest first:" with "last"), then one row per meeting, such as "Kitchen leak, Fri 2 Jan 2026". A row opens the summary of its meeting, or, when the meeting has no summary, its transcript at the line with the most words of the subject. Its link shows "Summary" or the time of the line. A row whose meeting holds the words only in its title, and has no summary, opens nothing. At most 5 rows show, and a line under the heading says so: "Shows 5 of 8 meetings.". An edit of a transcript of the meetings clears the answer.
  - A question with a time ("When did we talk about pricing last week?", "this morning", "tonight", "in the morning"), with a word of one letter in its subject ("Project X", "Project 'X'", "Project X's budget", "Plan B", "the R&D budget", "series a funding"; "a" at the start of the subject is no such word), with "and" or "or" in its subject, with a preposition other than "of" in its subject or at its end ("leave with pay" can find "leave without pay", "flights from Paris" can find "flights to Paris"), with "not" or "no" in its subject, with "my", "your", "his", "her", "our" or "their" in its subject ("my laptop" can find "a laptop"; "Priya's laptop" stays), with "latest" or "previous" in its subject, with "again", "before", "earlier", "previously", "first" or "for the first time" at its end or before "discussed" ("When was parking first discussed?"), or for a decision ("In which meeting did we decide the budget?") goes to the model. So do "When was the release planning?" and a "What date" question with a verb in its subject ("What date did we mention the launch would happen?"): they can ask for the date of an event. When no meeting holds the words of the subject together, the model answers, because it can find other words for it; with no model ready, the question goes back to the field.
- "The last meeting", "my latest call" or "the previous standup" (a title) is the newest such meeting, and "the last call with Dana" is the newest one with Dana. Suniye asks it as its page does, with "this meeting" in the question. English only.
  - When that meeting does not answer, no other meeting is read.
  - A question that can mean another meeting gets the rules below: "the last meetings", "since the last meeting", "the last meeting about pricing", "the last meeting yesterday" and "Dana's last meeting", a question that names a second meeting, a question with "before that", "earlier", "previously" or "ago", and a question that names a person of another meeting who is not in the newest one.
- A question about a subject reads only the meetings that hold this subject.
  - The model first writes the topic of the question, such as "Tallinn lease" for "When does the lease in Tallinn start?". When the question is not in English, it writes the topic in the language of the question and in English, because the calls can be in either one. For a question that any meeting can answer, such as "What should I focus on first?", it writes "none". A topic of only time words, such as "26 December" or "Friday", counts as "none" too: a line that says "Friday" does not tell the day of its meeting. English only. When the model refuses this request, writes nothing or takes too long, all meetings stay, or only those with the person or company that the question names (see below). A failure such as a network error ends the Ask.
  - Suniye does not ask for the topic when there is only one meeting, when the question holds no word that can name a subject, such as "What is new?", or when it holds only the name of a person whom an event invites, or of their company, such as "What did Priya say?".
  - Suniye counts the words of the topic, and the people and companies of the question, in each meeting. A word counts more when fewer meetings hold it. A word of the title, or of the people and companies of the event, counts in full. A word that is part of a phrase in the question, such as "price" in "the new price", is no name of Alex Price. A word of the transcript counts one half when one line holds it, two thirds for two lines, three quarters for three. The saved summary counts as one more line, so a question in English can find a call in Hindi.
  - A time in the question, such as "last month" in "What was the churn last month?", counts as one more word: the meetings of that time hold it. It counts at most as much as the most common one of the other words, because a later meeting can tell what happened in that time.
  - The meetings with at least half of the best count stay. When no meeting holds a word of the topic or a name of the question, all meetings stay.
- A question with no subject, person or company, such as "What should I focus on first?" or "What went wrong?", reads the saved summaries of the meetings of the last 14 days, and of at least the newest 8: older ones make old items look current. For a meeting with no saved summary in the request, Suniye adds the lines that the search finds.
  - When the question names a time that limits it (see below), it reads all meetings of that time, and no others.
  - When the time does not limit it, as in "Which problems are still open from last month?", it also reads all others since the start of that time.
  - When it names another time and is no report of it (see below), such as "Did anything slip in October?" or "What went wrong since last month?", it reads the summaries of all meetings, the newest first: the right one can be older. The model finds the time in the dates of the meetings. The same goes for a question in another language, unless its English text names the time (see below).
- A question with no subject that asks for everything, such as "What happened last week?", gets one list item for each meeting that the model reads. With up to eight meetings, an item has the title, the decisions, the tasks with their people, and the important dates and amounts, in at most six short sentences. With more meetings, it has the title and two or three facts.
  - The model first says in one word if the question asks for everything. The local model gets example questions for this, and every other model gets a rule. The question gets the usual short answer when the model refuses this request, writes nothing or takes too long, and when it has only one meeting to read. A failure such as a network error ends the Ask.
  - A question that names the length of its answer, as in "Last week in two sentences" or "Recap of March in 5 bullets", gets this length in place of the items. English only, or the English text of a question in another language (see below).
  - Suniye asks the model for items in the language of the question, also when the summaries are in another one. A small model does not always do so, most often not for a question in Hinglish.
  - The summaries can fill the whole room, and Suniye finds lines only for a meeting with no saved summary.
  - Apple Intelligence gives tasks to the wrong person in a list of several meetings. So for two to eight meetings, no model writes the items: the question gets the decisions and the action items of the saved summaries, but not their "Dates and numbers", as in the lists of one kind above: "Decisions and action items in the summaries of 3 meetings from last week:". English only, and only for a question that asks for everything of a time that Suniye reads ("What happened last week?") or of the newest meetings ("What did I miss?"). The model still writes the items for a question with other words ("What happened late last week?"), with another time ("What happened since yesterday?") or for other content too ("Summary and questions from last week"), and when one of the meetings has no saved summary, a summary with no decision and no action item, or one with a section that the General template does not have: the list would hide the "Updates" of a 1:1, the "Done" of a stand-up, and the "Notes" with your own lines.
  - It also writes facts of one meeting under another in a list of many meetings. So for more than eight, it gets a request for each eight of the newest 30, and the items show as one list.
  - When the items link only some of the meetings that the question asks about, a line below the answer says so: "Covers 20 of 22 meetings."
- A question that asks only for a report of one time, such as "What came up in October?", "Topics from three weeks ago" or "Recap of 3 December", considers only the meetings of that time, within the limits below. The model gets the question without the time: "What came up?". When no meeting is from that time, the page says so without the model: "You have no meetings from 1 – 31 October 2026." For a question in another language, see below.
  - Such a question has one of a few sentence forms: a question ("What came up …", "Was anything promised …"), a request ("Recap of …", "Show me the highlights from …", "The December highlights"), or only the time ("Catch me up on December").
  - In any other question, the time can describe the subject ("What did we decide about the Q3 budget?"), the work can be due then ("Tasks for March", "What are my tasks this quarter?", and on 3 December "Tasks on 3 December"), or a later meeting can hold the answer ("Which tasks from December are done?"). Then the other rules apply.
  - The time can be a day ("3 December", "14/01/2026", "Thursday", "Christmas Eve"), a week ("three weeks ago", "the week of 1 December", "the week starting 14 January"), a month or a part of it ("late March"), a quarter, a half or a year, a range ("between 8 and 12 December", "the last 30 days"), or all days since, after or before such a time.
  - A time with no year is the newest one that has begun. When the words can also mean another year or the next such time, the question is no such report: in February "What did we decide from January to March?", on a Friday "What did we decide on Friday?", and on any day "Topics on Friday".
  - A long name of a month or a weekday, "summary", "decisions" and "happened" can have a typing error.
- A question in German, Spanish, French, Hindi or Hinglish that names one time, such as "Was haben wir im Dezember entschieden?", "¿Qué decidimos el 5 de enero?" or "pichhle mahine kya decide hua?", gets one more short request: the model writes the question in English. When the English text names the same days, by the rules above or with the names of the times below, the rules read the English text as for an English question. An English text with one of the names of the times below and one more time, such as "What happened in December and last week?", names no time. The topic request, the search and the answer get the question as you wrote it, and the answer keeps its language. When the time of the English text limits the meetings and the answer reads only one of them, that meeting's page gets the question without its time: "Was ist passiert?" for "Was ist letzte Woche passiert?". A question that asks nothing without its time ("Und letzte Woche?") and a question with a part of a day ("heute Morgen") keep their words.
  - Suniye finds the time by its own rules, and the English code gives its days. Days, dates with a weekday, weekdays ("letzten Freitag" is "last Friday"), months, "today", "yesterday", "two weeks ago", "since Monday", and this or last week or month.
  - A question has no such time when it names two, or when a word can make it another time: "kal" (yesterday or tomorrow), a future or a limit ("nächste", "hasta", "vor Dezember", "avant"), a part ("Anfang", "la segunda quincena"), "since" next to a relative time ("seit letzter Woche"), a range of days, the week of a day, or a year ("2025", "05/01/26", "el año pasado"). A weekday must be the weekday of its date. A month or a date with no year whose next time is nearer than its last one names no time: in February, "im März". Then the question goes on as you wrote it.
  - An English question gets no request: a question that Apple's language detection reads as English for sure, in Latin letters, with fewer than two Hindi words and no Hindi postposition, has no such time ("What did we decide about the Cinco de Mayo campaign?"). A month name that is also an English word, "3 November", needs a word or a dot of its language, "am 3. November".
  - Most questions in these languages that name a time still read all meetings: the English text has a subject, or the model writes other days.
- When only one meeting matches, for example the only meeting of the library, Suniye asks it as that meeting's page does (see [Ask](#ask)): with the same part of the transcript, your notes, the meeting's title and date (and, for a model on the Mac, its people), and the page's check of the answer. The links open that meeting. When Suniye cannot read its transcript, the model reads its saved summary. When the library holds other meetings, in the time that limits the question if there is one, this answer can get the second request below.
- Else the model reads the saved summaries of the meetings, in the order below, and the transcript lines that the search finds. The summaries go to it without checkboxes, because a small model copies them into its answer: a done action item ends with "(done)". It does not read your notes. The summaries fill at most 60% of the room (all of it when the question asks for everything), and Suniye tries at most 30 of them for the request: a summary that does not fit counts too. The request holds at most 9,000 tokens, also when the model can read more. For a question that asks for everything, a hosted model can read 18,000, because its answer has no limit.
- Suniye finds the lines on the Mac: the lines that share the words of the question or of its topic, with the 2 lines before and the 3 lines after each one. When the topic did not choose the meetings, and for the second request below, the model also writes search words, and these find lines too: a meeting can say "contract" for the "agreement" of the question. A found line that scores less than half of the best one is left out, as in a meeting Ask; it can still be one of the lines around a kept line. Between two lines with the same score, the line of the meeting that comes first in the order below comes first.
- In the summary, the lines and the notes of a meeting of another day than today, the date takes the place of "today", "tonight", "this morning", "this afternoon", "this evening", "tomorrow" and "yesterday", also when only one meeting matches: "Meera brings the badge tomorrow." of Tue 23 Dec is "Meera brings the badge Wed 24 Dec.", "tonight" is "Tue 23 Dec in the evening". The date has its year when it is half a year or more from today. So an answer in February does not say "tomorrow" for a day of December. A weekday or a week keeps its words: a summary does not tell if "Monday" is before or after the meeting. The word stays in a line with a quote, in code marks, before "'s" ("today's meeting"), in "the day after tomorrow" and "the day before yesterday", in a web address or an email address, with a capital letter in the middle of a sentence or in a heading ("the Today show", "## Tomorrow"), and in a meeting that goes on past midnight. A day word of another language, such as "kal" or "morgen", stays.
- Each meeting shows with its title and date. A model on the Mac also gets the names of the people whom the calendar event invites. A hosted model does not get this list, but the speaker labels, the transcripts and the summaries can hold names.
- "today", "yesterday", "this week", "last week", "this month" and "last month" name a time, also in "todays meetings" with no apostrophe. Weeks start on the first day of the week of your calendar settings. The search leaves those words out. Two neighbors joined by "or", "and" or "/" count as one time: "yesterday or today", "last week and this week". Two other ones, as in "from last week to today", name no time, and neither do "since last week" (except for the lists of one kind above), "after yesterday", "changed from yesterday", "up to yesterday", "as of today" and "the last week".
  - A question with no subject, such as "What came up last week?", reads only the meetings of that time. When no meeting is from that time, the page says "You have no meetings from last month." A question has no subject when its other words are only words such as "decide", "summary", "happen", "task", "topic", "open", "meeting" and "call": then the page says so without the model, also when no model is ready. For other words, such as "feedback" in "Any feedback for me last month?", the model decides with the topic. The names of the times are English only. A question in another language reads them in its English text (see above).
  - "today", "this week" and "this month" limit a question only when it asks about the past or for a report, with a word such as "did", "decided", "summary" or "takeaways", for the tasks "from" that time, or for everything, as in "a rundown of today". The same is true for "yesterday or today". A time does not limit a question about work to do, and neither does a time that stands only after "due", as in "What was due last week?": an earlier meeting can have set the work.
  - It does not limit a question about what became of the work of a time, because a later meeting can tell it: "Which tasks from last week are open?", "Did we do yesterday's tasks?"
  - A question with a subject, such as "What was the churn last month?", is not limited to that time: a meeting of this month can say it.
  - When the model reads meetings of the named time and others, it sees "(last month)" after the dates of the first ones, and a rule to answer only from them when the question asks what was said, decided or given as a task in that time.
- A question with no topic that holds the first or last name of a person whom an event invites, or the name of their company, keeps only the meetings with that person or company. With a topic, the name is one more word that counts, because a person can speak in a call that has no event: "What did Priya say about the lease?" A word such as "will", "may" or "can" is a name only with a capital letter and not as the first word: "What did Will say?" names Will, "Who will send the deck?" names no one. A word with no capital letter is no name either when it reads as a verb, an adjective or an adverb, or when it follows a word such as "the", an adjective, a noun or "which": "When do we pay the bill for the hosting?" names no Bill. A word that is only a name, such as "priya", always counts as one. Such a lost name only means that Suniye chooses the meetings as for a question without it.
- Order: the meetings whose title words are at least half in the question without its date words, then the meetings of the named time, then the others; newest first in each. For a question with no subject, the titles do not count.
- Each sentence ends with its source. Sentences next to each other in one list item or paragraph that have the same source show it once, after the last one. A line shows as its meeting, day and time, for example "Weekly product sync · Today · 00:47". Click it to open the meeting at that line. A summary shows as "Weekly product sync · Today · Summary". Click it to open the Summary tab. The title row of a list shows only "Today · Summary", because the title is in the row. A link leaves out the title and the day that its line, or the heading above its list, already has: after "Weekly product sync, Tue 16 Dec 2025. Priya sends the draft." it is "Summary". Each stays when that text also holds the one of another meeting that the model read. A title of one word always stays, because a sentence can hold it by chance: "Design starts on Monday." These rules are for the first link of a run: a link to the meeting of the link directly before it shows only its time or "Summary", for example "07:24". A sentence with no link ends the run, so the next link shows its meeting again. Point to a link to see its meeting and day, and for a line also its text.
- A summary of an older version can hold the speaker labels "You" and "Them" in its sentences. The answers and the lists show pronouns: "Them will email it to You" shows as "They will email it to you". The summary keeps its words.
- Suniye keeps a sentence when its source shares a word with it that the question does not hold: the line with the 3 lines on each side, or a line of the summary, with its heading, that is about the question. The speaker of a line is no such word: "Priya: Let me check." is no source of "Priya sends the contract on Friday." A date is the same words in its short and its full form, with or without the ending of its day number: "on Friday, January 8th" shares "Friday", "January" and "8" with "Fri 8 Jan". A sentence with no link can have its words in the speakers of a meeting, as in the people of its event. A sentence that adds no word to the question, such as "You are not shipping dark mode this quarter.", needs a source that shares any of its words. When the meeting of the number has no such line at the time, the line of another meeting at that time is the source when it shares two such words, and more than the line of each other meeting at that time: a model can copy the number of the example in its rules. A line in another language than the answer is the source at the time of the mark: an English sentence shares no words with its Hindi line. The summary that a mark names is the source of a sentence in another language, with no shared word, and a summary in another language than the question needs no line about the question. The day of its meeting alone is no such source: it does not answer "When are the interviews?". Suniye compares the words unless the chance that the two texts are in one language is less than 1 in 1,000. It always compares them for two texts with letters of another script than Latin, because a Hindi sentence can hold more English words than Hindi ones, and for a text with no word that starts with four small letters, such as "José de la Cruz" or "$900.", because names and numbers tell no language. In a script with no capital letters, such as Hindi, a name looks like every other word and counts as one. In a mark of meeting 1, "1:00:20" is 00:20 when meeting 1 has no line at 1:00:20: a model can write the number twice. A bracket that starts with a meeting number and holds no time, such as "[1 1013]" or "[1 Dates and numbers]", is no mark and does not show. "[1, Dates and numbers]" is the summary of meeting 1. A range, such as "[2 00:47-00:52]", is the line at its start. A mark can name the meeting as its header does: "[Meeting 2]" is the summary of meeting 2, and "[Meeting 2 00:47]" its line. A list item with no bracket is checked with the marks of the next item of its list that has marks, up to the next heading, else with those of the line before the list: a model can mark only the last item, and a mark below the next heading can be the mark of another meeting. An item with a bracket that holds no mark gets no link. A sentence with no bracket that names one meeting by its number, such as "Meeting 8: QA hire. You hire a tester.", is checked with the summary of that meeting, then with the marks of its list for that meeting, and with no other mark. So are the sentences after it on its line, up to a mark of another meeting, but there one line of the summary has to hold two words of the sentence. For a summary that only the bracket of another sentence names, this line also has to hold all numbers of the sentence. For its own meeting it does not: a model writes "January 21" for "January twenty-first". The number of the meeting is no shared word. When no mark has such a source, the sentence links the saved summary of a meeting that a mark names when a line of that summary that is about the question shares more than half of those words and holds all numbers of the sentence: a model can write a time that the meeting does not have after a fact of the summary. Any other sentence shows with no link when it shares two such words with one meeting (its lines, its summary, or its title, day and people), and it, a line of that meeting that shares two of them with the 3 lines on each side, or such a line of the meeting's summary, shares a word with the question, its topic or its search words; else it goes. For a meeting that the sentence names by its number, the words of the question count too: "The vendor demo was in Meeting 1." For a question with no subject, the last part is not checked. Such a sentence links the summary that it names, or that its line names before it, when one line of the summary holds two of its words, or when the sentence only repeats the title, the day and the people of that meeting. When only a time in its bracket names the meeting, this line also has to hold all numbers of the sentence. The bracket of another sentence gives it no link. A sentence about what a named person said gets no link to a line of "Others" that does not name that person. When the answer holds "Your meetings do not say." as a sentence of its own, in any place, it shows only when a linked sentence shares a word with the question, or, for a question that asks for everything, when any sentence has a link. Only the whole sentence is the phrase: "The notes do not say the hour, but the contract ends on Friday." is a fact. A sentence or heading that starts with the phrase and has no link does not show: "Your meetings do not say anything about other features." An item with only the phrase after its label never shows: "Meeting 2: Your meetings do not say." A heading, such as "Decisions:", shows when a sentence after it shows, up to the next heading or line that is no list item. It keeps its own link. "Meeting 3" with a capital M shows as the title of meeting 3, because you do not see the numbers of the prompt: "Meeting 3:" and "Action items from Meeting 3 are:". "The meeting 2 days ago" and "Meeting 3:00" stay.
- When the answer keeps no sentence, is a refusal or is not complete, the model, also a hosted one, gets a second request with the found lines of all meetings alone, at most 2,000 tokens of them. The same goes for the only chosen meeting when its notes leave no room for its transcript. The answer can stand in a meeting that was not chosen, or in a line that no summary holds. A refusal is one sentence that says in other words that the meetings do not hold the answer, such as "The meeting notes do not state who noticed it." Suniye recognizes some of these wordings, in English. The second answer shows when it is complete and no refusal; else the first one stays. After a first answer that is not complete, a refusal shows too. When Suniye finds no line, or only the lines that the model has just read, it sends no second request: the first answer stays, or the page shows why there is none, with Try Again when that can help. A failure such as a network error in the second request ends the Ask.
  - A question that a time limits gets the found lines of the meetings of that time.
  - A question about the last meeting gets none, and neither does a question that has only one meeting to read, in the library or in its time.
- A later meeting can change a fact and name less of the subject: "The lease starts in May now." So after the answer to a question about a subject, Suniye also asks one later meeting, in a request of its own that holds the answer.
  - It is later than the newest meeting that the answer links, and in the time that the question names. It holds a word of the topic that is no name of a person or a company.
  - Of these, Suniye takes the one with the line that shares the most with the question, its topic and the answer. A word counts more the fewer meetings hold it. When the line shares no more than one word that two meetings hold can count, no later meeting is asked.
  - The model reads the lines of this meeting that share these words with at least half of the best score, and the lines around them, at most 2,000 tokens. What it writes shows below the answer, after "Since then:". When no sentence of it has a link, "Since then:" links the line that Suniye chose. After a refusal, a failure or a reply that only copies sentences of the answer, the answer stays as it is.
- The answer stays on the Meetings page until the close button, a new Ask or a quit.
- **Ask All Meetings** under "This meeting does not say.", or under a reply of the model that says the same in its own words, asks the same question here. It shows when a model can answer Ask your meetings.
- With no finished meeting, the page says "No meetings to ask yet." and no model runs. When no summary and no line is found, or the answer keeps no sentence, the page says "No answer found in your meetings. Try other words." When Suniye cannot read its search index, the topic chooses no meetings, and the model reads the summaries only. With no summary, the Ask fails with "Couldn’t search your meetings." and **Try Again**.
- A model answer goes when the transcript or speaker names of a meeting that it read change. An Ask that reads such a meeting stops and gives the question back to the field. A change of the notes or of a summary does not remove the answer: it tells what the meetings said when you asked. A list of open action items stays, and it reads the summaries again at each change.
- The answer and the Ask also go when the finished meetings change: a meeting finishes its transcript, goes to the Trash or comes back from it. The question goes back to the field.
- The field keeps its text when you leave the page. A question that comes back while the field has text waits until the field is empty. A new Ask in the field takes the place of the question that came back.

### While recording

- While a meeting records, **Ask about this meeting so far** is under the notes and the live transcript. ⌘J puts the cursor in it.
- An Ask reads the lines that the live transcript shows when you ask, and your notes. Its times are the times of the live transcript.
- Before the first line of the transcript, and with no notes, the answer is "Nothing is transcribed yet. Ask again in a moment."
- With a model on the Mac, "What did I miss?" and "Catch me up" ask for the main points so far. They read the whole transcript so far when it fits, and the last lines only one time. When the transcript so far is read in 2 parts, Suniye asks for the 5 most important points of each part, as after the meeting.
- With a model on the Mac, a question about this moment, such as "What did they just say?", "What did I just miss?" or "What are we talking about?", reads only the last lines, without your notes: the last line, the lines that start at most 30 seconds before it, and the last line of the others. Suniye knows such a question by its words, in English only.
- For each other question, and when the last lines do not answer it, a model on the Mac reads the transcript so far of up to about 25 minutes of talk, and the last lines a second time, next to the question, when both fit its context. Of a longer meeting it reads the last lines with the lines that share words with the question. A question about the whole meeting, such as "What did we decide so far?", reads the whole transcript so far when it fits, and the last lines a second time when they also fit. When the transcript so far does not fit, it reads it in parts, as after the meeting, with no second time for the last lines. A question about what is said now, such as "What are we talking about?", reads no parts: it reads the last lines with the lines that share words with the question.
- A hosted model gets each question as you wrote it, and no line a second time.
- Click a time to show its line on the Transcript tab. No audio plays while the meeting records. New lines do not scroll the tab until you scroll to its end.
- During the countdown after a call ends, an Ask reads only the lines that end by the call's end.
- A call that goes silent ends where its sound stopped. When the stop cuts the recording there, an Ask that read a later line stops, and its answer goes.
- An Ask that runs at the stop goes on with the lines that it read. While the transcript finishes, the times are plain text and the field takes no question. When the final transcript fails, the Ask and its answer stay, with no field.
- With the final transcript, a time opens its line there. A line that the final transcript does not have keeps its time as plain text. "The transcript changed after this answer." shows when a line that the Ask read is different in the final transcript, or is gone. A line that shows after the Ask comes after the lines that it read, and is no change, also when it ends before one of them. A line that the final pass decodes from a failed part of the audio can come before them: then the note shows.

### Measured answers

22 Dec 2026, with `evals/meeting-summary` ([evals/README.md](../evals/README.md)), on the models of [Measured limits](#measured-limits).

229 questions about 17 meetings of 24 seconds to 64 minutes: 13 calls and talks that we wrote, and 4 public recordings. A second model graded each answer with the whole transcript. It did not know which version wrote the answer. A good answer gets 2 or 3 of 3 points: it is right, but with 2 points it misses an important part or a part is unclear. It can also hold a false claim: the last column counts those.

| Model | Version | Broad question: good answer | Topic or fact: good answer | About the meeting itself: good answer | Text or view: good answer | Not in the meeting: says so | Says "does not say", but the meeting answers | Answers with a false claim |
|---|---|---|---|---|---|---|---|---|
| The local model | v0.0.104 | 13 of 76 | 46 of 90 | 0 of 10 | 1 of 9 | 37 of 44 | 88 of 185 | 12 of 229 |
| The local model | v0.0.106 | 54 of 76 | 78 of 90 | 8 of 10 | 9 of 9 | 32 of 44 | 3 of 185 | 42 of 229 |
| Apple Intelligence | v0.0.104 | 11 of 76 | 43 of 90 | 0 of 10 | 0 of 9 | 37 of 44 | 107 of 185 | 11 of 229 |
| Apple Intelligence | v0.0.106 | 40 of 76 | 67 of 90 | 8 of 10 | 0 of 9 | 34 of 44 | 5 of 185 | 90 of 229 |

- Good answers of v0.0.106 by length, broad questions, then topic or fact:

  | Length | The local model | Apple Intelligence |
  |---|---|---|
  | Up to 5 minutes, 10 meetings | 36 of 43, 53 of 58 | 26 of 43, 47 of 58 |
  | 5 to 25 minutes, 4 meetings | 8 of 15, 19 of 24 | 7 of 15, 16 of 24 |
  | 25 to 64 minutes, 3 meetings | 10 of 18, 6 of 8 | 7 of 18, 4 of 8 |

- Broad questions about long meetings, 27 Dec 2026, the local model: 97 questions about 13 public recordings of 21 to 48 minutes. A second model graded each answer two times. With only the found lines, 36 and 38 answers are good. When a question that holds only words that frame it or ask for a report reads the whole transcript, 64 and 62 are good. Answers with a false claim: 30 and 32 before, 28 and 34 after.
- Broad questions in a long call that still records, 27 Dec 2026, the local model: "What did I miss?", "Catch me up", "What did we decide so far?" and "What is still open?" at minute 35 to 52 of 8 public recordings, 32 questions. A second model graded each answer two times. With only the found lines, 4 and 4 answers are good. With the whole transcript, 20 and 20 are good. Answers with a false claim: 3 and 4 before, 9 and 8 after.
- "What did I miss?" in a call that still records and that a model on the Mac reads in 2 parts, 2 Jan 2027: 35 calls, 32 of them public recordings or parts of them, each with four invited people. A second model graded each answer two times and did not know the version:

  | Model | Calls, asked at minute | v0.0.108: good answer | v0.0.109: good answer | v0.0.108: false statements, median lines | v0.0.109: false statements, median lines |
  |---|---|---|---|---|---|
  | The local model | 14, 45 to 91 | 1 of 28 | 28 of 28 | 18, 5 | 31, 10 |
  | Apple Intelligence | 10, 20 to 41 | 7 of 20 | 20 of 20 | 20, 5 | 32, 10 |
  | Apple Intelligence, 4,096 tokens | 11, 10 to 18 | 6 of 22 | 20 of 22 | 21, 5 | 43, 10 |

- The same question after the meeting, 2 Jan 2027, Apple Intelligence: 10 public recordings of 21 to 41 minutes, each with four invited people, graded in the same way. Good answers: 4 of 20 with v0.0.108, 19 of 20 with v0.0.109. False statements: 23 and 51. Median lines: 5 and 10.

- More than half of the false claims name the wrong person, mostly for a task or a statement: 23 of 42 for the local model, 53 of 90 for Apple Intelligence. Example: "You will send the list", when the other person sends it.
- Times, a sample of 204 sentences with a time for each model, graded by the second model: the line says the sentence for 178 (the local model) and 134 (Apple Intelligence), it is about it for 25 and 67, and it is about something else for 1 and 3.
- "Text or view" is a request such as "Write a follow-up email." or "What are the risks?".
- Seconds for an answer on an Apple M5 with 24 GB and no other work, 41 questions with each model, median, then the slowest:

  | Length | The local model | Apple Intelligence |
  |---|---|---|
  | 5 minutes | 1.7, 5.2 | 3.1, 13.8 |
  | 20 minutes | 2.7, 8.8 | 17.7, 35.1 |
  | 64 minutes | 4.2, 7.8 | 6.4, 15.9 |

  The server of the local model keeps the last prompt, so a second question about the same meeting is faster. Apple Intelligence gets a new session for each question. Both models read only a part of the 64-minute meeting.

Planted facts, on meetings A and B of [Measured limits](#measured-limits), and C-45, a third fact set. A and B have 6 plain and 6 reworded questions for each meeting. C-45 has 4 plain and 8 reworded questions. A matched answer holds the expected words of the fact and cites the fact's line.

| Model | Version | Matched answers: A and B | Matched answers: C-45 | "Does not say" when the meeting does not say |
|---|---|---|---|---|
| The local model | v0.0.104 | 42 of 48 | 10 of 12 | 13 of 20 |
| The local model | v0.0.106 | 44 of 48 | 10 of 12 | 11 of 20 |
| Apple Intelligence | v0.0.104 | 40 of 48 | 9 of 12 | 13 of 20 |
| Apple Intelligence | v0.0.106 | 40 of 48 | 11 of 12 | 17 of 20 |

Ask your meetings, v0.0.106, on A-45 and B-45 with two short meetings, one this month and one last month:

| Model | Matched answers, in the fact's meeting | Date questions | "Your meetings do not say" when they do not |
|---|---|---|---|
| The local model | 19 of 24 | 2 of 2 | 7 of 8 |
| Apple Intelligence | 19 of 24 | 2 of 2 | 7 of 8 |

- v0.0.104 had the same numbers, except 20 of 24 for the local model.

- 19 Dec 2026, before v0.0.104: answers with a time that say the opposite of their line, read by hand: Apple 3 of 59 in a meeting Ask and 1 of 23 in Ask your meetings. The local model: 0 of 63 and 0 of 23.
  - The line "we still do not know if the Osaka office needs its own instance" became "still does not need its own instance".
  - The line "we are not shipping dark mode this quarter" became "did not move out this quarter", in both kinds of Ask.
  - The line "nobody has checked yet whether the Lisbon team needs a separate VPN" became "needs a separate VPN".
- The check on the Mac keeps such a sentence, because it shares the words of its line.
- Hosted models are not measured.

Ask your meetings, 27 Dec 2026, on 8 calls of one team over 9 days, with their saved summaries: 13 broad questions, 21 fact questions and 8 questions that the calls do not answer. Each version asked them with its own Ask code: the local model on Linux, Apple Intelligence on a Mac. A blind judge (Claude Opus 5.6) graded the answers of v0.0.107 and of a development version before v0.0.108 together, against the transcripts, in 2 passes. A good answer has a score of 2 or 3 of 3: it is right, but it can miss a part. A false claim is a sentence that the calls do not support. Where a cell has two numbers, the two passes differ.

| Model | Version | Good broad answers | Good fact answers | Right answers when the calls do not say | Answers with a false claim | "Your meetings do not say" when they do |
|---|---|---|---|---|---|---|
| The local model | v0.0.107 | 0 of 13 | 16 of 21 | 5 of 8 | 7 of 42 | 6 of 34 |
| The local model | Before v0.0.108 | 7 of 13 | 16 of 21 | 6 of 8 | 11 of 42 | 0 of 34 |
| Apple Intelligence | v0.0.107 | 1 of 13 | 14 or 13 of 21 | 4 of 8 | 12 or 13 of 42 | 11 of 34 |
| Apple Intelligence | Before v0.0.108 | 3 or 2 of 13 | 17 of 21 | 6 of 8 | 20 of 42 | 0 of 34 |

- The development version gives more answers with a false claim than v0.0.107: the local model 11 against 7, Apple 20 against 12 or 13.
- Most of the new false claims are one wrong detail in a longer answer that is right in its other parts: 7 of 8 with the local model, 11 of 13 or 10 of 12 with Apple. The most frequent wrong detail gives a task or a sentence of one person to another.
- Of the answers with a new false claim, v0.0.107 said "Your meetings do not say." to 3 of 8 with the local model and to 7 of 13 or 7 of 12 with Apple.

Ask your meetings, 2 Jan 2027, on 36 meetings of 7 weeks with their saved summaries: 26 calls and talks that we wrote, and 10 public recordings. Each version asked the questions with its own Ask code: the local model on Linux, Apple Intelligence on a Mac. A blind judge (GPT-6.3 Astra) graded the answers of v0.0.108 and v0.0.109 together, in 2 passes. For the general questions, the questions with a time and the recaps it read the saved summaries. For the other questions it also read the transcripts of the meetings that hold the answer, or that come closest to it. A good answer has a score of 2 or 3 of 3: it is right, but it can miss a part. Where a cell has two numbers, the two passes differ.

The local model:

| Questions | Count | Good answers, v0.0.108 | Good answers, v0.0.109 | With a false claim, v0.0.108 | With a false claim, v0.0.109 |
|---|---|---|---|---|---|
| General questions, 100 in English and 32 in Hinglish, Hindi, Spanish and German | 132 | 57 or 60 | 67 or 68 | 38 | 24 or 25 |
| The same 100 in English over 8 meetings | 100 | 53 or 56 | 63 or 60 | 27 or 26 | 25 or 19 |
| Questions with a time, such as "What did we decide on 26 December?" | 56 | 10 or 11 | 33 or 35 | 24 or 20 | 10 |
| Questions about a subject that one to seven meetings hold | 60 | 39 | 38 | 27 or 28 | 26 or 25 |
| Questions in another language than the meeting | 56 | 29 or 31 | 30 or 31 | 20 or 18 | 20 or 18 |
| Questions that the meetings do not answer: honest answers | 60 | 31 | 32 | 14 or 13 | 15 |
| Recaps of a time, such as "What did we discuss in the week of 15 December?" | 20 | 0 | 20 | 4 | 2 |
| Questions about 8 calls, asked over 8 meetings and twice over 36 meetings | 147 | 114 or 111 | 109 or 107 | 44 of 171 | 48 or 47 of 171 |

Apple Intelligence:

| Questions | Count | Good answers, v0.0.108 | Good answers, v0.0.109 | With a false claim, v0.0.108 | With a false claim, v0.0.109 |
|---|---|---|---|---|---|
| General questions in English | 100 | 38 | 37 or 36 | 35 or 34 | 40 or 38 |
| The same 100 in English over 8 meetings | 100 | 30 or 29 | 37 or 38 | 50 | 54 |
| Questions with a time, such as "What did we decide on 26 December?" | 30 | 4 or 6 | 18 or 20 | 5 or 4 | 8 |
| Questions about a subject that one to seven meetings hold | 60 | 33 or 34 | 35 | 29 or 30 | 29 or 28 |
| Questions in another language than the meeting | 56 | 27 | 29 or 28 | 29 | 33 or 34 |
| Questions that the meetings do not answer: honest answers | 60 | 30 | 28 | 23 | 27 |

- These tests leave out the lists that the app writes. In the app, 19 of the 100 general questions and 16 of the 56 questions with a time get such a list from the saved summaries. Only the recaps with Apple Intelligence are in the numbers: 7 of its 406 answers are such a list.
- With Apple Intelligence, v0.0.109 gives more answers with a false claim than v0.0.108: 191 or 189 of 406 against 171 or 170. The two passes agree on 51 questions with a false claim only in v0.0.109, and on 35 with one only in v0.0.108. 15 of the 51 answers tell about 4 or more meetings.

### Not in this version

- Recipes and "Shorter summary" (KIS-413). With the transcript read in parts, three recipes (action items, decisions, their questions) found 11 of 16 planted facts on Apple and 7 of 16 on the local model. They also gave 86 (Apple) and 55 (local) items that are not planted facts. Apple put 28 typed note tasks in the wrong recipe.

## Follow-up email

- **Follow-up Email…** in the ··· menu of a finished meeting with a summary, also in the meetings list, opens an email to copy or to open in the email app. Suniye sends nothing.
- **To** has the people of the linked event that have an email address, not you (see People), each address once. Type more addresses in the field: Return or a comma makes each one a chip. Text that is not an address stays in the field in red, and **Open in Mail** waits until you fix or remove it.
- **Subject** is "Notes from" and the meeting title.
- The body comes from the summary that the page shows, with edits that are not saved yet. From the meetings list, it comes from the saved summary.
- The app writes the body at once from the summary, for every summary model. No model gets the summary for an email.
- The body is "Hi all,", then "Thanks for your time. Here is what we agreed:" with the items of "Decisions", then "Next steps:" with the open items of "Action items", "Next steps" or "Next", then "Thanks". The other sections, such as "Blockers" and "Done", the done items and the items under a done task stay out. The items keep the language of the summary.
- A summary with no decision and no open item gives "Hi all," and "Thanks for your time."
- The email is from you. The summary says "you" for you, and the email says "I", "me" and "my": "You will send the deck" is "I will send the deck", "Lena will call you" is "Lena will call me", "You and Tom will meet" is "Tom and I will meet", "Lena confirmed you will lead" is "Lena confirmed I will lead", "Lena will keep you posted" is "Lena will keep me posted", and "You to send the deck" is "Me to send the deck". Only the English words change. Quotes, code, links and email addresses stay. An item that speaks to other people stays as it is: "all of you", "you three", "See you at the next meeting", "Femi, can you send your slides?". "Lena will send you all the recordings" is "Lena will send me all the recordings".
- The labels "Them" and "You" of a summary of an older version are "they" and "you" first: "Them will call the bank" is "They will call the bank", and "You and Them will book the bus" is "They and I will book the bus". Each item loses its final period, but for an abbreviation such as "5 p.m.".
- In the email of a meeting of an earlier day, "today", "tomorrow", "tonight" and "yesterday" are dates from the day of the meeting, as in the answers of Ask your meetings: "tomorrow" is "Thu 14 Jan". The email of a meeting of today, or of one that goes on past midnight, keeps the words.
- **Copy** copies "Subject:", the subject, a blank line and the body. **Open in Mail** opens a new email in the default email app. When no app opens it, the sheet says "Couldn’t open an email app. Copy the email and paste it into a new message."
- A body longer than 5 000 characters (`MeetingMail.bodyLimit`) does not go in the `mailto:` link. The sheet says "This email is long. Open in Mail copies the text for you to paste into the message." **Open in Mail** copies the body and opens the email with no body.
- The sheet keeps no draft. Each **Follow-up Email…** starts from the summary again.
- The sheet closes when its meeting goes to the Trash.

### From the Ask field

- A request in the Ask field or from **Ask Again** that asks for the follow-up email of the meeting opens the same sheet, with the summary that the page shows: "Write a follow-up email.", "can you draft a quick recap email for the team?", "email everyone a summary", "folow up emial to attendees". The field clears, the last answer stays, and nothing is saved or sent to the Ask model.
- A request with its own receiver, topic, message, tone, length or language goes to the Ask model as before: "Write an email to Marcus about the battery", "Draft an email that says no", "write the follow up in spanish", "keep it under 100 words". A name counts as the attendees only when it is a name of the one other person with an address in the linked event: "Write a follow-up email to Lena." "to Lena and Marcus" goes to the Ask model.
- A question about an email, or a request for one that exists, also goes to the Ask model: "What should the email say?", "Who sends the follow-up email?", "Show me the follow-up email", "Give me the email". So does a request with a second question, such as "Can you draft a follow-up email? Who owns the action items?" or "Could you draft a follow-up email? Could you include who owns the action items?", and an email about a day, such as "Write an email about Monday."
- English only. A request in another language goes to the Ask model.
- Three common typing errors count: "emial", "folow" and "attendes". A request with any other typing error goes to the Ask model.
- When the sheet cannot open, an alert titled "Couldn’t write the follow-up email" says why, and the question stays in the field:
  - while the meeting records: "The email comes from the summary. Ask again when the meeting ends."
  - while the summary is written or read: "The summary isn’t ready yet. Ask again when it’s done."
  - with no summary: "This meeting has no summary. The email comes from the summary."
  - when the summary cannot be read, the title is "Couldn’t read the summary": "Open the meeting again to try again."
- **Ask your meetings** has no such request: "Write a follow-up email for yesterday's standup" asks the model.
- `MeetingEmailRequest` opens the sheet only when every word of the request asks for the follow-up email to the people of the meeting; any other wording gets an answer in the card, as before.

29 Dec 2026, the rule as it ships, on 120 requests of two writers who did not see it, counted once:

| Requests | Open the sheet |
|---|---|
| 60 plain follow-up requests | 47 |
| 60 requests with their own receiver or content | 0 |
| 1,342 questions of the Ask eval sets | 2, both "Write a follow-up email." |

- Most misses describe the content with words that the rule does not know ("an email that sums up the architecture review", "following up on this meeting"), or name the attendees with other words ("the partners who were in the meeting").

## Folders

- The menu left of the search field has **Folders**: each folder with the count of its meetings, in the order they were made, then **New Folder…**. A new folder from this menu opens.
- **Add to Folder** in the ··· menu of a meeting, in the context menu of its row, and in the context menu of a Coming up row whose event has a planned record (notes, or a follow-up link): each folder, with a checkmark on the folders that hold the meeting (a click adds or removes it), then **New Folder…**. From a meeting's menu, **Create** also adds the meeting. A meeting can be in many folders. Folders have no folders.
- A name has no spaces at its ends and is not empty. Two folders cannot share a name, case ignored: "A folder with this name already exists."
- A folder's list: its live recording, its events in Coming up (the events whose planned record it holds), its meetings by day, the search ("Search Product") and **Ask about** the folder (⌘J), which asks only its finished meetings.
- The ··· button right of the search field: **Rename Folder…**, **Delete Folder…** and **Stop Adding** for each series that the folder adds. A deleted folder takes its Ask and answer with it; its meetings stay, and the list shows all meetings.
- A folder that holds a recorded meeting of a repeating event asks "Add future Weekly product sync meetings to Product?": **Add Future Meetings** or **Not Now**. With more than one such series, the series of the newest meeting asks first, and the next one asks at the next visit of the folder.
- After **Add Future Meetings**, each meeting that gets a new link to an event of the series joins the folder once: new notes before the event, a new recording of the event, and **Link to Event…**. A recording that takes the notes of its event keeps their folders, also when you took the notes out of one. The older meetings of the series stay as they are.
- **Not Now** and **Stop Adding** stop the question and the adds for that series. The meetings that were added stay.
- Unlink Event, Move to Trash and Restore do not change folders. A meeting in the Trash is in no folder list or count; after Restore it is back in its folders.

## People

- The menu left of the search field has **People**: the 2 people of the most recorded meetings, with their counts, and **All People…**.
- **People** lists each person of the recorded meetings (not planned, not in the Trash) who is not you: initials, name, company, and "12 meetings · Today". The person of the newest meeting comes first; between two, more meetings first. **Companies** lists the companies the same way: "6 people · 18 meetings · Today". A meeting with three people of one company counts once.
- A person is an email address of an event attendee, in any case. An attendee with no address is a person by name. A person with an address and one without are two people, also when the names are the same. The name is the one of the newest meeting.
- You are each address that a calendar event marks as you, in a saved meeting or in any read of the calendar. Suniye keeps these addresses and never removes one, so a calendar that does not mark you, or an event that left the calendar, still leaves you out.
- A company is the email domain. Its name is the label before the top-level domain, with a capital first letter: "northwind.dev" is "Northwind". Before a two-letter country domain, "co", "com", "net", "org", "ac", "edu", "gov", "ne" and "or" are part of the suffix: "acme.co.uk" is "Acme". The page shows the domain. Addresses of mail services for anyone (gmail.com, icloud.com, outlook.com, any yahoo domain and others) have no company.
- A person's page: the address, the company and the count; the open action items of every meeting with the person; their live recording, their events of today and tomorrow, then their meetings, newest first; and **Ask about** the person. A company's page is the same for the people of the company. Upcoming events do not count.
- **Ask about** asks the finished meetings of the person or company, as **Ask your meetings** does. Each list and page keeps its own typed question. The last answer or failure shows only on the list or page that asked it, and a new Ask on any list or page replaces it. One Ask runs at a time: a new Ask on another page stops the Ask that works, and its question goes back to the field of its own page. **Try Again** asks the meetings of its page as they are then.
- In the "With" line of a meeting or event page, a click shows every name; the name of a person who has a page opens it. A meeting or event page opened from a person or company page goes back to it ("‹ Priya Shah"). A person who is in no recorded meeting shows as plain text.
- A click on the selected **Meetings** row in the sidebar closes the open page (a meeting, an event, People, a person or a company) and shows the list of meetings.
- Nothing comes from outside the Mac.

## Markdown copy

- **Settings → Meetings → Save a copy as Markdown**: after each summary, Suniye saves the meeting as a Markdown file in the folder that you chose. Turning it on with no folder opens the folder panel; **Cancel** leaves it off. **Folder** shows the folder and **Choose…** changes it.
- The file follows the meeting: 2 s after the last saved change of its title, summary, notes, checks, event link or transcript (also Regenerate, Transcribe Again and Restore), Suniye saves it again. A file with the same text is not written again.
- Suniye saves every summarized meeting when it opens, when you turn the copy on and when you choose a folder, also the same folder.
- Name: the start day and the title, `2026-12-17 Weekly product sync.md`. The characters `# | ^ : [ ] \ / ? * " < >` become `-`. When a file has the name, the copy is `… 2.md`, then `… 3.md`.
- The file starts with YAML front matter: `suniye` (the meeting ID), `title`, `date`, `duration` (minutes), `attendees` (the people of the linked event, not you). Then come the title, the summary, `## Notes` and `## Transcript`, as **Export as Markdown** writes them.
- A file belongs to a meeting when its second line is `suniye: <meeting ID>`. Suniye writes over and deletes only those files. Other files in the folder stay as they are.
- The copy is one way. Suniye writes over its own files, so an edit that you make to a copy goes at the next change of that meeting. To keep an edit, remove the `suniye:` line: the file is then yours.
- A renamed meeting gets a file with the new name, and its old file goes.
- **Move to Trash** keeps the file, because **Restore** can bring the meeting back. **Delete Immediately**, **Empty Trash** and the delete after 30 days delete the meeting's files.
- A failed save or delete shows under **Folder**: "Couldn’t save to this folder. Choose it again." when the folder is missing or macOS refused access, else "Couldn’t save “Title”: …" or "Couldn’t delete the copy of “Title”: …". Suniye does not make a missing folder. The first good save after a failure saves every meeting again. A failed delete does not stop the meeting delete.
- Turning it off stops the saves. The files stay. While it is off, Suniye does not change the folder.
- A delete that failed, or a meeting deleted while the copy is off, waits in `markdownCopyDeletes` of the meeting settings, also after a quit. The next save of every meeting deletes those files.

## Edit

- The title: click it to edit it in place. Return or a click elsewhere keeps the new title; Esc drops it. An empty title goes back to the old one. A title that you set stays when a new summary is written.
- A transcript line: click its text to edit it; its time and speaker stay. Return or Esc ends the edit. A line that you empty goes when the edit ends. ⌘Z undoes typing while the page is open.
- The summary and the notes are Markdown with a live preview: `#` and `##` headings, `**bold**`, `*italic*`, `-` and `1.` lists, `- [ ]` tasks. The marks show only on the line or the span that holds the caret. Return in an item starts a new item; Return in an empty item ends the list.
- With the caret or a selection in the summary, the notes or the transcript, **Edit → Find** (⌘F) opens its find bar. ⌘G and ⇧⌘G go to the next and the previous match. When the find bar closes, the caret goes back to the text that opened it.
- A link or a web address in the summary or the notes opens in the browser when you click it, also while you edit. A click at its first or last letter puts the caret next to it.
- While a transcript or a summary is written, the transcript and the summary cannot be edited.
- The Notes tab puts the caret in the notes when it opens, also while the meeting records. The notes can be edited at all times. An empty Notes tab shows the empty editor.
- The editor is MarkdownEngine `0.15.0` from the fork `kishanhitk/swift-markdown-engine` (commit `835d591`). The fork adds three changes: a closed editor removes its view observers, so it does not stay in memory, an editor without the focus starts no cursor, and the text gets the focus back when its find bar closes.
- Copy, Export as Markdown, Search and Regenerate use the edited text.
- When Suniye cannot read the summary or the notes, **Export as Markdown** shows the cause and writes no file, and `suniye meetings show` gives `unreadable`.
- When Suniye cannot read the summary, the Summary tab shows "Couldn’t read the summary.". When it cannot read the notes, the Notes tab shows "Couldn’t read the notes." and Ask is off. Search does not match lines of a file that Suniye cannot read.
- The meetings list and Search read the summary and the notes as plain text: no list numbers, no bold, italic, code or link marks. Search leaves out the headings of the summary and finds the headings of the notes. Each line shows as it does in the editor.
- A quit, a tab change or leaving the meeting page saves the text that you typed.

## Trash

- **Move to Trash** is in the ··· menu, the context menu of a row, the "Too little speech to summarize" state, the banner of a recording that a quit stopped and the "Only a few words were recorded" card. It asks no question. A toast says "Moved to Trash" with **Undo**.
- Move to Trash first saves the text that you typed. When a save fails, the meeting stays and an alert names the text: "Couldn’t save your notes", "Couldn’t save your summary", "Couldn’t save the transcript" or "Couldn’t save the title".
- Move to Trash stops a summary that a model writes, and **Restore** starts it again. Move to Trash is off while the meeting records, a transcript is written, or Regenerate starts.
- A meeting in the Trash is in no list, search, Ask, "Earlier in This Series" and `suniye` output. **Restore** brings it back with its last answer.
- **Trash** in the menu left of the search field shows the meetings in the Trash, the last one moved first, with the days until Suniye deletes them. **Restore** and **Delete Immediately…** are on each row. **Empty Trash…** deletes all of them after a question.
- Suniye deletes a meeting 30 days after it went to the Trash, at the first calendar check after that time (every 30 s, also with no calendar), or at the next launch. When that delete fails, the row shows "Couldn’t delete. Suniye tries again." When **Delete Immediately** or **Empty Trash** fails, an alert shows the error and the row stays.
- **Empty Trash** deletes the meetings that the Trash showed when you clicked it. A meeting that you restored meanwhile stays, also when you moved it to the Trash again.
- `meeting.json` holds the time of the move as `trashedAt`.

## Files

`~/Library/Application Support/Suniye/meetings/<meeting id>/` (`meetings-preview` for Suniye Preview)

| File | Content |
|---|---|
| `meeting.json` | Title, times, tracks, pauses (the time between an end and a continuation is a pause with `endedMeeting`), call app, status, the linked event, the follow-up link of a planned record (`followUpOf`), the audio position where the files start (`audioStart`) and where the last recording starts (`recordingStart`) |
| `segments.jsonl` | Transcript lines, until **Keep transcripts** deletes them |
| `segments-draft.jsonl` | The new lines while Transcribe Again runs; they replace `segments.jsonl` when they are complete |
| `notes.txt` | Your notes, as Markdown |
| `summary.md` | The summary, with the state of its action items |
| `summary-source.json` | The lines of the summary that the model wrote, and digests of the notes and the transcript that it is up to date with |
| `reminders.json` | The action items that have a reminder: the item, the reminder's IDs, and the state at the last sync |
| `answer.json` | The last answer of an Ask about the meeting, with digests of the notes and the transcript lines that it read, and for an Ask while recording the part of the recording that it read |
| `you.wav`, `them.wav` | 16 kHz audio while the meeting records, and after the transcript as long as **Keep meeting audio** says, or until **Keep transcripts** deletes the transcript |

`folders.json` in `~/Library/Application Support/Suniye/meetings/` (`meetings-preview` for Suniye Preview) holds the folders, in the order they were made: the name, the meeting IDs, and the series that each folder adds or does not ask about. When Suniye cannot read it, no folders show, and a change fails: "The saved folders could not be read, so Suniye did not write over them." An ID of a meeting that was deleted goes at the next change of the folders.

An import works in `meetings/.imports/<meeting id>/` until its transcript is done, then Suniye moves the folder next to the other meetings. Suniye deletes `.imports` at each launch.

`meetings-index.sqlite` in `~/Library/Application Support/Suniye/meetings/` (`meetings-preview` for Suniye Preview), next to the meeting folders, holds the transcript lines of the finished meetings, and their words, for **Ask your meetings**. Suniye checks it against the meetings at each launch.

- When a transcript is deleted or changed, Suniye removes its text from the index file. SQLite overwrites the deleted rows with zeros (`secure_delete`). The full-text index is merged after the index writes, while no meeting page is open and Keep transcripts is not deleting. A merge that fails runs again after the next index write and at the next launch.
- An index file from an earlier version is cleaned once at launch: a merge, then VACUUM. VACUUM needs free disk of up to twice the file. When it fails, Suniye logs the index size and the free space and tries again at the next launch.
- During each write, SQLite keeps the original pages in a journal file next to the index and deletes that file at the end. Like every deleted file, its disk space follows macOS rules for freed space.

**Settings → Meetings → Meeting files** shows the size of the meeting files and **Show in Finder**.
