# after.sh: the rows of the meeting page after a call that need real clicks. fresh.sh reads this file.
# An answer that Suniye cannot save or remove, an import that a quit stops, the import of a call of one hour,
# and an Ask about a speaker of a long transcript. The job of GitHub ends after 120 min, so the waits end at
# LIMIT seconds of fresh.sh.
LIMIT=6000

# The panel takes no keys from ui, so the file is on the Desktop and the clicks choose it.
DESK=$HOME/Desktop
import_file() { # <file name on the Desktop>: the Import panel with this file
  to_list; ./ui press "$(app)" "Import…" 3 || { note "!! no Import button"; return 1; }
  sleep 3; ./ui left "$(app)" Desktop 5 || { note "!! no Desktop in the panel"; shot "panel-no-desktop"; return 1; }
  # The panel can hide the extension.
  sleep 2; ./ui click "$(app)" "${1%%.*}*" 5 || { note "!! no $1 in the panel"; shot "panel-no-file"; return 1; }
  sleep 1; shot "panel-$1"; ./ui click "$(app)" Open 3 || note "!! no Open button"
  sleep 2
  if ./ui has "$(app)" "New Folder" 1; then note "!! the panel is still open after Open"; shot "panel-open"; return 1; fi
}
status_of() { grep -oE '"status" *: *"[a-zA-Z]+"' "$1/meeting.json" 2>/dev/null | grep -oE '[a-zA-Z]+"$' | tr -d '"'; }
new_meeting() { comm -13 <(echo "$before") <(meetings) | tail -1; }
memory() { # <process>: resident and footprint MB
  [ -n "$1" ] || { echo "-,-"; return; }
  echo "$(ps -o rss= -p "$1" | awk '{printf "%d", $1 / 1024}'),$(sudo footprint -p "$1" 2>/dev/null | awk '/phys_footprint:/ {print $2 $3; exit}')"
}

# Row 506: the answer file of a folder that Suniye cannot write.
answer_file() {
  local file=$MEETING/answer.json
  note "=== answer file"
  [ "$(status_of "$MEETING")" = done ] || { note "!! 506: the meeting has no summary, so its page can show another Try Again"; return 1; }
  [ -f "$file" ] || ask answer-first "Ask about this meeting" "What did we decide?"
  [ -f "$file" ] || { note "!! no answer.json after the answer"; return 1; }
  chmod 555 "$MEETING"
  ./ui press "$(app)" Close 3 || note "!! no Close button on the answer"
  if ./ui wait "$(app)" "Couldn’t remove the last answer." 10; then note "506: the remove failure shows"; else note "!! 506: no remove failure"; fi
  shot answer-remove-failed
  chmod 755 "$MEETING"; ./ui press "$(app)" "Try Again" 3 || note "!! no Try Again"; sleep 2
  if [ -f "$file" ]; then note "!! 506: answer.json stays after Try Again"; else note "506: answer.json is gone after Try Again"; fi
  if ./ui has "$(app)" "Couldn’t remove" 1; then note "!! 506: the remove notice stays"; else note "506: the remove notice is gone"; fi
  shot answer-removed
  chmod 555 "$MEETING"
  ask answer-unsaved "Ask about this meeting" "Who does what next?"
  if ./ui wait "$(app)" "Couldn’t save this answer." 10; then note "506: the save failure shows"; else note "!! 506: no save failure"; fi
  shot answer-save-failed
  chmod 755 "$MEETING"; ./ui press "$(app)" "Try Again" 3 || note "!! no Try Again"; sleep 2
  if grep -q 'Who does what next' "$file" 2>/dev/null; then note "506: answer.json has the question after Try Again"; else note "!! 506: answer.json does not have the question after Try Again"; fi
  if ./ui has "$(app)" "Couldn’t save" 1; then note "!! 506: the save notice stays"; else note "506: the save notice is gone"; fi
  shot answer-saved
  chmod 755 "$MEETING"
}

# Row 59: an import that a quit stops is gone at the next launch.
quit_import() {
  local end staging=$SUPPORT/meetings/.imports
  note "=== quit during an import"
  before=$(meetings); import_file hour.m4a || return 1
  end=$(($(date +%s) + 90))
  until ./ui text "$(app)" | grep -qi 'transcrib'; do
    [ "$(date +%s)" -lt $end ] || { note "!! no transcribing card in 90 s"; break; }
    sleep 1
  done
  shot quit-import-card
  note "59: before the quit, the staging folder has: $(ls -A "$staging" 2>/dev/null | tr '\n' ' ')"
  quit_app; start_app; to_list; sleep 3; shot quit-import-after
  if [ -e "$staging" ]; then note "!! 59: the staging folder stays: $(ls -A "$staging" | tr '\n' ' ')"; else note "59: the staging folder is gone"; fi
  if [ -n "$(new_meeting)" ]; then note "!! 59: a new meeting: $(new_meeting)"; else note "59: no new meeting"; fi
  if ./ui text "$(app)" | grep -q 'hour.m4a'; then note "!! 59: a card for hour.m4a"; else note "59: no card for hour.m4a"; fi
}

# The import of a call of one hour: times, memory, the answer of the app while it works, and the transcript.
hour_import() {
  local from p new= at shown= summarized= minute=0 m
  note "=== hour import"
  mkdir -p "$OUT/hour-import"; cp hour.json "$OUT/hour-import/"
  before=$(meetings); import_file hour.m4a || return 1; from=$(date +%s); p=$(app)
  echo "seconds,app memory MB,app footprint,llama-server memory MB,llama-server footprint,answer of the app,new meeting status" > "$OUT/hour-import/samples.csv"
  while [ $(($(date +%s) - from)) -lt 3600 ] && [ $SECONDS -lt $LIMIT ]; do
    kill -0 "$p" 2>/dev/null || { note "!! the app is gone"; return 1; }
    at=$(($(date +%s) - from))
    [ -n "$new" ] || new=$(new_meeting)
    if [ -z "$new" ] && [ $at -gt 60 ] && ! ./ui has "$p" "hour.m4a" 1 && [ -z "$(new_meeting)" ]; then note "!! the import ended with no meeting"; shot hour-import-failed; return 1; fi
    if [ -n "$new" ] && [ -z "$shown" ]; then shown=$at; note "the meeting shows $at s after the import"; shot hour-import-shown; fi
    m=$([ -n "$new" ] && status_of "$SUPPORT/meetings/$new")
    echo "$at,$(memory "$p"),$(memory "$(pgrep -x llama-server | head -1)"),$(./ui ping "$p" | tr ',' ' '),$m" >> "$OUT/hour-import/samples.csv"
    if [ $((at / 300)) -ge $minute ]; then
      shot "hour-import-$((at / 60))"; ./ui text "$p" > "$OUT/hour-import/text-$at.txt"; minute=$((minute + 1))
    fi
    case $m in done | summaryFailed | noSpeech) summarized=$at; break ;; esac
    sleep 5
  done
  [ -n "$new" ] || { note "!! no meeting after $(($(date +%s) - from)) s"; return 1; }
  note "the summary: $m after ${summarized:-$(($(date +%s) - from))} s"
  cp "$SUPPORT/meetings/$new"/*.json "$SUPPORT/meetings/$new"/*.jsonl "$SUPPORT/meetings/$new"/*.md "$OUT/hour-import/" 2>/dev/null
  note "hour import: $(lines_of "$SUPPORT/meetings/$new")"
  to_list; open_meeting "$SUPPORT/meetings/$new"; ./ui press "$(app)" Summary 3; sleep 2; shot hour-import-summary
  ./ui press "$(app)" Transcript 3; sleep 2; shot hour-import-transcript
}

after_call() {
  note "=== after call"
  mkdir -p "$OUT/after"; quit_app; start_app
  mkdir -p "$DESK"; afconvert -f m4af -d aac call.wav "$DESK/short.m4a"; afconvert -f m4af -d aac hour.wav "$DESK/hour.m4a"
  before=$(meetings); import_file short.m4a || return 1; shot after-short-importing
  local end=$(($(date +%s) + 300))
  while MEETING=$(new_meeting); [ -z "$MEETING" ] && [ "$(date +%s)" -lt $end ]; do sleep 2; done
  [ -n "$MEETING" ] || { note "!! the short import made no meeting"; return 1; }
  MEETING=$SUPPORT/meetings/$MEETING; keep after "$MEETING"
  to_list; open_meeting "$MEETING"; ./ui press "$(app)" Summary 3
  ./ui press "$(app)" "Download*" 5 || { note "!! no Download button"; return 1; }
  end=$(($(date +%s) + 900))
  until case $(status_of "$MEETING") in done | summaryFailed) true ;; *) false ;; esac; do
    [ "$(date +%s)" -lt $end ] || { note "!! no summary in 15 min"; break; }
    sleep 5
  done
  note "the short meeting: $(status_of "$MEETING")"; shot after-short-summary
  answer_file
  quit_import
  hour_import
  speaker_ask
}

# Row 77: Ask reads the spoken text of a long transcript, not the names. The same hour as a .vtt with its speakers.
speaker_ask() {
  [ $SECONDS -lt $((LIMIT - 480)) ] || { note "77: not run, no time left in the job"; return 0; }
  note "=== speaker ask"
  python3 -I -c 'import json
def t(s): return "%02d:%02d:%06.3f" % (s // 3600, s % 3600 // 60, s % 60)
print("WEBVTT\n")
for i, r in enumerate(json.load(open("hour.json")), 1): print("%d\n%s --> %s\n<v %s>%s\n" % (i, t(r["start"]), t(r["end"]), r["name"], r["text"]))' > "$DESK/committee.vtt" || { note "!! no committee.vtt"; return 1; }
  before=$(meetings); import_file committee.vtt || return 1
  local end=$(($(date +%s) + 120))
  while MEETING=$(new_meeting); [ -z "$MEETING" ] && [ "$(date +%s)" -lt $end ]; do sleep 2; done
  [ -n "$MEETING" ] || { note "!! 77: the .vtt made no meeting"; return 1; }
  MEETING=$SUPPORT/meetings/$MEETING
  note "77: $(lines_of "$MEETING") speakers: $(python3 -I -c 'import json, sys; print(sorted({json.loads(l).get("speaker") or "-" for l in open(sys.argv[1] + "/segments.jsonl") if l.strip()}))' "$MEETING")"
  to_list; open_meeting "$MEETING"; sleep 2
  ask speaker-ask "Ask about this meeting" "What did Priya say?"
}
