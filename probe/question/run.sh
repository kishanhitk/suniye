#!/bin/bash
# run.sh <variant>: starts the probe as an app, allows the microphone, leaves the question about the system audio open,
# and allows it when the probe says so.
set -u
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "only for a GitHub machine" >&2; exit 1; }
cd "$(dirname "$0")" || exit 1
V=$1; OUT=$PWD/out/$V; mkdir -p "$OUT"; LOG=$OUT/probe.txt; : > "$LOG"
questions() { local p; for p in $(pgrep -x UserNotificationCenter); do ./ui text "$p" 2>/dev/null; done; }
allow() { # <words of the question>
  local p _
  for _ in $(seq 60); do
    if questions | grep -qi "$1"; then
      echo "$(date +%T) question: $(questions | tr '\n' '|')" >> "$OUT/questions.txt"
      for p in $(pgrep -x UserNotificationCenter); do ./ui press "$p" Allow && echo "$(date +%T) allowed: $1" >> "$OUT/questions.txt"; done
      sleep 1; questions | grep -qi "$1" || return 0
    fi
    sleep 0.5
  done
  echo "$(date +%T) no question: $1" >> "$OUT/questions.txt"; return 1
}
wait_for() { local _; for _ in $(seq "$2"); do grep -q "$1" "$LOG" && return 0; sleep 1; done; echo "!! no '$1' after $2 s" >> "$OUT/questions.txt"; return 1; }
# A run that the job stopped at its time limit leaves its app.
pkill -x Question && sleep 1
open -n --stdout "$LOG" --stderr "$OUT/errors.txt" "$PWD/$V/Question.app"
allow microphone
wait_for "them: start 1:" 60; screencapture -x "$OUT/open.png"
sudo sample "$(pgrep -n -x Question)" 1 -file "$OUT/sample.txt" > /dev/null 2>&1
echo "$(date +%T) open: $(questions | tr '\n' '|')" >> "$OUT/questions.txt"
wait_for "destroy the own device:" 120
echo "$(date +%T) after the end of the device: $(questions | tr '\n' '|')" >> "$OUT/questions.txt"; screencapture -x "$OUT/destroyed.png"
wait_for "ANSWER NOW" 60; screencapture -x "$OUT/second.png"
allow "system audio"
wait_for "END" 90
pkill -x Question; cat "$LOG" "$OUT/questions.txt"
