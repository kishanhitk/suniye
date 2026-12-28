#!/bin/bash
# two.sh <version, tip, or local (build/Suniye.zip of this run)> <step>...: records calls with two sides in the app.
# "You" speaks into the test microphone and the others speak in the call, which plays to the default output.
# Steps, in this order:
#   c2 c5            a call, with the call on headphones (the test output says it is Bluetooth)
#   model            downloads the local model with the last meeting, then asks two questions about it
#   c5-ask           C5 on headphones, with a question during the call, then its summary and the two questions
#   c2-speakers      C2 on speakers: the microphone also hears the call, quieter
#   c1               C1 on headphones, a short call before the model
#   long-trial       15 minutes of calls in one recording, stopped with Stop, then its summary and two questions
#   long             4 h 8 min of calls in one recording, which the app stops at its limit of 4 hours, then its
#                    summary and two questions: one about a decision of hour 1, one about a decision of hour 4
#   stops            six recordings of 150 s, three with the 4-hour voice file and three with a 4-minute one, each
#                    stopped with Stop while `sample` records the app
#   w1               a browser call on BlackHole 2ch; noise with no speech on Test Voice for 3 min: "You" moves to
#                    BlackHole 2ch, then Undo
#   w2               the same with silence on Test Voice: the card "No sound from", then Switch; again, then Not Now
#   long-stop        "long" with sample and ping from 90 s before the limit, and no summary
#   transcript       the transcript view during and after a call of 7 minutes: follow, selection, links, playback, edit, undo, search
#   long-stop-loop   the same with the voice of a 4-minute session, which the test microphone plays in a loop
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
LAST=
LIMIT=14400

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
  if [ "$VERSION" = local ]; then
    # The build job of this run, with the symbol table in the executable; it gets no mark of a download.
    ditto -x -k build/Suniye.zip . && ditto Suniye.app "$APP" || exit 1
  else
    curl -sSfL -o Suniye.dmg "https://github.com/$GITHUB_REPOSITORY/releases/download/$tag/Suniye.dmg" || exit 1
    hdiutil attach -nobrowse -readonly -mountpoint "$PWD/dmg" Suniye.dmg > /dev/null || exit 1
    ditto dmg/Suniye.app "$APP" && hdiutil detach dmg > /dev/null
  fi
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
  if [ "$VERSION" != local ]; then
    xattr -w com.apple.quarantine "0081;$(printf '%x' "$(date +%s)");Safari;" "$APP"
    note "Gatekeeper: $(spctl --assess --type execute -vv "$APP" 2>&1 | tr '\n' ' ')"
  fi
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

ask() { # <picture> <field> <question> [<seconds to wait>]: as a user types it
  local before from took wait=${4:-300}; before=$(./ui text "$(app)" | sort)
  ./ui click "$(app)" "$2" 5 > /dev/null; sleep 1
  ./ui type "$3"; sleep 0.5; ./ui key 36; from=$(date +%s)
  ./ui wait "$(app)" "Reading " 5 || note "!! nothing reads after Return"
  while ./ui has "$(app)" "Reading " && [ $(($(date +%s) - from)) -lt "$wait" ]; do sleep 1; done
  took=$(($(date +%s) - from)); sleep 1; shot "$1"
  note "\"$3\" took $took s: $(comm -13 <(echo "$before") <(./ui text "$(app)" | sort) | tr '\n' '|')"
}

BEFORE=
PRESSED=
start_recording() { # <name> <output device>: installs prep/<name>/voice.f32, starts the app and presses Record Meeting
  testmic/build.sh "prep/$1/voice.f32" 2>&1 | tee -a "$OUT/log.txt" || { note "!! the test microphone was not installed"; return 1; }
  SwitchAudioSource -t input -s "Test Voice" > /dev/null && SwitchAudioSource -t output -s "$2" > /dev/null \
    && ./mic voice off || { note "!! the devices were not set"; return 1; }
  note "devices: $(./device)"
  start_app || return 1
  BEFORE=$(meetings)
  local them; them=$(grep -c 'track started track=them' "$SUPPORT/logs/app.log")
  ./ui press "$(app)" main-window-section-meetings 5; sleep 1
  ./ui press "$(app)" "Record Meeting" 5 || { note "!! no Record Meeting button"; shot "$1-no-record"; return 1; }
  PRESSED=$(date +%s)
  # macOS can ask for system audio access some seconds after Record, or not at all once it is allowed.
  local _ asked=; for _ in $(seq 60); do
    [ "$(grep -c 'track started track=them' "$SUPPORT/logs/app.log")" -gt "$them" ] && break
    question 1 && { [ -n "$asked" ] || shot "$1-question"; asked=1; answer Allow; }
  done
  [ "$(grep -c 'track started track=them' "$SUPPORT/logs/app.log")" -gt "$them" ] || { note "!! the other side of the call does not record"; shot "$1-no-system-audio"; return 1; }
  local _; for _ in $(seq 60); do [ "$(./mic running)" = running ] && break; sleep 0.5; done
  [ "$(./mic running)" = running ] || { note "!! the app does not read the test microphone"; shot "$1-no-microphone"; return 1; }
  ./ui press "$(app)" Transcript 3 || note "!! no Transcript tab"
  sleep 1
}
new_meeting() { MEETING=$(comm -13 <(echo "$BEFORE") <(meetings) | tail -1); [ -n "$MEETING" ] && MEETING=$SUPPORT/meetings/$MEETING; }

# One call: the voice on the test microphone, the call on the default output, both from their first sample at once.
record() { # <name> <call folder> <headphones|speakers> [<second of the call> <question during the call>]
  local name=$1 call=$2 place=$3 ask_at=${4:-} asked=${5:-} out=$OUT/$1 player at last_shot=-10 echo= output="Test Headphones"
  note "=== $name: $call, the call on $place"
  MEETING=; LAST=$name; mkdir -p "$out"
  [ "$place" = speakers ] && { echo=echo; output="BlackHole 2ch"; }
  quit_app
  python3 -I prepare.py "calls/$call" "prep/$name" $echo 2>&1 | tee -a "$OUT/log.txt" || { note "!! prepare.py failed"; return 1; }
  start_recording "$name" "$output" || return 1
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
  new_meeting || { note "!! no new meeting"; return 1; }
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

sample() { # <seconds since Record Meeting>: a row of monitor.tsv
  local rss= cpu= footprint= folder= you= them= segments= newest= free swap p; p=$(app)
  [ -n "$p" ] && { read -r rss cpu <<< "$(ps -o rss=,time= -p "$p")"; footprint=$(top -l 1 -pid "$p" -stats mem | tail -1 | tr -d ' +-' | grep -E '^[0-9.]+[BKMG]$'); }
  if [ -n "$MEETING" ]; then
    folder=$(du -sk "$MEETING" | cut -f1)
    you=$(stat -f %z "$MEETING/you.wav" 2>/dev/null); them=$(stat -f %z "$MEETING/them.wav" 2>/dev/null)
    segments=$(wc -l "$MEETING/segments.jsonl" 2>/dev/null | awk '{print $1}')
    newest=$(tail -40 "$MEETING/segments.jsonl" 2>/dev/null | grep -oE '"audioEnd":[0-9]+' | cut -d: -f2 | sort -n | tail -1)
  fi
  free=$(vm_stat | awk '/page size of/ {size = $8} /^Pages (free|inactive|speculative)/ {pages += $NF} END {printf "%d", pages * size / 1048576}')
  swap=$(sysctl -n vm.swapusage | sed -E 's/.*used = ([0-9.]+)M.*/\1/')
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(date +%s)" "$1" "$(status)" "$rss" "$footprint" "$cpu" "$folder" "$you" "$them" \
    "$segments" "$newest" "$free" "$swap" >> "$2/monitor.tsv"
}

# One long recording: parts of the test calls in one session, the voice on the test microphone and the call on the
# test headphones. It stops at the app's own limit, or with Stop when the calls end first.
long() { # <name> <seconds> <first call> <second of the second call> <second call> <question about the first> <question about the second> <stop: limit|calls>
  local name=$1 out=$OUT/$1 store=$PWD/audio/$1 expect=$8 player keep pressed at stopped= near next_sample=0 next_page=0 next_shot=0 state from
  local sampler= pinger= watch_from=
  note "=== $name: $2 s of calls, $3 first, $5 from $4 s"
  MEETING=; LAST=$name; mkdir -p "$out" "$store"
  quit_app
  python3 -I long.py calls "prep/$name" "$2" "$3" "$4" "$5" 2>&1 | tee -a "$OUT/log.txt" || { note "!! long.py failed"; return 1; }
  cp "prep/$name/session.json" "$out/"
  # VOICE_FROM: the voice of a shorter session, which the test microphone plays again and again.
  if [ -n "${VOICE_FROM:-}" ]; then
    cp -c "$VOICE_FROM/voice.f32" "prep/$name/voice.f32" || { note "!! no voice from $VOICE_FROM"; return 1; }
    note "the voice of $VOICE_FROM, in a loop"
  fi
  note "free disk: $(df -h . | tail -1 | awk '{print $4}')"
  start_recording "$name" "Test Headphones" || return 1
  pressed=$PRESSED
  printf 'epoch\trecorded\tstatus\trss_kb\tfootprint\tcpu\tfolder_kb\tyou_bytes\tthem_bytes\tsegments\tnewest_end\tfree_mb\tswap_mb\n' > "$out/monitor.tsv"
  caffeinate -dimsu & keep=$!
  ./mic go "prep/$name/call.wav" > "$out/go.txt" 2>&1 & player=$!
  note "the voice and the call started $(($(date +%s) - pressed)) s after Record Meeting"
  # A ping of the main thread every 0.2 s for the whole recording, for its longest wait in each hour.
  while :; do printf '%s %s\n' "$(python3 -I -c 'import time; print(f"{time.time():.3f}")')" "$(./ui ping "$(app)" 2>&1)"; sleep 0.2; done > "$out/ping-all.txt" &
  local pingall=$!
  local _; for _ in $(seq 20); do new_meeting && break; sleep 0.5; done
  [ -n "$MEETING" ] || { note "!! no new meeting"; kill $player $keep; return 1; }
  while kill -0 $player 2>/dev/null; do
    at=$(($(date +%s) - pressed))
    [ $at -ge $next_sample ] && { sample $at "$out"; next_sample=$((at + 30)); }
    state=$(status)
    # While the stop is watched, nothing reads the page: each accessibility read runs on the main thread of the app.
    if [ -z "$stopped" ] && [ -n "$state" ] && [ "$state" != recording ] && [ "$state" != paused ]; then
      stopped=$at; note "the app stopped the recording $at s after Record Meeting: status $state"
      if [ -n "$pinger" ]; then screencapture -x "$out/stopped.png"; else shot "$name-stopped"; ./ui text "$(app)" > "$out/live.txt" 2>&1; fi
    fi
    near=0; [ $at -ge $((LIMIT - 40)) ] && near=1
    # From 90 s before the limit: sample (10 ms steps) and a ping of the main thread every 0.2 s, until 30 s past the stop.
    if [ -z "$sampler" ] && [ $at -ge $((LIMIT - 90)) ]; then
      watch_from=$(date +%s)
      sudo /usr/bin/sample "$(app)" 240 10 -mayDie -file "$out/sample.txt" > "$out/sample.log" 2>&1 & sampler=$!
      for _ in $(seq 100); do grep -q 'Sampling process' "$out/sample.log" && break; sleep 0.2; done
      grep -q 'Sampling process' "$out/sample.log" || { note "!! sample did not start in 20 s"; kill $player $keep; return 1; }
      while :; do printf '%s %s\n' "$(python3 -I -c 'import time; print(f"{time.time():.3f}")')" "$(./ui ping "$(app)" 2>&1)"; sleep 0.2; done > "$out/ping.txt" & pinger=$!
      note "sample and ping started $(($(date +%s) - pressed)) s after Record Meeting"
    fi
    if [ -n "$pinger" ] && [ -n "$stopped" ] && [ $at -ge $((stopped + 30)) ]; then
      kill $pinger; pinger=
      shot "$name-stopped"; ./ui text "$(app)" > "$out/live.txt" 2>&1
    fi
    if [ -z "$pinger" ] && [ $at -ge $next_page ]; then
      ./ui text "$(app)" > "$out/page-$(printf '%05d' $at).txt" 2>&1
      next_page=$((near ? at + 30 : (at + 300 < LIMIT - 40 ? at + 300 : LIMIT - 40)))
    fi
    if [ $at -ge $next_shot ]; then
      screencapture -x -t jpg "$out/live-$(printf '%05d' $at).jpg"
      next_shot=$((near ? at + 5 : (at + 300 < LIMIT - 40 ? at + 300 : LIMIT - 40)))
    fi
    [ -n "$stopped" ] && [ $at -ge $((stopped + 120)) ] && { kill $player; break; }
    sleep 2
  done
  wait $player
  kill $pingall
  [ -z "$pinger" ] || kill $pinger
  [ -z "$sampler" ] || wait $sampler
  note "$(tr '\n' ' ' < "$out/go.txt")"
  if [ "$expect" = limit ]; then
    [ -n "$sampler" ] || { note "!! no sample near the limit"; kill $keep; return 1; }
    [ -s "$out/sample.txt" ] || { note "!! no sample: $(tr '\n' ' ' < "$out/sample.log")"; kill $keep; return 1; }
    note "sample: $(grep -c . "$out/sample.txt") lines; longest wait for an answer of the main thread: $(python3 -I ping.py "$out/ping.txt" "$((watch_from + 5))")"
    note "app log: $(grep -E 'meeting (started|stopped)' "$SUPPORT/logs/app.log" | tail -2 | tr '\n' ' ')"
  fi
  if [ -z "$stopped" ]; then
    note "!! the calls ended before the app stopped the recording"
    sleep 10; ./ui text "$(app)" > "$out/live.txt" 2>&1; shot "$name-end-of-call"
    ./ui menu "$(app)" "Stop Recording" || ./ui action "$(app)" Stop || note "!! nothing stops the recording"
  fi
  # The reports come first, so that a timeout in the summary or the questions keeps them.
  wait_for() { # <seconds> <status>...: waits while the status is one of the given ones, with a sample every 60 s
    local end=$(($(date +%s) + $1)); shift
    while [ "$(date +%s)" -lt $end ] && [[ " $* " == *" $(status) "* ]]; do
      at=$(($(date +%s) - pressed)); [ $at -ge $next_sample ] && { sample $at "$out"; next_sample=$((at + 60)); }
      sleep 5
    done
  }
  from=$(date +%s)
  wait_for 1800 recording paused finishing
  note "$name: status $(status) $(($(date +%s) - from)) s after the stop"
  cp "$MEETING"/*.json "$MEETING"/*.jsonl "$out/" 2>/dev/null
  cp -c "$MEETING"/*.wav "$store/"
  ./ui press "$(app)" Transcript 3; sleep 2
  ./ui text "$(app)" > "$out/final.txt" 2>&1; shot "$name-transcript"
  python3 -I long_score.py "prep/$name" "$out" "$store" > "$out/score.txt" 2>&1
  python3 -I monitor.py "$out" > "$out/monitor.txt" 2>&1
  note "$name: $(head -5 "$out/score.txt" | tr '\n' ' ')"
  /usr/bin/log show --predicate 'process == "coreaudiod"' --last 5h 2>/dev/null | grep -i overload > "$out/overloads.txt"
  note "overloads of the audio service: $(wc -l < "$out/overloads.txt" | tr -d ' ')"
  # STOP_ONLY: no summary and no questions; only the stop matters.
  if [ -z "${STOP_ONLY:-}" ]; then
    wait_for 4200 summarizing
    note "$name: status $(status) $(($(date +%s) - from)) s after the stop"
    sample $(($(date +%s) - pressed)) "$out"
    ./ui press "$(app)" Summary 3; sleep 2; shot "$name-summary"
    cp "$MEETING"/*.json "$MEETING"/*.md "$out/" 2>/dev/null
    ask "$name-answer-first" "Ask about this meeting" "$6" 900
    ask "$name-answer-second" "Ask about this meeting" "$7" 900
    cp "$MEETING"/*.json "$MEETING"/*.md "$out/" 2>/dev/null
  fi
  kill $keep
  python3 -I monitor.py "$out" > "$out/monitor.txt" 2>&1
  case $expect in
    limit) [ -n "$stopped" ] && [ "$stopped" -ge "$LIMIT" ] || { note "!! the recording did not stop at the limit"; return 1; } ;;
    calls) [ -z "$stopped" ] || { note "!! the app stopped the recording before the calls ended"; return 1; } ;;
  esac
}

# One short recording, stopped with Stop while `sample` records the app and `ui ping` asks its main thread every 0.2 s.
stop_test() { # <name> <prepared folder>
  local name=$1 prep=$2 out=$OUT/$1 player sampler pinger p t0 t1 state lines limit
  note "=== $name: 150 s with $(basename "$prep"), then Stop with a sample of the app"
  MEETING=; LAST=$name; mkdir -p "$out"
  quit_app
  start_recording "$(basename "$prep")" "Test Headphones" || return 1
  ./mic go "$prep/call.wav" > "$out/go.txt" 2>&1 & player=$!
  local _; for _ in $(seq 20); do new_meeting && break; sleep 0.5; done
  [ -n "$MEETING" ] || { note "!! no new meeting"; kill $player; return 1; }
  sleep 150
  p=$(app)
  [ -n "$p" ] || { note "!! the app does not run"; kill $player; return 1; }
  [ "$(status)" = recording ] || { note "!! status $(status) before Stop"; kill $player; return 1; }
  sudo /usr/bin/sample "$p" 30 1 -mayDie -file "$out/sample.txt" > "$out/sample.log" 2>&1 & sampler=$!
  for _ in $(seq 100); do grep -q 'Sampling process' "$out/sample.log" && break; sleep 0.2; done
  grep -q 'Sampling process' "$out/sample.log" || note "!! sample did not start in 20 s"
  while :; do printf '%s %s\n' "$(python3 -I -c 'import time; print(f"{time.time():.3f}")')" "$(./ui ping "$p" 2>&1)"; sleep 0.2; done > "$out/ping.txt" & pinger=$!
  sleep 1
  lines=$(wc -l < "$SUPPORT/logs/app.log")
  ./ui menu "$p" "Stop Recording" > "$out/menu.txt" 2>&1 &
  limit=$((SECONDS + 120))
  while state=$(status); case $state in recording | "") true ;; *) false ;; esac; do
    [ $SECONDS -lt $limit ] || break
    sleep 0.2
  done
  t1=$(python3 -I -c 'import time; print(time.time())')
  wait $sampler; kill $pinger; kill $player 2>/dev/null; wait
  t0=$(sed -n 's/^pressed at //p' "$out/menu.txt")
  [ -n "$t0" ] || { note "!! Stop Recording was not pressed: $(tr '\n' ' ' < "$out/menu.txt")"; return 1; }
  [ "$state" != recording ] && [ -n "$state" ] || { note "!! the recording did not stop in 120 s"; return 1; }
  [ -s "$out/sample.txt" ] || { note "!! no sample: $(tr '\n' ' ' < "$out/sample.log")"; return 1; }
  note "$name: pressed at $t0; status $state $(python3 -I -c "print(round($t1 - $t0, 1))") s after the press"
  note "$name: longest wait for an answer of the main thread: $(python3 -I ping.py "$out/ping.txt" "$t0")"
  local end=$((SECONDS + 120))
  while [ $SECONDS -lt $end ] && [ "$(status)" = finishing ]; do sleep 1; done
  note "$name: tracks you $(stat -f %z "$MEETING/you.wav" | awk '{printf "%.2f", ($1 - 44) / 32000}') s, them $(stat -f %z "$MEETING/them.wav" | awk '{printf "%.2f", ($1 - 44) / 32000}') s"
  note "$name: app log: $(tail -n +$((lines + 1)) "$SUPPORT/logs/app.log" | grep 'meeting stopped' | tr '\n' ' ')"
  cp "$MEETING"/meeting.json "$out/"
}

stops() { # three stops with the 4-hour voice file and three with a 4-minute one, in turn; both still play at the press
  python3 -I long.py calls prep/stops-long 14700 c8-outage-review 12600 c7-release-planning 2>&1 | tee -a "$OUT/log.txt" || return 1
  python3 -I long.py calls prep/stops-short 150 c1-sync-check 60 c2-standup 2>&1 | tee -a "$OUT/log.txt" || return 1
  local n failed=0
  for n in 1 2 3; do
    stop_test "stop-long-$n" prep/stops-long || failed=1
    stop_test "stop-short-$n" prep/stops-short || failed=1
  done
  return $failed
}

# A browser call on one virtual microphone while "You" records another: rows W1 and W2 of the matrix of the call.
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
SERVER=
browser_call() { # <part of the input name>: Chrome holds that input and plays a tone below the app's sound level
  local p _
  python3 -m http.server 8765 --bind 127.0.0.1 --directory call > /dev/null 2>&1 & SERVER=$!
  sleep 1
  "$CHROME" --user-data-dir="$PWD/chrome" --no-first-run --no-default-browser-check --use-fake-ui-for-media-stream \
    --autoplay-policy=no-user-gesture-required "http://127.0.0.1:8765/call.html?mic=$1" > "$OUT/chrome.log" 2>&1 &
  question 20 && { shot chrome-microphone-question; answer Allow; }
  for _ in $(seq 60); do
    p=$(pgrep -x "Google Chrome" | head -1)
    [ -n "$p" ] && ./ui text "$p" 2>/dev/null | grep -q "in call on\|failed:" && break
    sleep 0.5
  done
  note "browser call: $(./ui text "$p" 2>/dev/null | grep -m1 -E 'in call on|failed:')"
  ./ui text "$p" 2>/dev/null | grep -q "in call on"
}
end_browser_call() {
  pkill -x "Google Chrome"
  [ -z "$SERVER" ] || kill "$SERVER" 2>/dev/null
  SERVER=; sleep 2
}

follow() { # <name> <noise|silence> <button: Undo|Switch|Not Now>: 3 min with no speech on Test Voice during the call
  local code player=
  follow_run "$@"; code=$?
  [ -z "$player" ] || { kill "$player" 2>/dev/null; wait "$player" 2>/dev/null; }
  case $(status) in recording | paused | "") [ -z "$(app)" ] || ./ui menu "$(app)" "Stop Recording" > /dev/null 2>&1 ;; esac
  end_browser_call
  return $code
}

follow_run() {
  local name=$1 out=$OUT/$1 card lines again=0 switches expected
  note "=== $name: $2 on Test Voice, the browser call on BlackHole 2ch, then $3"
  MEETING=; LAST=$name; mkdir -p "$out"
  quit_app
  python3 -I quiet.py "prep/$name" "$2" 2>&1 | tee -a "$OUT/log.txt" || return 1
  # The voice goes in first: its install restarts the audio service, which would end the browser's capture.
  testmic/build.sh "prep/$name/voice.f32" 2>&1 | tee -a "$OUT/log.txt" || return 1
  SwitchAudioSource -t output -s "Test Headphones" > /dev/null || { note "!! no Test Headphones"; return 1; }
  browser_call "BlackHole 2ch" || { note "!! no browser call"; return 1; }
  lines=$(wc -l < "$SUPPORT/logs/app.log")
  start_recording "$name" "Test Headphones" || return 1
  ./mic go "prep/$name/call.wav" > "$out/go.txt" 2>&1 & player=$!
  local _; for _ in $(seq 20); do new_meeting && break; sleep 0.5; done
  [ -n "$MEETING" ] || { note "!! no new meeting"; return 1; }
  card="Switched to BlackHole 2ch"; [ "$2" = silence ] && card="No sound from Test Voice"
  if ./ui wait "$(app)" "$card" 260; then
    note "$name: \"$card\" after $(($(date +%s) - PRESSED)) s"
  else
    note "!! $name: no \"$card\" card $(($(date +%s) - PRESSED)) s after Record Meeting"; shot "$name-no-card"
    return 1
  fi
  shot "$name-card"
  ./ui press "$(app)" "$3" 5 || note "!! no $3 button"
  sleep 5; shot "$name-after"
  if [ "$3" = "Not Now" ] && ./ui wait "$(app)" "$card" 240; then again=1; note "!! $name: the card came again after Not Now"; shot "$name-again"; fi
  case $3 in Undo) expected=2 ;; Switch) expected=1 ;; *) expected=0 ;; esac
  for _ in $(seq 15); do
    switches=$(tail -n +$((lines + 1)) "$SUPPORT/logs/app.log" | grep -c 'meeting microphone switched')
    [ "$switches" -lt "$expected" ] || break
    sleep 1
  done
  note "$name: app log: $(tail -n +$((lines + 1)) "$SUPPORT/logs/app.log" | grep -E 'microphone|started|stopped|call' | cut -c21- | tr '\n' '|')"
  note "$name: $switches switches of the microphone, $expected expected"
  [ "$switches" = "$expected" ] && [ $again = 0 ]
}

# The transcript view during and after a call of 7 minutes: follow, selection, links, playback, edit, undo, search, accessibility places.
transcript_checks() {
  local name=transcript out=$OUT/transcript player p failed=0 b1 b2 t1 t2 n1 n2 s1 s2 typed=0
  pass() { note "ok: $*"; }
  miss() { note "!! $*"; failed=1; }
  view() { ./ui scrolled "$(app)"; }                # below <pt> top <character> first <character> above <pt> lines <count>
  field() { view | awk -v k="$1" '{for (i = 1; i < NF; i++) if ($i == k) print $(i + 1)}'; }
  edited() { ./ui text "$(app)" | grep -c "$1"; }
  note "=== $name: the transcript view during and after a call"
  MEETING=; LAST=$name; mkdir -p "$out"
  quit_app
  # A hosted summary model with no setup: the summary fails at once, so the text can be edited after the stop.
  defaults write "$ID" dev.suniye.meeting.settings -data "$(printf '{"audioRetention":"sevenDays","summaryModel":"apiEndpoint"}' | xxd -p | tr -d '\n')"
  python3 -I long.py calls "prep/$name" 900 c1-sync-check 100 c7-release-planning 2>&1 | tee -a "$OUT/log.txt" || { note "!! long.py failed"; return 1; }
  start_recording "$name" "Test Headphones" || return 1
  ./mic go "prep/$name/call.wav" > "$out/go.txt" 2>&1 & player=$!
  local _; for _ in $(seq 20); do new_meeting && break; sleep 0.5; done
  [ -n "$MEETING" ] || { note "!! no new meeting"; kill $player; return 1; }
  sleep 240
  p=$(app)

  n1=$(field lines); b1=$(field below); sleep 25; n2=$(field lines); b2=$(field below)
  if [ "$n2" -gt "$n1" ] && [ "$b2" -le 8 ]; then pass "the live text follows the end: $n1 -> $n2 lines, end $b1 -> $b2 pt below"; else miss "no follow: $n1 -> $n2 lines, end $b1 -> $b2 pt below"; fi
  shot "$name-live-end"

  ./ui wheel "$p" 30 > /dev/null; sleep 2; v1=$(view); n1=$(field lines); b1=$(field below); f1=$(field first); a1=$(field above); sleep 25; v2=$(view); n2=$(field lines); f2=$(field first); a2=$(field above)
  note "after the scroll up: $v1; 25 s later: $v2"
  if [ "$n2" -gt "$n1" ] && [ "$b1" -gt 8 ] && [ "$f1" -gt 0 ] && [ "$f1" = "$f2" ] && [ "$a1" -gt 0 ] && [ "$a1" = "$a2" ]; then pass "after a scroll up the text stays: $n1 -> $n2 lines, first character $f1 -> $f2, start $a1 -> $a2 pt above"; else miss "after a scroll up: $n1 -> $n2 lines, end $b1 pt below, first character $f1 -> $f2, start $a1 -> $a2 pt above"; fi
  shot "$name-live-scrolled-up"

  ./ui wheel "$p" -400 > /dev/null; sleep 2; note "after the scroll back: $(view)"; n1=$(field lines); sleep 25; n2=$(field lines); b2=$(field below)
  if [ "$n2" -gt "$n1" ] && [ "$b2" -le 8 ]; then pass "back at the end the text follows again: $n1 -> $n2 lines, end $b2 pt below"; else miss "no follow after the scroll back: $n1 -> $n2 lines, end $b2 pt below"; fi

  s1=$(./ui select "$p" 40 25); n1=$(field lines); sleep 25; n2=$(field lines); s2=$(./ui selection "$p")
  case $s1 in
    "selection 40 25: "?*) if [ "$n2" -gt "$n1" ] && [ "$s1" = "$s2" ]; then pass "the selection stays when lines come: $s2"; else miss "selection: $s1 / after $n1 -> $n2 lines: $s2"; fi ;;
    *) miss "no selection was made: $s1" ;;
  esac
  shot "$name-live-selection"
  note "live links: $(./ui links "$p" 2>&1 | head -1)"

  ./ui menu "$p" "Stop Recording" > /dev/null || ./ui action "$p" Stop || miss "nothing stops the recording"
  kill $player 2>/dev/null; wait $player 2>/dev/null
  local end=$(($(date +%s) + 600))
  while [ "$(date +%s)" -lt $end ]; do case $(status) in summaryFailed | done | noSpeech | interrupted) break ;; *) sleep 3 ;; esac; done
  note "status $(status) after the stop"
  ./ui press "$p" Transcript 3 > /dev/null; sleep 2

  ./ui wheel "$p" 600 > /dev/null; sleep 1
  ./ui links "$p" > "$out/links-top.txt" 2>&1 && grep -q 'in sight 0\.\.\.' "$out/links-top.txt" && pass "top: $(head -1 "$out/links-top.txt")" || miss "top: $(head -3 "$out/links-top.txt" | tr '\n' ' ')"
  ./ui wheel "$p" -900 > /dev/null; sleep 1
  ./ui links "$p" > "$out/links-end.txt" 2>&1 && n1=$(awk '{print $2}' "$out/links-end.txt" | tr -d ,) && grep -q "\.\.\.$((n1 - 1)) " "$out/links-end.txt" && pass "end: $(head -1 "$out/links-end.txt")" || miss "end: $(head -3 "$out/links-end.txt" | tr '\n' ' ')"

  # Pause stands on the play button only while the audio plays; pressing it also stops the audio.
  ./ui line "$p" -1 time > /dev/null
  if ./ui press "$p" Pause 3 > /dev/null; then pass "a click on the last time plays"; else miss "a click on the last time does not play"; fi
  shot "$name-after-last"
  ./ui wheel "$p" 600 > /dev/null; sleep 1
  ./ui line "$p" 0 time > /dev/null; sleep 1
  shot "$name-plays-first"
  if ./ui press "$p" Pause 3 > /dev/null; then pass "a click on the first time plays"; else miss "a click on the first time does not play"; fi
  note "after the pause: $(view); $(./ui selection "$p" | head -1)"

  case $(status) in
    summaryFailed | done)
      note "$(./ui line "$p" 2)"; sleep 1
      note "after the click: $(view); $(./ui selection "$p" | head -1); $(./ui focus "$p")"
      shot "$name-clicked-line-2"
      ./ui type " Edited"; sleep 1
      note "after the typing: $(view); $(./ui selection "$p" | head -1)"
      if [ "$(edited Edited)" -ge 1 ]; then typed=1; pass "typing changes the line"; else miss "typing does not change the line"; fi
      ./ui key 6 command; sleep 1
      if [ $typed = 1 ] && [ "$(edited Edited)" -eq 0 ]; then pass "undo takes the typing back"; else miss "undo: typed $typed, $(edited Edited) lines with the typing"; fi
      ./ui type " Edited"; ./ui key 36; sleep 1; n1=$(field lines); ./ui type "Zq9"; sleep 1; n2=$(field lines)
      if [ "$(edited Zq9)" -eq 0 ] && [ "$n1" = "$n2" ]; then pass "Return ends the edit"; else miss "Return does not end the edit"; fi
      sleep 3
      if grep -q "Edited" "$MEETING/segments.jsonl"; then pass "the edit is saved"; else miss "the edit is not saved"; fi
      ./ui links "$p" > "$out/links-edit.txt" 2>&1 && pass "after the edit: $(head -1 "$out/links-edit.txt")" || miss "after the edit: $(head -3 "$out/links-edit.txt" | tr '\n' ' ')"
      shot "$name-edited" ;;
    *) miss "no edit checks: status $(status)" ;;
  esac

  note "$(./ui line "$p" 4)"; sleep 1; note "before the search: $(view); $(./ui selection "$p" | head -1); $(./ui focus "$p")"
  ./ui key 3 command; sleep 1; ./ui type "Thursday"; sleep 2
  shot "$name-search"
  # The find bar shows the number of matches as the text after its cancel button.
  local found; found=$(awk 'p == "[Button cancel]" { print $NF; exit } { p = $0 }' "$OUT/$(printf '%02d' $N)-$name-search.txt")
  if [ "${found:-0}" -gt 0 ] 2>/dev/null; then pass "search marks $found matches of Thursday"; else miss "search: ${found:-no count} matches of Thursday"; fi
  ./ui key 53; sleep 1

  ./ui wheel "$p" -20 > /dev/null; sleep 1
  ./ui links "$p" > "$out/links-scroll.txt" 2>&1 && pass "after a scroll: $(head -1 "$out/links-scroll.txt")" || miss "after a scroll: $(head -3 "$out/links-scroll.txt" | tr '\n' ' ')"
  ./ui window "$p" 60 60 760 720 > /dev/null; sleep 2
  ./ui links "$p" > "$out/links-resize.txt" 2>&1 && pass "after a resize: $(head -1 "$out/links-resize.txt")" || miss "after a resize: $(head -3 "$out/links-resize.txt" | tr '\n' ' ')"
  shot "$name-resized"
  cp "$MEETING"/*.json "$MEETING"/*.jsonl "$out/" 2>/dev/null
  return $failed
}

step() { case $STEPS in *" $1 "*) return 0 ;; *) return 1 ;; esac; }

FAILED=0
install
onboarding
step c2 && { record c2 c2-standup headphones || FAILED=1; }
step c5 && { record c5 c5-coolair-pilot headphones || FAILED=1; }
step c1 && { record c1 c1-sync-check headphones || FAILED=1; }
step model && { { model && questions_after "$LAST"; } || FAILED=1; }
step c5-ask && { { record c5-ask c5-coolair-pilot headphones 150 "What do I need to do so far?" && questions_after c5-ask; } || FAILED=1; }
step c2-speakers && { record c2-speakers c2-standup speakers || FAILED=1; }
step long-trial && { long long-trial 900 c1-sync-check 100 c7-release-planning "When does the sync fix ship?" "When does release 2.4 ship?" calls || FAILED=1; }
step long && { long long 14700 c8-outage-review 12600 c7-release-planning "When does the phone timeout go back to fifteen seconds?" "When does release 2.4 ship?" limit || FAILED=1; }
step long-stop && { STOP_ONLY=1 long long-stop 14700 c8-outage-review 12600 c7-release-planning - - limit || FAILED=1; }
step long-stop-loop && {
  { python3 -I long.py calls prep/loop-voice 150 c1-sync-check 60 c2-standup 2>&1 | tee -a "$OUT/log.txt" \
    && STOP_ONLY=1 VOICE_FROM=prep/loop-voice long long-stop-loop 14700 c8-outage-review 12600 c7-release-planning - - limit; } || FAILED=1
}
step stops && { stops || FAILED=1; }
step w1 && { follow w1-undo noise Undo || FAILED=1; }
step w2 && { follow w2-switch silence Switch || FAILED=1; follow w2-not-now silence "Not Now" || FAILED=1; }
step transcript && { transcript_checks || FAILED=1; }
note "=== done, failed: $FAILED, free disk $(df -h . | tail -1 | awk '{print $4}')"
exit $FAILED
