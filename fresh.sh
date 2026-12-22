#!/bin/bash
# fresh.sh <version>: the first use of a released Suniye on a fresh Mac. It installs the app as a user does, goes through
# the onboarding, and records three calls with the real permission questions of macOS. It answers those questions, plays
# sound and changes the audio devices, so it runs only on a GitHub machine.
set -u
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "only for a GitHub machine" >&2; exit 1; }
cd "$(dirname "$0")" || exit 1
VERSION=$1
OUT=$PWD/out; mkdir -p "$OUT"
SUPPORT="$HOME/Library/Application Support/Suniye"
ID=dev.suniye.app
N=0

note() { printf '%s  %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$OUT/log.txt"; }
app() { pgrep -x Suniye | head -1; }

# The questions of macOS come from these processes.
questions() {
  local name p
  for name in UserNotificationCenter CoreServicesUIAgent SecurityAgent; do
    for p in $(pgrep -x "$name"); do ./ui text "$p" 2>/dev/null | sed "s/^/$name: /"; done
  done
}
# A picture of the screen, the texts of the app, and the open question.
shot() { # <name>
  N=$((N + 1)); local to; to=$OUT/$(printf '%02d' $N)-$1
  screencapture -x "$to.png"
  {
    # The texts of an app that does not answer would take 20 s.
    if ./ui ping "$(app)" | grep -q '^answers'; then ./ui text "$(app)"; else echo "the app does not answer"; fi
    echo "--- questions of macOS"; questions
    echo "--- windows on the screen"; ./ui windows
  } > "$to.txt" 2>&1
  note "picture $(basename "$to")"
}
question() { # <seconds>: waits for a question of macOS
  local end=$(($(date +%s) + $1)) seen
  while [ "$(date +%s)" -lt "$end" ]; do
    seen=$(questions | grep -v -- '--- window' | tr '\n' '|')
    [ -n "$seen" ] && { note "macOS asks: $seen"; return 0; }
    sleep 0.3
  done
  note "no question in $1 s; on the screen: $(./ui windows | tr '\n' '|')"; return 1
}
answer() { # <button>: presses it, and clicks it when the same question stays
  local how name p before; before=$(questions)
  for how in press click; do
    for name in UserNotificationCenter CoreServicesUIAgent; do
      for p in $(pgrep -x "$name"); do ./ui $how "$p" "$1" && note "answered $1 with a $how"; done
    done
    sleep 1
    [ "$(questions)" != "$before" ] && return 0
  done
  note "!! the question stays"; return 1
}
# What macOS keeps about the app: service, answer (0 no, 2 yes).
permissions() {
  {
    echo "$HOME/Library/Application Support/com.apple.TCC/TCC.db"
    sudo find /private/var/containers/Data/ProtectedSystem -maxdepth 6 -type f -path "*/com.apple.TCC/TCC.db" 2>/dev/null
  } | while IFS= read -r db; do
    sudo sqlite3 "$db" "SELECT service, auth_value FROM access WHERE client = '$ID';" < /dev/null 2>/dev/null | tr '\n' ' '
  done
}
start_app() {
  open /Applications/Suniye.app
  local _; for _ in $(seq 40); do [ -n "$(app)" ] && break; sleep 0.5; done
  [ -n "$(app)" ] || { note "!! the app does not run"; return 1; }
  sleep 3; note "v$(defaults read /Applications/Suniye.app/Contents/Info CFBundleShortVersionString) runs"
}
quit_app() {
  local _ p; p=$(app); [ -n "$p" ] || return 0
  ./ui menu "$p" "Quit Suniye"
  for _ in $(seq 20); do kill -0 "$p" 2>/dev/null || return 0; sleep 0.5; done
  note "!! the app did not quit"; kill -9 "$p"
}
meetings() { ls "$SUPPORT/meetings" 2>/dev/null | sort; }
lines_of() { # <meeting folder>: the lines of each side, and the second of its first line
  python3 -I -c 'import json, sys
rows = [json.loads(l) for l in open(sys.argv[1] + "/segments.jsonl", encoding="utf-8") if l.strip()]
for track in sorted({r["track"] for r in rows}):
    starts = [r["audioStart"] / 16000 for r in rows if r["track"] == track]
    print(track, len(starts), "lines, the first at", round(min(starts), 1), "s;", end=" ")' "$1" 2>&1 | tail -1
}
stop_recording() { ./ui menu "$(app)" "Stop Recording" || ./ui action "$(app)" Stop || note "!! nothing stops the recording"; }
keep() { # <name> <meeting folder>: waits for the end of its transcript, then copies its files
  local end=$(($(date +%s) + 150))
  while [ "$(date +%s)" -lt $end ]; do
    grep -qE '"status" *: *"(done|summaryFailed|noSpeech|notTranscribed)"' "$2/meeting.json" 2>/dev/null && break; sleep 2
  done
  cp "$2"/*.json "$2"/*.jsonl "$2"/*.md "$OUT/$1/" 2>/dev/null
  note "$1: status $(grep -oE '"status" *: *"[a-zA-Z]+"' "$2/meeting.json"); $(lines_of "$2")"
}

install() {
  note "=== install v$VERSION on $(sw_vers -productVersion), $(sysctl -n hw.memsize | awk '{print $1 / 1073741824}') GB, $(sysctl -n machdep.cpu.brand_string)"
  note "$(./ui trusted | tr '\n' ' ')"
  # No event of this test may reach the analytics.
  echo "0.0.0.0 ingest.suniye.kishans.in" | sudo tee -a /etc/hosts > /dev/null
  sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder; sleep 1
  if curl -s -m 5 -o /dev/null https://ingest.suniye.kishans.in/; then note "!! the analytics host still answers"; exit 1; fi
  curl -sSL -o Suniye.dmg "https://github.com/kishanhitk/suniye/releases/download/v$VERSION/Suniye.dmg" || exit 1
  hdiutil attach -nobrowse -readonly -mountpoint "$PWD/dmg" Suniye.dmg > /dev/null || exit 1
  ditto dmg/Suniye.app /Applications/Suniye.app && hdiutil detach dmg > /dev/null
  # Else the app replaces itself with a newer version when it quits.
  defaults write $ID SUEnableAutomaticChecks -bool false; defaults write $ID SUAutomaticallyUpdate -bool false
  # The mark that Safari puts on a download.
  xattr -w com.apple.quarantine "0081;$(printf '%x' "$(date +%s)");Safari;" /Applications/Suniye.app
  note "Gatekeeper: $(spctl --assess --type execute -vv /Applications/Suniye.app 2>&1 | tr '\n' ' ')"
  open /Applications/Suniye.app &
  question 30 && shot gatekeeper && answer Open
  local _; for _ in $(seq 60); do [ -n "$(app)" ] && break; sleep 0.5; done
  if [ -z "$(app)" ]; then
    note "!! the app did not start with the mark of a download"
    xattr -d com.apple.quarantine /Applications/Suniye.app; start_app || exit 1
  fi
}

onboarding() {
  note "=== onboarding"
  ./ui wait "$(app)" "Speak freely." 30 || note "!! no welcome page"
  sleep 2; shot welcome
  ./ui press "$(app)" "Try your first dictation" 5
  question 20 && shot microphone-question && answer Allow
  local start _; start=$(date +%s)
  sleep 5; shot speech-model
  # The practice field shows when the speech model is ready.
  if ./ui wait "$(app)" "Your first dictation" 500; then
    note "the speech model was ready after $(($(date +%s) - start)) s"
  else
    note "!! no speech model after $(($(date +%s) - start)) s"
  fi
  shot practice
  say -o sentence.aiff "Send the report by Friday morning."
  for _ in 1 2; do
    ./ui fn 5 & sleep 1; afplay sentence.aiff; wait $!; sleep 6
    ./ui has "$(app)" "Continue" && break
  done
  shot practiced
  ./ui press "$(app)" "Continue" 3 || ./ui press "$(app)" "Skip for now" 3
  sleep 2; shot dictate-anywhere
  # A user who closes the window here has finished the onboarding, without the Accessibility permission.
  ./ui close "$(app)"; sleep 2
  open /Applications/Suniye.app; sleep 3; shot main-window
}

# One recording of a call that plays completely, with the texts and a picture of the screen every second or two.
call() { # <name> <by hand|call> <times that the call plays> <answer to the question, or none> <seconds before the answer> <second in which the page opens>
  local name=$1 how=$2 times=$3 button=$4 delay=$5 page=$6 player started asked before at files _
  MEETING=
  note "=== $name: started $how, the call plays $times times, answer $button after $delay s"
  mkdir -p "$OUT/$name"; files=$(for _ in $(seq "$times"); do printf 'call.wav '; done); before=$(meetings)
  open /Applications/Suniye.app; sleep 1
  ./ui press "$(app)" main-window-section-meetings 5; sleep 1; shot "$name-list"
  if [ "$how" = call ]; then
    ./us.zoom.xos $files > /dev/null 2>&1 & player=$!; started=$(date +%s)
    ./ui wait "$(app)" "Record this" 25 && shot "$name-card" || note "!! no card for the call"
    ./ui press "$(app)" Record 3 || note "!! no Record button"
  else
    ( for _ in $files; do afplay call.wav; done ) & player=$!; started=$(date +%s)
    sleep 3; ./ui press "$(app)" "Record Meeting" 5 || note "!! no Record Meeting button"
  fi
  note "Record was pressed $(($(date +%s) - started)) s after the call started"
  if question 12; then
    asked=$(date +%s); shot "$name-question"
    sudo sample "$(app)" 1 -file "$OUT/$name/sample.txt" > /dev/null 2>&1
    while [ $(($(date +%s) - asked)) -lt "$delay" ]; do
      note "$(($(date +%s) - asked)) s after the question the app $(./ui ping "$(app)"); the question is $([ -n "$(questions)" ] && echo open || echo gone)"
      sleep $((delay > 60 ? 15 : 2))
    done
    [ "$button" = none ] || answer "$button"
    note "$(($(date +%s) - started)) s after the start of the call; macOS has: $(permissions)"
  fi
  note "the app $(./ui ping "$(app)")"
  # A recording from the card of a call does not open its page.
  while kill -0 $player 2>/dev/null; do
    at=$(($(date +%s) - started))
    if [ -n "$page" ] && [ $at -ge "$page" ]; then
      page=
      [ "$how" != call ] || ./ui menu "$(app)" "Open Meeting Notes" || note "!! no menu item for the page"
      sleep 1; shot "$name-recording"
      ./ui press "$(app)" Transcript 3 || note "!! no Transcript tab"
    fi
    ./ui text "$(app)" > "$OUT/$name/live-$(printf '%03d' $at).txt"; screencapture -x -t jpg "$OUT/$name/live-$(printf '%03d' $at).jpg"
    sleep 1
  done
  sleep 6; shot "$name-end-of-call"
  stop_recording
  sleep 3; shot "$name-stopped"
  MEETING=$(comm -13 <(echo "$before") <(meetings) | tail -1)
  [ -n "$MEETING" ] || { note "!! no new meeting"; return 1; }
  MEETING=$SUPPORT/meetings/$MEETING
  keep "$name" "$MEETING"
  sleep 2; shot "$name-page"
  ./ui press "$(app)" Transcript 3; sleep 1; shot "$name-transcript"
}

forget_answer() { # the next recording asks again
  quit_app; tccutil reset AudioCapture $ID; note "macOS has: $(permissions)"; start_app
}

install
onboarding
note "macOS has: $(permissions)"
call first "by hand" 1 Allow 8 0
# This Mac has no model that writes summaries or answers.
./ui press "$(app)" Summary 3; sleep 1; shot no-model-summary
./ui click "$(app)" "Ask about this meeting" 3; sleep 2; shot no-model-ask
call granted call 1 Allow 0 0
forget_answer
# The app warns after 2 minutes with no sound: first with a toast, then on the page.
call denied call 2 "Don’t Allow" 3 180
forget_answer
call unanswered "by hand" 3 none 210 0
if [ -n "$(questions)" ]; then
  shot late-question; answer Allow
  sleep 10; note "after the late answer the app $(./ui ping "$(app)")"; shot after-the-late-answer
  if [ -n "$MEETING" ] && grep -qE '"status" *: *"(recording|paused)"' "$MEETING/meeting.json"; then
    stop_recording; sleep 3; keep unanswered "$MEETING"
  fi
fi
cp call.json "$OUT/"
note "=== done"
