#!/bin/bash
# two.sh <version, or tip> <step>...: records calls with two sides in the app. "You" speaks into the test microphone and
# the others speak in the call, which plays to the default output. Steps, in this order:
#   c2 c5            a call, with the call on headphones (the test output says it is Bluetooth)
#   model            downloads the local model with the last meeting, then asks two questions about it
#   c5-ask           C5 on headphones, with a question during the call, then its summary and the two questions
#   c2-speakers      C2 on speakers: the microphone also hears the call, quieter
# It answers the questions of macOS, changes the audio devices and restarts the audio service, so it runs only on a
# GitHub machine.
set -u -o pipefail
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "only for a GitHub machine" >&2; exit 1; }
cd "$(dirname "$0")" || exit 1
VERSION=$1; shift; STEPS=" $* "
OUT=$PWD/out; mkdir -p "$OUT"
SUPPORT="$HOME/Library/Application Support/Suniye"
APP=/Applications/Suniye.app
ID=
MEETING=

note() { printf '%s  %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$OUT/log.txt"; }
app() { pgrep -x Suniye | head -1; }
questions() {
  local name p
  for name in UserNotificationCenter CoreServicesUIAgent SecurityAgent; do
    for p in $(pgrep -x "$name"); do ./ui text "$p" 2>/dev/null | sed "s/^/$name: /"; done
  done
}
N=0
shot() { # <name>: a picture of the screen and the texts of the app
  N=$((N + 1)); local to; to=$OUT/$(printf '%02d' $N)-$1
  screencapture -x "$to.png"
  { ./ui text "$(app)"; echo "--- questions of macOS"; questions; } > "$to.txt" 2>&1
  note "picture $(basename "$to")"
}
question() { # <seconds>
  local end=$(($(date +%s) + $1)) seen
  while [ "$(date +%s)" -lt "$end" ]; do
    seen=$(questions | tr '\n' '|')
    [ -n "$seen" ] && { note "macOS asks: $seen"; return 0; }
    sleep 0.3
  done
  return 1
}
answer() { # <button>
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
start_app() {
  open "$APP"
  local _; for _ in $(seq 40); do [ -n "$(app)" ] && break; sleep 0.5; done
  [ -n "$(app)" ] || { note "!! the app does not run"; return 1; }
  sleep 3
}
quit_app() {
  local _ p; p=$(app); [ -n "$p" ] || return 0
  ./ui menu "$p" "Quit Suniye"
  for _ in $(seq 20); do kill -0 "$p" 2>/dev/null || return 0; sleep 0.5; done
  note "!! the app did not quit"; kill -9 "$p"
}
meetings() { ls "$SUPPORT/meetings" 2>/dev/null | grep -E '^[0-9a-f]{8}-' | sort; }
status() { grep -oE '"status" *: *"[a-zA-Z]+"' "$MEETING/meeting.json" 2>/dev/null | grep -oE '"[a-zA-Z]+"$' | tr -d '"'; }

install() {
  local tag=v$VERSION; [ "$VERSION" != tip ] || tag=tip
  note "=== install $tag on macOS $(sw_vers -productVersion), $(sysctl -n hw.memsize | awk '{print $1 / 1073741824}') GB, $(sysctl -n machdep.cpu.brand_string)"
  note "$(./ui trusted | tr '\n' ' ')"
  curl -sSfL -o Suniye.dmg "https://github.com/$GITHUB_REPOSITORY/releases/download/$tag/Suniye.dmg" || exit 1
  hdiutil attach -nobrowse -readonly -mountpoint "$PWD/dmg" Suniye.dmg > /dev/null || exit 1
  ditto dmg/Suniye.app "$APP" && hdiutil detach dmg > /dev/null
  ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")
  note "build $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist" | tr '\n' ' ')$ID"
  # No event of this test may reach the analytics.
  local host; host=$(/usr/libexec/PlistBuddy -c 'Print :SuniyeAnalyticsEndpointURL' "$APP/Contents/Info.plist" | sed -E 's#^[a-z]+://([^/:]+).*#\1#')
  [ -n "$host" ] || { note "!! no analytics host in the app"; exit 1; }
  echo "0.0.0.0 $host" | sudo tee -a /etc/hosts > /dev/null
  sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder; sleep 1
  if curl -s -m 5 -o /dev/null "https://$host/"; then note "!! the analytics host still answers"; exit 1; fi
  defaults write "$ID" SUEnableAutomaticChecks -bool false; defaults write "$ID" SUAutomaticallyUpdate -bool false
  # The audio files stay after the transcript, for the check of the sides.
  defaults write "$ID" dev.suniye.meeting.settings -data "$(printf '{"audioRetention":"sevenDays"}' | xxd -p | tr -d '\n')"
  xattr -w com.apple.quarantine "0081;$(printf '%x' "$(date +%s)");Safari;" "$APP"
  note "Gatekeeper: $(spctl --assess --type execute -vv "$APP" 2>&1 | tr '\n' ' ')"
  open "$APP" &
  question 30 && shot gatekeeper && answer Open
  local _; for _ in $(seq 60); do [ -n "$(app)" ] && break; sleep 0.5; done
  if [ -z "$(app)" ]; then
    note "!! the app did not start with the mark of a download"
    xattr -d com.apple.quarantine "$APP"; start_app || exit 1
  fi
}

onboarding() {
  note "=== onboarding, with BlackHole 2ch as the microphone"
  SwitchAudioSource -t input -s "BlackHole 2ch" > /dev/null; SwitchAudioSource -t output -s "BlackHole 2ch" > /dev/null
  ./ui wait "$(app)" "Speak freely." 30 || note "!! no welcome page"
  sleep 2; shot welcome
  ./ui press "$(app)" "Try your first dictation" 5
  question 20 && shot microphone-question && answer Allow
  local start try; start=$(date +%s)
  if ./ui wait "$(app)" "Your first dictation" 500; then
    note "the speech model was ready after $(($(date +%s) - start)) s"
  else
    note "!! no speech model after $(($(date +%s) - start)) s"
  fi
  say -o sentence.aiff "Send the report by Friday morning."
  for try in 1 2 3; do
    ./ui fn 5 & sleep 1; afplay sentence.aiff; wait $!; sleep 6
    ./ui has "$(app)" "Continue" && break
  done
  shot practiced
  ./ui press "$(app)" "Continue" 3 || ./ui press "$(app)" "Skip for now" 3
  sleep 2; ./ui close "$(app)"; sleep 2
}

ask() { # <picture> <field> <question>: as a user types it
  local before from took; before=$(./ui text "$(app)" | sort)
  ./ui click "$(app)" "$2" 5 > /dev/null; sleep 1
  ./ui type "$3"; sleep 0.5; ./ui key 36; from=$(date +%s)
  ./ui wait "$(app)" "Reading " 5 || note "!! nothing reads after Return"
  while ./ui has "$(app)" "Reading " && [ $(($(date +%s) - from)) -lt 300 ]; do sleep 1; done
  took=$(($(date +%s) - from)); sleep 1; shot "$1"
  note "\"$3\" took $took s: $(comm -13 <(echo "$before") <(./ui text "$(app)" | sort) | tr '\n' '|')"
}

# One call: the voice on the test microphone, the call on the default output, both from their first sample at once.
record() { # <name> <call folder> <headphones|speakers> [<second of the call> <question during the call>]
  local name=$1 call=$2 place=$3 ask_at=${4:-} asked=${5:-} out=$OUT/$1 before player at last_shot=-10 echo= output="Test Headphones"
  note "=== $name: $call, the call on $place"
  MEETING=; mkdir -p "$out"
  [ "$place" = speakers ] && { echo=echo; output="BlackHole 2ch"; }
  quit_app
  python3 -I prepare.py "calls/$call" "prep/$name" $echo 2>&1 | tee -a "$OUT/log.txt" || { note "!! prepare.py failed"; return 1; }
  testmic/build.sh "prep/$name/voice.f32" 2>&1 | tee -a "$OUT/log.txt" || { note "!! the test microphone was not installed"; return 1; }
  SwitchAudioSource -t input -s "Test Voice" > /dev/null && SwitchAudioSource -t output -s "$output" > /dev/null \
    && ./mic voice off || { note "!! the devices were not set"; return 1; }
  note "devices: $(./device)"
  start_app || return 1
  before=$(meetings)
  ./ui press "$(app)" main-window-section-meetings 5; sleep 1
  ./ui press "$(app)" "Record Meeting" 5 || { note "!! no Record Meeting button"; shot "$name-no-record"; return 1; }
  question 12 && { shot "$name-question"; answer Allow; }
  local _; for _ in $(seq 60); do [ "$(./mic running)" = running ] && break; sleep 0.5; done
  [ "$(./mic running)" = running ] || { note "!! the app does not read the test microphone"; shot "$name-no-microphone"; return 1; }
  ./ui press "$(app)" Transcript 3 || note "!! no Transcript tab"
  sleep 1
  ./mic go "prep/$name/call.wav" > "$out/go.txt" 2>&1 & player=$!
  local started; started=$(date +%s); note "the voice and the call started"
  while kill -0 $player 2>/dev/null; do
    at=$(($(date +%s) - started))
    ./ui text "$(app)" > "$out/live-$(printf '%03d' $at).txt" 2>&1
    if [ $((at - last_shot)) -ge 15 ]; then screencapture -x -t jpg "$out/live-$(printf '%03d' $at).jpg"; last_shot=$at; fi
    if [ -n "$ask_at" ] && [ $at -ge "$ask_at" ]; then
      ask_at=; ( ask "$name-live-answer" "Ask about this meeting so far" "$asked" ) &
    fi
    sleep 1
  done
  wait $player
  note "$(tr '\n' ' ' < "$out/go.txt")"
  sleep 10
  ./ui text "$(app)" > "$out/live.txt" 2>&1; shot "$name-end-of-call"
  wait
  MEETING=$(comm -13 <(echo "$before") <(meetings) | tail -1)
  [ -n "$MEETING" ] || { note "!! no new meeting"; return 1; }
  MEETING=$SUPPORT/meetings/$MEETING
  ./ui menu "$(app)" "Stop Recording" || ./ui action "$(app)" Stop || note "!! nothing stops the recording"
  local end=$(($(date +%s) + 300))
  while [ "$(date +%s)" -lt $end ]; do
    case $(status) in summarizing | done | summaryFailed | noSpeech | notTranscribed | interrupted) break ;; esac
    sleep 2
  done
  note "$name: status $(status) $(($(date +%s) - end + 300)) s after Stop"
  cp "$MEETING"/*.json "$MEETING"/*.jsonl "$MEETING"/*.md "$MEETING"/*.wav "$out/" 2>/dev/null
  sleep 2; ./ui press "$(app)" Transcript 3; sleep 2
  ./ui text "$(app)" > "$out/final.txt" 2>&1; shot "$name-transcript"
  python3 -I score.py "calls/$call" "prep/$name" "$out" > "$out/score.txt" 2>&1
  note "$name: $(head -4 "$out/score.txt" | tr '\n' ' ')"
}

model() { # the local model, from the Download button of the last meeting's page
  local from state
  note "=== model: download, summary"
  ./ui press "$(app)" Summary 3
  ./ui press "$(app)" "Download*" 5 || { note "!! no Download button"; shot no-download; return 1; }
  from=$(date +%s); sleep 4; shot model-download
  while [ $(($(date +%s) - from)) -lt 1800 ]; do
    state=$(status)
    case $state in done | summaryFailed) break ;; esac
    case $(./ui text "$(app)") in *"Download failed"*) note "press Download again"; ./ui press "$(app)" "Download*" 5 ;; esac
    sleep 15
  done
  note "the summary: $state after $(($(date +%s) - from)) s"
}

questions_after() { # <name>: the summary and two questions of the last meeting
  local end=$(($(date +%s) + 900))
  while [ "$(date +%s)" -lt $end ]; do case $(status) in done | summaryFailed) break ;; esac; sleep 5; done
  ./ui press "$(app)" Summary 3; sleep 2; shot "$1-summary"
  cp "$MEETING"/summary.md "$MEETING"/meeting.json "$OUT/$1/" 2>/dev/null
  ask "$1-answer-mine" "Ask about this meeting" "What do I have to do?"
  ask "$1-answer-who" "Ask about this meeting" "Who does what?"
}

step() { case $STEPS in *" $1 "*) return 0 ;; *) return 1 ;; esac; }

FAILED=0
install
onboarding
step c2 && { record c2 c2-standup headphones || FAILED=1; }
step c5 && { record c5 c5-coolair-pilot headphones || FAILED=1; }
step model && { { model && questions_after c2; } || FAILED=1; }
step c5-ask && { { record c5-ask c5-coolair-pilot headphones 150 "What do I need to do so far?" && questions_after c5-ask; } || FAILED=1; }
step c2-speakers && { record c2-speakers c2-standup speakers || FAILED=1; }
note "=== done, failed: $FAILED"
exit $FAILED
