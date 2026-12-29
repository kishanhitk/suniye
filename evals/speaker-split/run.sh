#!/bin/bash
# Runs the speaker split eval in the test host of a checkout. README.md has the full run.
#
#   evals/speaker-split/run.sh <checkout> <data folder> <output folder> fixtures
#   evals/speaker-split/run.sh <checkout> <data folder> <output folder> <dev|test> <headset|array> <method:thresholds>...
#
# A method is S1, S2 or F with its thresholds, for example S1:0.3,0.4,0.5 F:0.6.
# Each run needs a new output folder: run.json names its split, stream, methods
# and thresholds. Dev takes the whole threshold grid of each method on the
# headset stream; test takes one threshold per method.
# One meeting at a time: fetch, the reference turns (method O), then one fresh
# test host for each method and threshold, then the meeting's audio is deleted
# (SPEAKER_EVAL_KEEP=1 keeps it).
# The free disk must stay at least SPEAKER_EVAL_MIN_FREE_GB (default and least
# value 1): the build stops at once under it, a meeting whose audio would take
# the disk under it is not fetched, and a run that sees the disk under it
# finishes the meeting in progress and stops.
# SPEAKER_EVAL_NO_BUILD=1 skips the build and uses the last build-for-testing.
# SPEAKER_EVAL_GATE names a command that starts each build and test host when
# the machine has room, as `<gate> xcodebuild ...`.
set -euo pipefail
exec 4>&2

if [ "$#" -lt 4 ]; then
  sed -n '2,20p' "$0" >&2
  exit 2
fi

EVAL_DIR="$(cd "$(dirname "$0")" && pwd)"
CHECKOUT="$(cd "$1" && pwd)"
mkdir -p "$2" "$3"
DATA="$(cd "$2" && pwd)"
OUT="$(cd "$3" && pwd)"
MODE="$4"
shift 4
FLOOR_KB=$(python3 -I -c 'import sys; print(int(max(1.0, float(sys.argv[1])) * 1024 * 1024))' "${SPEAKER_EVAL_MIN_FREE_GB:-1}")
DERIVED="$CHECKOUT/.derivedData-eval"
GATE="${SPEAKER_EVAL_GATE:-env}"
STOP="$OUT/.disk-stop"
CURRENT_WAV=""
rm -f "$STOP"

# The least free space of the volumes the run writes to.
free_kb() {
  df -k "$DATA" "$OUT" "$CHECKOUT" | awk 'NR > 1 && (min == "" || $4 < min) { min = $4 } END { print min }'
}

remove_current_audio() {
  if [ -n "$CURRENT_WAV" ] && [ "${SPEAKER_EVAL_KEEP:-}" != 1 ]; then
    rm -f "$CURRENT_WAV"
  fi
}
# A run.json from a run that stopped before the test hosts of its first
# meeting is removed, so the same command can run again in the same folder.
NEW_RUN=""
on_exit() {
  remove_current_audio
  if [ -n "$NEW_RUN" ]; then
    rm -f "$OUT/run.json"
  fi
}
trap on_exit EXIT

# Runs a command and marks the run as stopping when the free disk goes under the
# floor. With "kill" first, it also stops the command at once.
watched() {
  local kill_it=""
  if [ "$1" = kill ]; then
    kill_it=1
    shift
  fi
  "$@" &
  local pid=$!
  (
    while kill -0 "$pid" 2>/dev/null; do
      if [ "$(free_kb)" -lt "$FLOOR_KB" ] && [ ! -f "$STOP" ]; then
        echo "free disk went under the floor: stopping" >&4
        touch "$STOP"
        if [ -n "$kill_it" ]; then
          kill "$pid"
        fi
      fi
      sleep 1
    done
  ) &
  local guard=$!
  local status=0
  wait "$pid" || status=$?
  kill "$guard" 2>/dev/null || true
  wait "$guard" 2>/dev/null || true
  if [ -n "$kill_it" ] && [ -f "$STOP" ]; then
    exit 3
  fi
  return "$status"
}

XCODE_FLAGS=(-project SuniyeEval.xcodeproj -scheme SuniyeEval -destination 'platform=macOS,arch=arm64'
  -derivedDataPath "$DERIVED" CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=YES)

SHERPA_LIB="$DATA/sherpa-lib"
# TEST_RUNNER_DYLD_LIBRARY_PATH replaces the value Xcode gives the test host,
# and Xcode's value is how the host finds libXCTestBundleInject.dylib, so the
# diarization build goes first and Xcode's folders stay after it.
SHERPA_DYLD="$SHERPA_LIB:$DERIVED/Build/Products/Debug:$(xcrun --sdk macosx --show-sdk-platform-path)/Developer/usr/lib"
# The run's input is checked, and run.json written, before the build.
if [ "$MODE" != fixtures ]; then
  SPLIT="$MODE"
  STREAM="${1:-}"
  shift || true
  case "$STREAM" in
    headset | array) ;;
    *) echo "stream is headset or array, not $STREAM" >&2; exit 2 ;;
  esac
  case " $* " in
    *" S1:"* | *" S2:"*)
      if [ ! -f "$SHERPA_LIB/libsherpa-onnx-c-api.dylib" ]; then
        echo "S1 and S2 need sherpa-onnx with speaker diarization: run evals/speaker-split/build_sherpa.sh $DATA" >&2
        exit 2
      fi
      ;;
  esac
  python3 -I "$EVAL_DIR/score.py" manifest "$OUT" "$SPLIT" "$STREAM" "$@"
  NEW_RUN=1
fi

cd "$CHECKOUT"
if [ "$(free_kb)" -lt "$FLOOR_KB" ]; then
  echo "free disk is already under the floor" >&2
  exit 3
fi
# The app's package pins, so the eval builds the app with the same packages;
# Xcode adds the FluidAudio pin.
xcodegen generate --quiet --spec "$EVAL_DIR/project.yml" --project "$CHECKOUT" --project-root "$CHECKOUT"
PINS=project.xcworkspace/xcshareddata/swiftpm/Package.resolved
mkdir -p "$(dirname "SuniyeEval.xcodeproj/$PINS")"
cp "Suniye.xcodeproj/$PINS" "SuniyeEval.xcodeproj/$PINS"
if [ "${SPEAKER_EVAL_NO_BUILD:-}" != 1 ]; then
  watched kill "$GATE" xcodebuild "${XCODE_FLAGS[@]}" build-for-testing >"$OUT/build.log" 2>&1 || {
    echo "build failed: $OUT/build.log" >&2
    exit 1
  }
fi
if [ "$(free_kb)" -lt "$FLOOR_KB" ]; then
  echo "free disk is under the floor after the build" >&2
  exit 3
fi

run_test() {
  local test="$1"
  local log="$2"
  shift 2
  watched env "$@" "$GATE" xcodebuild "${XCODE_FLAGS[@]}" \
    -only-testing:"SuniyeEvalTests/SpeakerSplitEvalTests/$test" test-without-building >"$log" 2>&1 </dev/null
}

if [ "$MODE" = fixtures ]; then
  run_test testFixtures "$OUT/fixtures.log" \
    TEST_RUNNER_SUNIYE_SPEAKER_EVAL_FIXTURES="$EVAL_DIR/fixtures" \
    TEST_RUNNER_SUNIYE_SPEAKER_EVAL_OUT="$OUT/fixtures" || {
    echo "fixture run failed: $OUT/fixtures.log" >&2
    exit 1
  }
  python3 -I "$EVAL_DIR/score.py" fixtures "$EVAL_DIR/fixtures" "$OUT/fixtures"
  exit $?
fi

mkdir -p "$OUT/logs"
for meeting in $(python3 -I "$EVAL_DIR/fetch.py" list "$SPLIT"); do
  CURRENT_WAV="$DATA/audio/$STREAM/$meeting.wav"
  python3 -I "$EVAL_DIR/fetch.py" meeting "$DATA" "$SPLIT" "$STREAM" "$meeting"
  NEW_RUN=""
  # One "<method> <threshold or -> <result folder>" line per test host, O first.
  while read -r method threshold folder <&3; do
    rm -f "$OUT/$folder/$meeting.started" "$OUT/$folder/$meeting.json"
    log="$OUT/logs/$meeting-$folder.log"
    if [ "$threshold" = - ]; then
      threshold=""
    fi
    dyld=()
    case "$method" in
      S1 | S2) dyld=(TEST_RUNNER_DYLD_LIBRARY_PATH="$SHERPA_DYLD") ;;
    esac
    if ! run_test testSplitMeeting "$log" \
      TEST_RUNNER_SUNIYE_SPEAKER_EVAL_AUDIO="$DATA/audio/$STREAM" \
      TEST_RUNNER_SUNIYE_SPEAKER_EVAL_REFS="$DATA/refs" \
      TEST_RUNNER_SUNIYE_SPEAKER_EVAL_MODELS="$DATA/models" \
      TEST_RUNNER_SUNIYE_SPEAKER_EVAL_OUT="$OUT" \
      TEST_RUNNER_SUNIYE_SPEAKER_EVAL_RESULT="$folder" \
      TEST_RUNNER_SUNIYE_SPEAKER_EVAL_METHOD="$method" \
      TEST_RUNNER_SUNIYE_SPEAKER_EVAL_MEETING="$meeting" \
      TEST_RUNNER_SUNIYE_SPEAKER_EVAL_THRESHOLD="$threshold" \
      ${dyld[@]+"${dyld[@]}"}; then
      if [ "$method" = O ] || [ ! -f "$OUT/$folder/$meeting.started" ]; then
        echo "the test host did not run $folder on $meeting: $log" >&2
        exit 1
      fi
      echo "$folder stopped on $meeting: $log" >&2
    fi
  done 3< <(python3 -I "$EVAL_DIR/score.py" runs "$OUT")
  remove_current_audio
  CURRENT_WAV=""
  if [ -f "$STOP" ] || [ "$(free_kb)" -lt "$FLOOR_KB" ]; then
    echo "free disk went under the floor: stopped after $meeting" >&2
    exit 3
  fi
done

python3 -I "$EVAL_DIR/score.py" meetings "$DATA/refs" "$OUT"
