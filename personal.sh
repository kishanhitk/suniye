# personal.sh: the steps with the user's own Calendar, Reminders and files. fresh.sh reads this file.

# Presses the first of these buttons that the question of macOS shows.
allow() { # <button>...
  local b
  for b in "$@"; do questions | grep -qE "Button $b( \||\])" && { answer "$b"; return; }; done
  note "!! the question has none of these buttons: $*"; return 1
}
# A picture, with the texts of another app too.
look() { # <picture> <process>
  shot "$1"; ./ui text "$(pgrep -x "$2" | head -1)" > "$OUT/$(printf '%02d' $N)-$1-$(echo "$2" | tr ' ' -).txt" 2>&1
}
# The windows of these apps would cover Suniye.
close_others() { killall Safari Calendar Reminders Mail "System Settings" 2>/dev/null; sleep 2; }
# The meetings list, also from a page and from Settings, which has a sidebar of its own.
to_list() {
  open /Applications/Suniye.app; ./ui press "$(app)" main-window-section-meetings 2 || { ./ui press "$(app)" "Back to *" 3; sleep 1; ./ui press "$(app)" main-window-section-meetings 5; }
  sleep 1; ./ui press "$(app)" "Back to *" 1; sleep 1
}
settings_page() { # <picture>: Settings, Meetings
  ./ui press "$(app)" main-window-section-settings 5; sleep 1; ./ui press "$(app)" settings-pane-meetings 3; sleep 1; shot "$1"
}
scope() { # <old scope> <new scope>
  ./ui press "$(app)" "$1" 3; sleep 1; ./ui press "$(app)" "$2" 3 || note "!! no scope $2"; sleep 1
}
open_meeting() { # <meeting folder>: by the time of its row, because two meetings can have the same title
  local time; time=$(python3 -I -c 'import datetime, json, sys
start = datetime.datetime.fromisoformat(json.load(open(sys.argv[1] + "/meeting.json"))["startedAt"].replace("Z", "+00:00"))
print(start.astimezone().strftime("%-I:%M"))' "$1")
  ./ui press "$(app)" "$time*" 5 || note "!! the meeting of $time does not open"; sleep 1
}
# A command to another app. macOS asks once if the shell may control it.
script() { # <AppleScript>
  local pid second
  osascript -e "$1" > script.out 2>&1 & pid=$!
  for second in $(seq 40); do
    kill -0 $pid 2>/dev/null || break
    [ -z "$(questions)" ] || allow Allow OK
    sleep 1
  done
  kill $pid 2>/dev/null && note "!! the script did not end in $second s"
  note "script: $(tr '\n' ' ' < script.out)"
}
rows_of() { # <SQL> <folder>...: from each database of another app in these folders
  local sql=$1 db; shift
  find "$@" -maxdepth 4 \( -name 'Calendar.sqlitedb' -o -name 'Data-*.sqlite' \) 2>/dev/null | while IFS= read -r db; do
    sqlite3 "$db" "$sql" < /dev/null 2>&1
  done | tr '\n' ';'
}

events_held() { # the events of the Mac
  rows_of "SELECT summary FROM CalendarItem;" "$HOME/Library/Calendars" "$HOME/Library/Group Containers/group.com.apple.calendar"
}
import_events() { # <file>
  local cal b
  open -a Calendar "$1"; sleep 6; cal=$(pgrep -x Calendar | head -1); look calendar-import Calendar
  for b in OK Add "Add All" Import; do ./ui press "$cal" "$b" 0 && break; done
  sleep 3; note "Calendar holds: $(events_held)"
}

# Real events in Calendar, the question of macOS, Coming up, the event page, the reminder card, the recording of the event.
calendar() {
  local start from left cal player
  note "=== calendar"
  mkdir -p "$OUT/calendar"
  # No request of this test may reach a call service.
  printf '0.0.0.0 us02web.zoom.us\n0.0.0.0 meet.google.com\n' | sudo tee -a /etc/hosts > /dev/null
  open -a Calendar; sleep 10; look calendar-app Calendar; cal=$(pgrep -x Calendar | head -1)
  [ -z "$(questions)" ] || allow "Don’t Allow" "Not Now" OK
  ./ui press "$cal" Continue 1; sleep 1
  start=$((($(date +%s) / 60 + 7) * 60))
  python3 -I events.py $start > events.ics; python3 -I events.py $start added > added.ics; cp events.ics added.ics "$OUT/calendar/"
  import_events events.ics
  if ! events_held | grep -q "Weekly product sync"; then
    note "!! Calendar did not take the file. A script adds the main event."
    script "tell application \"Calendar\"
      set theStart to (current date) + $((start - $(date +%s)))
      set theEvent to make new event at end of events of (first calendar whose writable is true) with properties {summary:\"Weekly product sync\", start date:theStart, end date:theStart + 1800, url:\"https://us02web.zoom.us/j/82345678901\"}
      tell theEvent to make new attendee at end of attendees with properties {email:\"priya@example.com\"}
      tell theEvent to make new attendee at end of attendees with properties {email:\"daniel@example.com\"}
    end tell"
    note "Calendar holds: $(events_held)"
  fi
  look calendar-events Calendar

  to_list; shot calendar-card
  ./ui press "$(app)" "Connect Calendar" 5 || note "!! no Connect Calendar button"
  question 20 && { shot calendar-question; allow "Allow Full Access" Allow OK; }
  from=$(date +%s)
  if shows "Weekly product sync" 45; then
    note "the events show $(($(date +%s) - from)) s after the answer"
  else
    note "!! the events do not show in 45 s"; shot calendar-no-events; settings_page calendar-no-events-settings
    quit_app; start_app; to_list
    ./ui wait "$(app)" "Weekly product sync" 10 && note "the events show after a new start of the app"
  fi
  sleep 1; shot calendar-coming-up
  ./ui press "$(app)" "Show All*" 1 && { sleep 1; shot calendar-all; ./ui press "$(app)" "Show Less" 1; }

  from=$(date +%s); import_events added.ics
  open /Applications/Suniye.app
  if ./ui wait "$(app)" "Budget check" 40; then note "an event that was added in Calendar shows after $(($(date +%s) - from)) s"; else note "!! the added event does not show"; fi

  ./ui press "$(app)" "*Weekly product sync*" 3 || note "!! the event does not open"
  sleep 2; shot calendar-event; ./ui area "$(app)"; sleep 1; ./ui type "Ask about the help page."; sleep 4; shot calendar-event-notes
  MEETING=$(grep -l 'Weekly product sync' "$SUPPORT"/meetings/*/meeting.json 2>/dev/null | head -1); MEETING=${MEETING%/meeting.json}
  note "the plan: $(grep -oE '"status" *: *"[a-zA-Z]+"' "$MEETING/meeting.json"), notes: $(tr '\n' '|' < "$MEETING/notes.txt")"
  to_list
  # A user has another app in front when the reminder comes.
  ./ui close "$(app)"
  note "the event starts in $((start - $(date +%s))) s"
  left=$((start - $(date +%s) + 30)); [ $left -ge 30 ] || left=30
  if ! ./ui wait "$(app)" "Starts in" $left; then note "!! no reminder"; shot calendar-no-reminder; return 1; fi
  note "the reminder shows $((start - $(date +%s))) s before the start"; sleep 1; shot calendar-reminder
  ./ui press "$(app)" "Join and Record" 3 || note "!! no Join and Record button"
  question 12 && { shot calendar-system-audio; allow Allow OK; }
  sleep 4; shot calendar-joined
  ./us.zoom.xos call.wav > /dev/null 2>&1 & player=$!
  sleep 8; ./ui menu "$(app)" "Open Meeting Notes"; sleep 2; shot calendar-recording
  ./ui press "$(app)" Transcript 3; sleep 30; shot calendar-live
  from=$(date +%s)
  while kill -0 $player 2>/dev/null && [ $(($(date +%s) - from)) -lt 240 ]; do sleep 1; done
  sleep 5; shot calendar-call-ended
  ./ui press "$(app)" "Stop Recording" 3 || stop_recording
  sleep 3; keep calendar "$MEETING"; cp "$MEETING/notes.txt" "$OUT/calendar/" 2>/dev/null
  note "the meeting: $(python3 -I -c 'import json, sys
m = json.load(open(sys.argv[1] + "/meeting.json")); e = m.get("event") or {}
print(m["title"], m["status"], [a["name"] for a in e.get("attendees", [])], "series" if e.get("seriesID") else "no series")' "$MEETING" 2>&1); notes: $(tr '\n' '|' < "$MEETING/notes.txt")"
  sleep 2; shot calendar-page
  ./ui press "$(app)" Notes 3; sleep 1; shot calendar-page-notes
  to_list; shot calendar-list
  scope "All meetings" "Priya Shah"; shot calendar-person
}
# Don't Allow, what the app says then, and the switch in System Settings.
calendar_denied() {
  local from
  note "=== calendar: Don’t Allow"
  quit_app; tccutil reset Calendar $ID; start_app; settings_page calendar-settings
  ./ui press "$(app)" "Connect Calendar" 3 || note "!! no Connect Calendar button in Settings"
  question 20 && allow "Don’t Allow"
  from=$(date +%s); sleep 2; shot calendar-denied-settings
  if ./ui wait "$(app)" "Stop Using Calendar" 45; then note "Settings shows that access is off, $(($(date +%s) - from)) s after the answer"; else note "!! Settings does not show in 45 s that access is off"; fi
  to_list; shot calendar-denied
  ./ui press "$(app)" "Open System Settings" 3 || note "!! no Open System Settings button"
  from=$(app); allow_in_settings Suniye calendar-privacy; killall "System Settings"
  [ "$(app)" = "$from" ] || note "macOS ended the app; it runs as: $(app)"
  to_list; from=$(date +%s)
  if shows "Weekly product sync, now" 45; then
    note "the events show $(($(date +%s) - from)) s after the switch in System Settings"
  else
    note "!! the events do not show 45 s after the switch in System Settings"; shot calendar-switched
    quit_app; start_app; to_list; shows "Weekly product sync, now" 10 && note "the events show after a new start of the app"
  fi
  shot calendar-after-switch
}

# Don't Allow, then the switch in System Settings, but no new start of the app.
calendar_later() {
  local from pid
  note "=== later: Don’t Allow, then the switch in System Settings with Later"
  if ! events_held | grep -q "1:1 with Meera"; then
    open -a Calendar; sleep 10; [ -z "$(questions)" ] || allow "Don’t Allow" "Not Now" OK
    ./ui press "$(pgrep -x Calendar | head -1)" Continue 1; sleep 1
    python3 -I events.py $((($(date +%s) / 60 + 7) * 60)) > events.ics; import_events events.ics
  fi
  quit_app; tccutil reset Calendar $ID; start_app; settings_page later-settings
  ./ui press "$(app)" "Connect Calendar" 3 || note "!! no Connect Calendar button in Settings"
  question 20 && allow "Don’t Allow"
  sleep 2; shot later-denied-settings
  to_list; shot later-denied
  pid=$(app); allow_in_settings Suniye later-privacy Later; killall "System Settings"
  [ "$(app)" = "$pid" ] || note "!! macOS ended the app; it runs as: $(app)"
  to_list; from=$(date +%s)
  if shows "Focus block" 45; then note "the events show $(($(date +%s) - from)) s after Later"; else note "no event 45 s after Later"; fi
  shot later-switched; settings_page later-switched-settings
  if ./ui press "$(app)" "Stop Using Calendar" 3; then
    sleep 2; ./ui press "$(app)" "Connect Calendar" 3 || note "!! no Connect Calendar button after Stop Using Calendar"
    question 8 && { shot later-question; allow "Allow Full Access" Allow OK; }
    sleep 3; shot later-connected-settings; to_list
    if shows "Focus block" 45; then note "the events show after Stop Using Calendar and Connect Calendar"; else note "no event after Stop Using Calendar and Connect Calendar"; fi
    shot later-connected
  else
    note "no Stop Using Calendar button"
  fi
  quit_app; start_app; to_list
  if shows "Focus block" 10; then note "the events show after a new start of the app"; else note "!! no event after a new start of the app"; fi
  shot later-started-again
}

held() { # the reminders of the Mac: title, done (0 or 1), notes
  rows_of "SELECT ZTITLE, ZCOMPLETED, ZNOTES FROM ZREMCDREMINDER WHERE ZMARKEDFORDELETION = 0;" "$HOME/Library/Reminders" "$HOME/Library/Group Containers/group.com.apple.reminders"
}
open_item() { # <number>: the first words of this open action item
  grep -E '^- \[ \] ' "$MEETING/summary.md" | sed -n "$1p" | cut -c7- | cut -d' ' -f1-5
}
is_checked() { grep -qF -- "- [x] $1" "$MEETING/summary.md"; }
# Add to Reminders with the real Reminders, and the checks in both directions.
reminders() {
  local one two second opened= r
  note "=== reminders"
  mkdir -p "$OUT/reminders"
  if [ ! -f "$MEETING/segments.jsonl" ]; then call reminders-call call 1 Allow 0 0; fi
  close_others; quit_app; note "$(python3 -I finish.py "$MEETING")"; start_app
  one=$(open_item 1); two=$(open_item 2); note "the items: $one | $two"
  to_list; open_meeting "$MEETING"; ./ui press "$(app)" Summary 3; sleep 2; shot reminders-summary
  # As a user does it: the pointer on the line, then a click on the button that shows there.
  ./ui over "$(app)" "$one" 3; sleep 1; shot reminders-pointer
  if ! ./ui accessory "$(app)" "$one" 2 || ! question 15; then
    note "!! a click on the button of the line does nothing; its menu is next"
    ./ui right "$(app)" "$one" 3; sleep 1; shot reminders-menu; ./ui press "$(app)" "Add to Reminders" 3; question 15
  fi
  [ -z "$(questions)" ] || { shot reminders-question; allow "Allow Full Access" Allow OK; }
  sleep 1; shot reminders-added
  ./ui press "$(app)" Open 0 && opened=yes
  note "Reminders holds: $(held)"
  if ! held | grep -qF "$one"; then
    # A second try shows if only the first one after the answer fails.
    ./ui press "$(app)" OK 1; sleep 1; ./ui accessory "$(app)" "$one" 3; sleep 2; shot reminders-second-try
    note "Reminders holds after a second try: $(held)"
  fi
  [ -n "$opened" ] || { note "!! no Open on the toast"; open -a Reminders; }
  sleep 8; r=$(pgrep -x Reminders | head -1); look reminders-app Reminders; ./ui press "$r" Continue 1; sleep 2; look reminders-app-2 Reminders

  script "tell application \"Reminders\" to get {name, completed, body} of reminders"
  script "tell application \"Reminders\" to set completed of (first reminder whose name starts with \"$one\") to true"
  for second in $(seq 20); do is_checked "$one" && break; sleep 1; done
  if is_checked "$one"; then note "done in Reminders: the item of the summary has its check after $second s"; else note "!! done in Reminders, but the summary has no check after 20 s"; fi
  open /Applications/Suniye.app; sleep 3; shot reminders-checked
  is_checked "$one" || note "!! still no check with the app in front"

  to_list; scope "All meetings" "Open action items"; shot reminders-list
  ./ui over "$(app)" "$two" 3; sleep 1; shot reminders-list-pointer
  ./ui click "$(app)" "Add to Reminders" 2 || note "!! no button on the row"
  sleep 3; shot reminders-list-added; note "Reminders holds: $(held)"
  ./ui press "$(app)" "$two*" 3; sleep 5; note "checked in Suniye, Reminders holds: $(held)"; shot reminders-list-checked
  script "tell application \"Reminders\" to delete (first reminder whose name starts with \"$one\")"
  sleep 5; open /Applications/Suniye.app; sleep 2; note "one deleted in Reminders, it holds: $(held)"
  scope "Open action items" "All meetings"; open_meeting "$MEETING"; ./ui press "$(app)" Summary 2; sleep 1; shot reminders-end
  cp "$MEETING/summary.md" "$MEETING"/*.json "$OUT/reminders/"
}
reminders_denied() {
  local three
  note "=== reminders: Don’t Allow"
  quit_app; tccutil reset Reminders $ID; start_app; three=$(open_item 1); note "the item: $three"
  to_list; scope "All meetings" "Open action items"; ./ui over "$(app)" "$three" 3; sleep 1
  ./ui click "$(app)" "Add to Reminders" 2 || note "!! no button on the row"
  question 15 && allow "Don’t Allow"
  sleep 2; shot reminders-denied
  # The default button of the alert. A banner of the page can have a button with the same name.
  ./ui key 36
  sleep 8; look reminders-privacy "System Settings"; killall "System Settings"
  open /Applications/Suniye.app; scope "Open action items" "All meetings"
}

go_to() { # <path>: Go to Folder in a panel
  ./ui key 5 command shift; sleep 2; ./ui type "$1"; sleep 2; ./ui key 36; sleep 2
}
imported() { # <folder of the result> <what>: waits for the new meeting of an import, and for its transcript
  local end new; end=$(($(date +%s) + 120))
  while new=$(comm -13 <(echo "$before") <(meetings) | tail -1); [ -z "$new" ] && [ "$(date +%s)" -lt $end ]; do sleep 1; done
  if [ -z "$new" ]; then note "!! $2: no new meeting"; return 1; fi
  mkdir -p "$OUT/$1"; note "$2: $(grep -oE '"title" *: *"[^"]*"' "$SUPPORT/meetings/$new/meeting.json")"
  keep "$1" "$SUPPORT/meetings/$new"; before=$(meetings); IMPORTED=$SUPPORT/meetings/$new
}
copied() { # <button> <file>
  printf 'nothing' | pbcopy; ./ui press "$(app)" "$1" 3 || note "!! no $1 button"; sleep 1; pbpaste > "$OUT/files/$2"
  note "$1: $(wc -m < "$OUT/files/$2" | tr -d ' ') characters: $(head -c 160 "$OUT/files/$2" | tr '\n' '|')"
}
# The More menu of a meeting. On macOS 15 a press does not open it, a click does.
open_more() {
  ./ui press "$(app)" More 3; sleep 1
  ./ui has "$(app)" "Show in Finder" || { ./ui click "$(app)" More 2; sleep 1; }
}
# The Import panel, a file from the Finder, the clipboard, the Save panel and the email app.
files() {
  local before finder IMPORTED=
  note "=== files"
  # A new start closes an alert of the step before.
  mkdir -p "$OUT/files" drop; quit_app; start_app; before=$(meetings)
  say -o memo.aiff "This is a note after the visit. The workshop needs a trial account for two technicians, and they decide in January. I call Grace on Wednesday."
  afconvert -f m4af -d aac memo.aiff "drop/Voice memo.m4a"
  to_list; ./ui press "$(app)" "Import…" 3 || note "!! no Import button"
  sleep 3; shot files-panel
  go_to "$PWD/interview.vtt"; shot files-panel-file; ./ui key 36; sleep 2; shot files-importing
  imported files/panel "the Import panel"; sleep 1; shot files-imported
  if ./ui has "$(app)" "New Folder"; then note "!! the Import panel is still open"; ./ui press "$(app)" Cancel 3; sleep 1; fi
  if [ -n "$IMPORTED" ]; then
    to_list; open_meeting "$IMPORTED"; ./ui press "$(app)" Transcript 3; sleep 1; shot files-transcript; copied "Copy Transcript" transcript.txt
    open_more; shot files-more; ./ui press "$(app)" "Export as Markdown…" 3 || note "!! no Export"
    sleep 3; shot files-save-panel; go_to "$OUT/files"; shot files-save-folder; ./ui key 36; sleep 3; shot files-exported
    note "exported: $(cd "$OUT/files" && ls ./*.md 2>&1 | tr '\n' ' ')"
  fi

  close_others; to_list; open drop; sleep 3; finder=$(pgrep -x Finder)
  note "$(./ui window "$finder" 0 30 380 300 2>&1 | tail -1)"; note "$(./ui window "$(app)" 390 40 780 620 2>&1 | tail -1)"; look files-before-drop Finder
  note "$(./ui drag "$finder" "Voice memo" "$(app)" 2>&1 | tail -1)"; sleep 1; shot files-dropped
  imported files/drop "a drop from the Finder"; sleep 1; shot files-drop-done

  [ -f "$MEETING/summary.md" ] || return 0
  close_others; ./ui window "$(app)" 122 31 780 674
  to_list; open_meeting "$MEETING"; ./ui press "$(app)" Summary 3; sleep 1; copied "Copy Summary" summary.txt
  open_more; shot files-email-menu; ./ui press "$(app)" "Follow-up Email…" 3 || note "!! no Follow-up Email"
  sleep 4; shot files-email; copied Copy email.txt
  ./ui press "$(app)" "Open in Mail" 3 || note "!! no Open in Mail"
  sleep 12; look files-mail Mail; [ -z "$(questions)" ] || note "macOS asks: $(questions | tr '\n' '|')"
  note "the email sheet is $(./ui has "$(app)" "Follow-up email" && echo "still open" || echo closed)"
}
