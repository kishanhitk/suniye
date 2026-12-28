#!/bin/bash
# fresh.sh <version, brew or Suniye.app> <step>...: the first use of Suniye on a fresh Mac. It installs a released version
# as a user does, from its disk image or with Homebrew, or copies a built app. It goes through the onboarding, and records calls with the real permission questions of
# macOS. The steps, in this order: fulldisk othervolume nospace first offline model library granted devices pause hold quit
# denied unanswered late long browsers calendar later reminders files stores disk hour channel update.
# It answers those questions, plays sound, changes the audio devices and restarts the audio service, so it runs only on
# a GitHub machine.
set -u
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "only for a GitHub machine" >&2; exit 1; }
cd "$(dirname "$0")" || exit 1
case $1 in *.app) BUILT=$1; VERSION= ;; *) BUILT=; VERSION=$1 ;; esac
shift; STEPS=" $* "
OUT=$PWD/out; mkdir -p "$OUT"
SUPPORT="$HOME/Library/Application Support/Suniye"
ID=dev.suniye.app
N=0
MEETING=
# With a value, the app starts with no way to one service of macOS (space.sh).
BLOCKED=

note() { printf '%s  %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$OUT/log.txt"; }
app() { pgrep -x Suniye | head -1; }
# Waits for a text of the app. macOS can end the app and open it again, so each try takes the process of that moment.
shows() { # <text> <seconds>
  local end=$(($(date +%s) + $2))
  until ./ui has "$(app)" "$1"; do [ "$(date +%s)" -lt $end ] || return 1; sleep 0.5; done
}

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
  [ -n "$before" ] || { note "!! no question to answer"; return 1; }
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
# The process of the sound: the call, again and again.
play() { # <times>
  ( trap 'kill $! 2>/dev/null; exit' TERM; for _ in $(seq "$1"); do afplay call.wav & wait $!; done ) & player=$!
}
start_app() {
  if [ -n "$BLOCKED" ]; then start_blocked; else open /Applications/Suniye.app; fi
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
meetings() { ls "$SUPPORT/meetings" 2>/dev/null | grep -E '^[0-9a-f]{8}-' | sort; }
lines_of() { # <meeting folder>: the lines of each side, and the seconds of the first and the last one
  python3 -I -c 'import json, sys
rows = [s for r in map(json.loads, filter(str.strip, open(sys.argv[1] + "/segments.jsonl", encoding="utf-8"))) for s in (r if isinstance(r, list) else [r])]
for track in sorted({r["track"] for r in rows}):
    starts = [r["audioStart"] / 16000 for r in rows if r["track"] == track]
    print(track, len(starts), "lines, the first at", round(min(starts), 1), "s, the last at", round(max(starts), 1), "s;", end=" ")' "$1" 2>&1 | tail -1
}
stop_recording() { ./ui menu "$(app)" "Stop Recording" || ./ui action "$(app)" Stop || note "!! nothing stops the recording"; }
keep() { # <name> <meeting folder>: waits for the end of its transcript, then copies its files
  local end=$(($(date +%s) + 150))
  # With no model for the summary, the status stays "summarizing". The transcript is final then.
  while [ "$(date +%s)" -lt $end ]; do
    grep -qE '"status" *: *"(summarizing|done|summaryFailed|noSpeech|notTranscribed|interrupted)"' "$2/meeting.json" 2>/dev/null && break; sleep 2
  done
  cp "$2"/*.json "$2"/*.jsonl "$2"/*.md "$OUT/$1/" 2>/dev/null
  note "$1: status $(grep -oE '"status" *: *"[a-zA-Z]+"' "$2/meeting.json"); $(lines_of "$2")"
}

# Else the app replaces itself with a newer version when it quits.
no_updates() { defaults write $ID SUEnableAutomaticChecks -bool false; defaults write $ID SUAutomaticallyUpdate -bool false; }

install() {
  note "=== install ${BUILT:-v$VERSION} on $(sw_vers -productVersion), $(sysctl -n hw.memsize | awk '{print $1 / 1073741824}') GB, $(sysctl -n machdep.cpu.brand_string)"
  note "$(./ui trusted | tr '\n' ' ')"
  note "free space: $(./space "$HOME")"
  # No event of this test may reach the analytics.
  echo "0.0.0.0 ingest.suniye.kishans.in" | sudo tee -a /etc/hosts > /dev/null
  sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder; sleep 1
  if curl -s -m 5 -o /dev/null https://ingest.suniye.kishans.in/; then note "!! the analytics host still answers"; exit 1; fi
  no_updates
  if [ -n "$BUILT" ]; then
    ditto "$BUILT" /Applications/Suniye.app; start_app || exit 1; return
  fi
  if [ "$VERSION" = brew ]; then
    brew trust --cask kishanhitk/tap/suniye > "$OUT/brew.txt" 2>&1
    brew install --cask kishanhitk/tap/suniye >> "$OUT/brew.txt" 2>&1 || { note "!! $(tail -3 "$OUT/brew.txt" | tr '\n' '|')"; exit 1; }
  else
    local tag=v$VERSION; [ "$VERSION" != tip ] || tag=tip
    curl -sSfL -o Suniye.dmg "https://github.com/kishanhitk/suniye/releases/download/$tag/Suniye.dmg" || exit 1
    hdiutil attach -nobrowse -readonly -mountpoint "$PWD/dmg" Suniye.dmg > /dev/null || exit 1
    ditto dmg/Suniye.app /Applications/Suniye.app && hdiutil detach dmg > /dev/null
    # The mark of a download from Safari after a drag to Applications in Finder. With 0081, the mark before the drag,
    # macOS runs the app from a random read-only folder.
    xattr -w com.apple.quarantine "0181;$(printf '%x' "$(date +%s)");Safari;" /Applications/Suniye.app
  fi
  note "mark of the download: $(xattr -p com.apple.quarantine /Applications/Suniye.app 2>&1)"
  note "build $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' -c 'Print :CFBundleVersion' -c 'Print :CFBundleIdentifier' /Applications/Suniye.app/Contents/Info.plist | tr '\n' ' ')"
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
  local start try; start=$(date +%s)
  sleep 5; shot speech-model
  if ./ui has "$(app)" "Not enough free disk space"; then note "!! the app says that the disk is full: $(./space "$HOME")"; fi
  # The practice field shows when the speech model is ready.
  if ./ui wait "$(app)" "Your first dictation" 500; then
    note "the speech model was ready after $(($(date +%s) - start)) s"
  else
    note "!! no speech model after $(($(date +%s) - start)) s; free space: $(./space "$HOME")"; shot no-speech-model; exit 1
  fi
  shot practice
  say -o sentence.aiff "Send the report by Friday morning."
  for try in 1 2 3; do
    ./ui fn 5 & sleep 1; afplay sentence.aiff; wait $!; sleep 1
    note "press $try of the fn key: the app saw it go down $(grep -c 'hotkey fn down' "$SUPPORT/logs/app.log") times and up $(grep -c 'hotkey fn up' "$SUPPORT/logs/app.log") times"
    sleep 5; ./ui has "$(app)" "Continue" && break
  done
  shot practiced
  ./ui press "$(app)" "Continue" 3 || ./ui press "$(app)" "Skip for now" 3
  sleep 2; shot dictate-anywhere
  # A user who closes the window here has finished the onboarding, without the Accessibility permission.
  ./ui close "$(app)"; sleep 2
  open /Applications/Suniye.app; sleep 3; shot main-window
}

# A change of the audio devices during a call.
change() { # rate <hertz> | restart | ask | pause | resume | hold <milliseconds> | update
  if [ "$1" = update ]; then
    restart_while_recording
  elif [ "$1" = ask ]; then
    ask live-answer "Ask about this meeting so far" "What did I miss?"
  elif [ "$1" = pause ] || [ "$1" = resume ]; then
    ./ui menu "$(app)" "$([ "$1" = pause ] && echo Pause || echo Resume) Recording" || note "!! no menu item for $1"
    note "$(($(date +%s) - started)) s after the start of the call: $1"; sleep 1; shot "$1"
  elif [ "$1" = rate ]; then
    note "$(($(date +%s) - recorded)) s after Record: the rate of the microphone changes. $(./device "$2")"
  elif [ "$1" = hold ]; then
    # The call app gives its sound late, as on a busy Mac.
    ./hiccup "$2" $player || note "!! the call app was not held"
    note "$(($(date +%s) - started)) s after the start of the call, $(($(date +%s) - recorded)) s after Record: the call app stood still for $2 ms"
  else
    sudo killall coreaudiod; note "$(($(date +%s) - recorded)) s after Record: the audio service restarts"
    # The player from before gives no sound any more. A new one needs the devices.
    kill $player
    local _; for _ in $(seq 40); do ./device | grep -q 'microphone: BlackHole.*output: BlackHole' && break; sleep 0.5; done
    SwitchAudioSource -t output -s "BlackHole 2ch" > /dev/null; SwitchAudioSource -t input -s "BlackHole 2ch" > /dev/null
    play 1; sleep 2
    kill -0 $player 2>/dev/null || { note "!! the player ended at once"; play 1; }
    note "$(($(date +%s) - recorded)) s after Record: the call plays again. $(./device)"
  fi
}

# One recording of a call that plays completely, with the texts and a picture of the screen every second or two.
call() { # <name> <by hand|menu|call> <times that the call plays> <answer to the question, or none> <seconds before the answer> <second in which the page opens> [<seconds after Record>:<change>]...
  local name=$1 how=$2 times=$3 button=$4 delay=$5 page=$6 asked= player started recorded before at files next end asking seen _
  shift 6
  MEETING=
  note "=== $name: started $how, the call plays $times times, answer $button after $delay s"
  mkdir -p "$OUT/$name"; files=${CALL_FILES:-$(for _ in $(seq "$times"); do printf 'call.wav '; done)}; before=$(meetings)
  open /Applications/Suniye.app; sleep 1
  ./ui press "$(app)" main-window-section-meetings 5; sleep 1; shot "$name-list"
  if [ "$how" = call ]; then
    ./us.zoom.xos $files > /dev/null 2>&1 & player=$!; started=$(date +%s)
    ./ui wait "$(app)" "Record this" 25 && shot "$name-card" || note "!! no card for the call"
    ./ui press "$(app)" Record 3 || note "!! no Record button"
  else
    play "$times"; started=$(date +%s); sleep 3
    if [ "$how" = menu ]; then
      ./ui close "$(app)"; ./ui menu "$(app)" "Record Meeting" || note "!! no Record Meeting in the menu bar"
    else
      ./ui press "$(app)" "Record Meeting" 5 || note "!! no Record Meeting button"
    fi
  fi
  recorded=$(date +%s); note "Record was pressed $((recorded - started)) s after the call started"
  if question 12; then
    asked=$(date +%s); shot "$name-question"
    # A sample holds the app for most of a second, so only an app that does not answer gets one.
    case $(./ui ping "$(app)") in NO*) sudo sample "$(app)" 1 -file "$OUT/$name/sample.txt" > /dev/null 2>&1 ;; esac
    while [ $(($(date +%s) - asked)) -lt "$delay" ]; do
      note "$(($(date +%s) - asked)) s after the question the app $(./ui ping "$(app)"); the question is $([ -n "$(questions)" ] && echo open || echo gone)"
      sleep $((delay > 60 ? 15 : 2))
    done
    [ "$button" = none ] || answer "$button"
    note "$(($(date +%s) - started)) s after the start of the call; macOS has: $(permissions)"
  fi
  note "the app $(./ui ping "$(app)")"
  end=$((started + times * CALL_SECONDS + 120)); asking=$(questions)
  # A recording from the card of a call or from the menu bar does not open its page.
  while kill -0 $player 2>/dev/null; do
    [ "$(date +%s)" -lt $end ] || { note "!! the player did not end"; kill $player; break; }
    at=$(($(date +%s) - started))
    if [ -n "$page" ] && [ $at -ge "$page" ]; then
      page=
      [ "$how" = "by hand" ] || ./ui menu "$(app)" "Open Meeting Notes" || note "!! no menu item for the page"
      sleep 1; shot "$name-recording"
      ./ui press "$(app)" Transcript 3 || note "!! no Transcript tab"
    fi
    next=${1:-}
    if [ -n "$next" ] && [ $(($(date +%s) - recorded)) -ge "${next%%:*}" ]; then
      shift; change ${next#*:}
    fi
    ./ui text "$(app)" > "$OUT/$name/live-$(printf '%03d' $at).txt"; screencapture -x -t jpg "$OUT/$name/live-$(printf '%03d' $at).jpg"
    echo "$at s: $(./ui ping "$(app)")" >> "$OUT/$name/answers.txt"
    echo "$at s: $(./ui card "$(app)")" >> "$OUT/$name/card.txt"
    seen=$(questions)
    if [ "$seen" != "$asking" ]; then
      note "$at s after the start of the call the question of macOS changed: $(echo "$seen" | tr '\n' '|')"
      # A slow machine asks later than the wait above.
      if [ -z "$asked" ] && [ -n "$seen" ] && [ "$button" != none ]; then
        asked=$(date +%s); shot "$name-question"; sleep "$delay"; answer "$button"; seen=$(questions)
      fi
      asking=$seen
    fi
    sleep 1
  done
  sleep 6; shot "$name-end-of-call"
  MEETING=$(comm -13 <(echo "$before") <(meetings) | tail -1)
  [ -n "$MEETING" ] || { note "!! no new meeting"; return 1; }
  MEETING=$SUPPORT/meetings/$MEETING
  # The app deletes the audio when the transcript is written.
  python3 -I levels.py "$MEETING" > "$OUT/$name/levels.txt" 2>&1; note "$(tail -4 "$OUT/$name/levels.txt" | tr '\n' ';')"
  stop_recording
  sleep 3; shot "$name-stopped"; echo "stopped: $(./ui card "$(app)")" >> "$OUT/$name/card.txt"
  keep "$name" "$MEETING"
  sleep 2; shot "$name-page"
  ./ui press "$(app)" Transcript 3; sleep 1; shot "$name-transcript"
}

# The call app gives its sound late for a moment: two times while people talk, two times in a minute of silence, and once in
# the talk after it.
hold() {
  python3 -I -c 'import wave
with wave.open("quiet.wav", "wb") as quiet:
    quiet.setparams((1, 2, 48000, 0, "NONE", "")); quiet.writeframes(bytes(2 * 48000 * 60))'
  CALL_FILES="call.wav quiet.wav call.wav" call hold call 3 Allow 0 0 "30:hold 100" "60:hold 100" \
    "$((CALL_SECONDS + 10)):hold 100" "$((CALL_SECONDS + 48)):hold 100" "$((CALL_SECONDS + 100)):hold 400"
  note "the log of the app: $(grep -E 'system audio tap' "$SUPPORT/logs/app.log" | tail -3 | tr '\n' '|')"
}

# The Ask field of a Mac with no model is dimmed. Which of these opens the panel about the model?
ask_field() {
  local how before after; before=$(./ui text "$(app)" | sort)
  for how in 0.5 0.1 0.95 command-j; do
    if [ $how = command-j ]; then ./ui key 38 command; else note "$(./ui click "$(app)" "Ask about this meeting" 3 $how | tr '\n' ';')"; fi
    sleep 2; after=$(./ui text "$(app)" | sort)
    note "Ask field, $how: new on the page: $(comm -13 <(echo "$before") <(echo "$after") | tr '\n' '|')"
    shot "ask-$how"; ./ui key 53; sleep 1
  done
}

# A question as a user types it: a click into the field, the keys, Return. The page says "Reading ..." while the model works.
ask() { # <picture> <field> <question>
  local before from took; before=$(./ui text "$(app)" | sort)
  note "$(./ui click "$(app)" "$2" 5 | tail -1)"; sleep 1
  ./ui type "$3"; sleep 0.5; ./ui key 36; from=$(date +%s)
  ./ui wait "$(app)" "Reading " 5 || note "!! nothing reads after Return"
  while ./ui has "$(app)" "Reading " && [ $(($(date +%s) - from)) -lt 300 ]; do sleep 1; done
  took=$(($(date +%s) - from)); sleep 1; shot "$1"
  note "\"$3\" took $took s: $(comm -13 <(echo "$before") <(./ui text "$(app)" | sort) | tr '\n' '|')"
}
# The model for summaries and answers, with the button that the page of the first meeting shows.
model() {
  local from state seen
  note "=== model: download, summary, questions"
  ./ui press "$(app)" Summary 3
  ./ui press "$(app)" "Download*" 5 || { note "!! no Download button"; return 1; }
  from=$(date +%s); sleep 4; shot model-download
  while [ $(($(date +%s) - from)) -lt 1800 ]; do
    state=$(grep -oE '"status" *: *"[a-zA-Z]+"' "$MEETING/meeting.json")
    case $state in *done* | *summaryFailed*) break ;; esac
    seen=$(./ui text "$(app)" | sed -n '/RadioButton Transcript/,/field Ask/p' | grep -v '^\[' | head -4 | tr '\n' '|')
    note "$(($(date +%s) - from)) s: $seen"
    case $seen in *"Download failed"*) note "press Download again"; ./ui press "$(app)" "Download*" 5 ;; esac
    sleep 15
  done
  note "the summary: $state after $(($(date +%s) - from)) s; $(pgrep -l llama-server | tr '\n' ' ')"
  sleep 2; shot model-summary; mkdir -p "$OUT/model"; cp "$MEETING"/*.md "$MEETING/meeting.json" "$OUT/model/" 2>/dev/null
  ask answer-decide "Ask about this meeting" "What did we decide?"
  ask answer-task "Ask about this meeting" "what does Daniel have to do"
  ask answer-date "Ask about this meeting" "When do we launch, and where?"
  ask answer-summary "Ask about this meeting" "tldr"
  ask answer-absent "Ask about this meeting" "What did they say about the office party?"
  ./ui press "$(app)" "Back to Meetings" 3; sleep 1
  ask answer-library "Ask your meetings" "What did we decide about the price?"
  # The page that is open while the model writes: the transcript, the summary, the list.
  call live "by hand" 1 none 0 0 "70:ask"
  summary_ends live
  call again "by hand" 1 none 0 0 "70:ask"
  ./ui press "$(app)" Summary 3 || note "!! no Summary tab"
  summary_ends again
  call plain "by hand" 1 none 0 0 "70:ask"
  ./ui press "$(app)" main-window-section-meetings 5 || note "!! no Meetings section"
  summary_ends plain
}
# The end of the summary of the last recording. When it fails, the user presses Try Again.
summary_ends() { # <name>
  local from try state
  for try in 1 2 3; do
    from=$(date +%s); state=
    while [ $(($(date +%s) - from)) -lt 420 ]; do
      state=$(grep -oE '"status" *: *"[a-zA-Z]+"' "$MEETING/meeting.json"); case $state in *done* | *summaryFailed*) break ;; esac
      sleep 2
    done
    ./ui press "$(app)" Summary 3; sleep 1; shot "$1-summary-$try"
    note "$1: the summary, try $try: $state after $(($(date +%s) - from)) s; $(pgrep -l llama-server | tr '\n' ' ')"
    case $state in *summaryFailed*) ./ui press "$(app)" "Try Again" 5 || note "!! no Try Again button"; sleep 3 ;; *) return 0 ;; esac
  done
}

quit_while_macos_asks() {
  local player before p end from new
  note "=== quit: Quit Suniye while macOS asks"
  mkdir -p "$OUT/quit"; before=$(meetings); touch before-quit
  open /Applications/Suniye.app; sleep 1
  ./ui press "$(app)" main-window-section-meetings 5; play 2; sleep 1
  ./ui press "$(app)" "Record Meeting" 5 || note "!! no Record Meeting button"
  question 12 || { kill $player; return 1; }
  sleep 8; p=$(app); note "the app $(./ui ping "$p")"
  ./ui menu "$p" "Quit Suniye" || note "!! the menu of the app does not open"
  sleep 2; shot quit-dialog
  end=$(($(date +%s) + 60))
  until ./ui press "$p" "Stop and Quit" 1; do
    kill -0 "$p" 2>/dev/null || { note "!! the app quit with no question of its own"; break; }
    [ "$(date +%s)" -lt $end ] || { note "!! no Stop and Quit button"; break; }
  done
  from=$(date +%s)
  while kill -0 "$p" 2>/dev/null && [ $(($(date +%s) - from)) -lt 60 ]; do sleep 0.2; done
  if kill -0 "$p" 2>/dev/null; then
    note "!! the app still runs after 60 s"
    sudo sample "$p" 1 -file "$OUT/quit/sample.txt" > /dev/null 2>&1; kill -9 "$p"
  else
    note "the app was gone $(($(date +%s) - from)) s after Stop and Quit"
  fi
  kill $player
  # macOS writes the report of a crash some seconds after it.
  sleep 10; note "crash reports: $(find "$HOME/Library/Logs/DiagnosticReports" /Library/Logs/DiagnosticReports -newer before-quit -iname '*suniye*' 2>/dev/null | tr '\n' ' ')"
  note "the question is $([ -n "$(questions)" ] && echo open || echo gone)"
  [ -z "$(questions)" ] || answer Allow
  start_app; ./ui press "$(app)" main-window-section-meetings 5; sleep 2; shot quit-list
  new=$(comm -13 <(echo "$before") <(meetings) | tail -1)
  [ -n "$new" ] || { note "!! no new meeting"; return 1; }
  ./ui press "$(app)" "Finish Transcript" 3 || note "!! no Finish Transcript button"
  sleep 3; keep quit "$SUPPORT/meetings/$new"
  shot quit-finished
}

# A meeting of one hour. The microphone hears the call from the speakers, so both tracks have speech all the time.
hour() {
  local player started recorded before p minute=0
  note "=== hour: a call of $(python3 -I -c 'import json; print(round(json.load(open("hour.json"))[-1]["end"] / 60, 1))') minutes, recorded by hand"
  mkdir -p "$OUT/hour"; cp hour.json "$OUT/hour/"; before=$(meetings)
  open /Applications/Suniye.app; sleep 1; p=$(app)
  ./ui press "$p" main-window-section-meetings 5; sleep 1
  afplay hour.wav & player=$!; started=$(date +%s)
  sleep 3; ./ui press "$p" "Record Meeting" 5 || note "!! no Record Meeting button"
  recorded=$(date +%s); note "Record was pressed $((recorded - started)) s after the call started"
  question 12 && answer Allow
  sleep 3; ./ui press "$p" Transcript 3 || note "!! no Transcript tab"
  MEETING=$SUPPORT/meetings/$(comm -13 <(echo "$before") <(meetings) | tail -1)
  echo "minute,memory MB,footprint MB,CPU s,threads,slowest answer ms,live lines,end of the last line s,recorded s" > "$OUT/hour/samples.csv"
  while kill -0 $player 2>/dev/null; do
    kill -0 "$p" 2>/dev/null || { note "!! the app is gone"; kill $player; return 1; }
    if [ $(($(date +%s) - recorded)) -ge $((minute * 60)) ]; then
      sample_hour $minute "$p" $recorded
      [ $((minute % 10)) = 5 ] && shot "hour-$minute"
      minute=$((minute + 1))
    fi
    sleep 2
  done
  sleep 10; shot hour-end; sample_hour $minute "$p" $recorded
  python3 -I levels.py "$MEETING" > "$OUT/hour/levels.txt" 2>&1; note "$(tail -4 "$OUT/hour/levels.txt" | tr '\n' ';')"
  stop_recording; started=$(date +%s)
  # Up to 20 minutes for the lines that are left and the last pass.
  while grep -qE '"status" *: *"(recording|finishing)"' "$MEETING/meeting.json" && [ $(($(date +%s) - started)) -lt 1200 ]; do sleep 1; done
  note "the transcript was ready $(($(date +%s) - started)) s after Stop"
  sample_hour after "$p" $recorded
  keep hour "$MEETING"
  ./ui press "$p" Transcript 3; sleep 2; shot hour-transcript
}
sample_hour() { # <minute> <process> <time of Record>
  echo "$1,$(ps -o rss= -p "$2" | awk '{printf "%d", $1 / 1024}'),$(sudo footprint -p "$2" 2>/dev/null | awk '/phys_footprint:/ {print $2 $3; exit}'),$(ps -o time= -p "$2" | awk -F'[:.]' '{print $1 * 60 + $2}'),$(ps -M -p "$2" | wc -l | tr -d ' '),$(./answer "$2" 20 100),$(python3 -I -c 'import json, sys
rows = [s for r in map(json.loads, filter(str.strip, open(sys.argv[1] + "/segments.jsonl", encoding="utf-8"))) for s in (r if isinstance(r, list) else [r])]
print(len(rows), round(max((r["audioEnd"] for r in rows), default=0) / 16000), sep=",")' "$MEETING" 2>/dev/null || echo "0,0"),$(($(date +%s) - $3))" >> "$OUT/hour/samples.csv"
}

forget_answer() { # the next recording asks again
  quit_app; tccutil reset AudioCapture $ID; note "macOS has: $(permissions)"; start_app
}

. ./personal.sh
. ./browsers.sh
. ./stores.sh
. ./disk.sh
. ./silence.sh
. ./offline.sh
. ./library.sh
. ./update.sh
. ./space.sh
. ./drawing.sh

step() { case $STEPS in *" $1 "*) return 0 ;; *) return 1 ;; esac; }

CALL_SECONDS=$(python3 -I -c 'import json; print(round(json.load(open("call.json"))[-1]["end"]))') || exit 1
cp call.json "$OUT/"
install
step fulldisk && full_disk
step othervolume && other_volume
step nospace && no_space_service
onboarding
note "macOS has: $(permissions)"
step nospace && blocked_recording
if step first; then
  call first "by hand" 1 Allow 8 0
  # This Mac has no model that writes summaries or answers.
  ./ui press "$(app)" Summary 3; sleep 1; shot no-model-summary
  ask_field
fi
step drawing && drawing
step offline && offline
step model && model
step cursor && cursor
step library && library
step granted && call granted call 1 Allow 0 0
step devices && call devices "by hand" 2 Allow 0 0 "25:rate 24000" "50:rate 48000" "75:restart"
step pause && call pause menu 1 Allow 0 0 "25:pause" "40:resume" "60:pause" "70:resume"
step hold && hold
step quit && { forget_answer; quit_while_macos_asks; }
# The app warns after 2 minutes with no sound: first with a toast, then on the page.
step denied && { forget_answer; call denied call 2 "Don’t Allow" 3 180; }
# macOS gives up the first start after 180 s. The answer comes after that, while the meeting still records.
step unanswered && { forget_answer; call unanswered "by hand" 4 Allow 210 0; }
# In one run the call track went silent 125 s after such a late answer.
step late && { forget_answer; watched_call late "by hand" Allow 210; }
step long && watched_call long call none 0
step browsers && browsers
step calendar && { calendar; calendar_denied; }
step later && calendar_later
step reminders && { reminders; reminders_denied; }
step files && files
step stores && stores
step disk && disk
step hour && hour
step channel && tip_channel
step update && update
note "=== done"
