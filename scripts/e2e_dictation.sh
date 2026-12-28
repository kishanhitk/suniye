#!/usr/bin/env bash
# Dictates a recorded clip into Suniye with one speech model, through the real
# microphone, and prints the transcript.
#
#   [E2E_IDLE_SECONDS=<seconds>] scripts/e2e_dictation.sh <model ID> <clip> [app]
#
# The app (default ~/Applications/Suniye.app) loads the model, and downloads
# it when it is missing. With E2E_IDLE_SECONDS, it then stays idle that long, to
# measure the first dictation after an idle time. It records 8 s while the clip
# plays on the speakers, so the clip must be shorter than 7 s. Then it logs the
# transcript before Magic Format and quits. It stores the previous model choice
# again before it records. Like any dictation, the run adds an item to the
# history. The text on the clipboard is put back at the end.
set -euo pipefail

if [[ $# -lt 2 || $# -gt 3 ]]; then
  echo "Usage: $0 <model ID> <clip> [app]" >&2
  exit 1
fi

MODEL_ID="$1"
CLIP="$2"
APP_PATH="${3:-${HOME}/Applications/Suniye.app}"
LOG_FILE="${HOME}/Library/Application Support/Suniye/logs/app.log"
IDLE_SECONDS="${E2E_IDLE_SECONDS:-0}"
if [[ ! "${IDLE_SECONDS}" =~ ^[0-9]+$ ]]; then
  echo "E2E_IDLE_SECONDS must be a whole number of seconds" >&2
  exit 1
fi
IDLE_SECONDS=$((10#${IDLE_SECONDS}))

if [[ ! -f "${CLIP}" ]]; then
  echo "Clip not found: ${CLIP}" >&2
  exit 1
fi
EXECUTABLE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "${APP_PATH}/Contents/Info.plist")"
BIN_PATH="${APP_PATH}/Contents/MacOS/${EXECUTABLE}"
if [[ ! -x "${BIN_PATH}" ]]; then
  echo "App executable not found at ${BIN_PATH}" >&2
  exit 1
fi
if pgrep -x "${EXECUTABLE}" >/dev/null; then
  echo "${EXECUTABLE} is running. Quit it first." >&2
  exit 1
fi

mkdir -p "$(dirname "${LOG_FILE}")"
touch "${LOG_FILE}"
start_marker="E2E_DICTATION_START_$(date +%s)_$$"
echo "${start_marker}" >> "${LOG_FILE}"

saved_clipboard="$(mktemp)"
pbpaste > "${saved_clipboard}"
app_pid=""
cleanup() {
  if [[ -n "${app_pid}" ]] && kill -0 "${app_pid}" 2>/dev/null; then
    kill "${app_pid}" 2>/dev/null || true
  fi
  pbcopy < "${saved_clipboard}"
  rm -f "${saved_clipboard}"
}
trap cleanup EXIT

# The app moves app.log to app.log.1 at 2 MB, so the marker can be in either file.
since_marker() {
  local files=("${LOG_FILE}")
  if [[ -f "${LOG_FILE}.1" ]]; then
    files=("${LOG_FILE}.1" "${LOG_FILE}")
  fi
  awk -v marker="${start_marker}" 'seen { print } $0 == marker { seen = 1 }' "${files[@]}"
}

# Waits for a log line that contains $1, for at most $2 seconds, while the app runs.
# grep reads to the end: with -q it can exit first, and pipefail then reports awk's SIGPIPE.
wait_for_log() {
  local ticks=$(($2 * 5))
  while ((ticks > 0)); do
    if since_marker | grep -F -- "$1" >/dev/null; then
      return 0
    fi
    if ! kill -0 "${app_pid}" 2>/dev/null; then
      return 1
    fi
    sleep 0.2
    ticks=$((ticks - 1))
  done
  return 1
}

fail() {
  echo "$1" >&2
  since_marker | tail -n 40 >&2
  exit 1
}

"${BIN_PATH}" "--e2e-dictation=${MODEL_ID}" "--e2e-dictation-idle=${IDLE_SECONDS}" >/dev/null 2>&1 &
app_pid=$!

wait_for_log "e2e dictation start model=${MODEL_ID}" 30 || fail "The app did not start the run: it has no --e2e-dictation hook, or it quit."
# A missing model downloads first, which can take many minutes.
wait_for_log "e2e dictation recording model=${MODEL_ID}" $((1800 + IDLE_SECONDS)) || fail "The app did not record. The log lines follow."
afplay "${CLIP}"
wait_for_log "e2e dictation result" 300 || fail "The app logged no transcript."

for _ in {1..600}; do
  kill -0 "${app_pid}" 2>/dev/null || break
  sleep 0.1
done

result="$(since_marker | grep -F "e2e dictation result")"
echo "${result}"
case "${result}" in
  *"model=${MODEL_ID} "*) ;;
  *) fail "The transcript is not from ${MODEL_ID}." ;;
esac
case "${result}" in
  *"transcript=") fail "The transcript is empty." ;;
esac
echo "E2E dictation passed."
