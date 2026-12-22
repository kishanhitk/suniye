#!/bin/bash
# Writes the summaries of meetings/ with one model through the app's summary
# writer, or asks the questions of meetings-conversations/ or meetings-ask/
# through the app's answer writer, or asks the questions of meetings-ask/
# across those meetings and meetings-library/ through the app's index and
# library writer, in the test host of a checkout.
#
#   evals/meeting-summary/run.sh <checkout> <local|apple> <output folder> [summary|conversations|ask|library]
#
# The checkout must hold the test of the task (SuniyeTests/MeetingSummaryEvalTests.swift,
# SuniyeTests/MeetingAskEvalTests.swift or SuniyeTests/MeetingLibraryEvalTests.swift);
# copy it in to measure an older commit, then run xcodegen there.
# conversations, ask and library: SUNIYE_ASK_EVAL_MEETINGS can limit the meetings, for example A-45,B-45.
# summary: SUNIYE_SUMMARY_EVAL_NAMED=1 reads each meeting as an imported transcript with speaker names.
# summary, conversations and ask: SUNIYE_SUMMARY_EVAL_CONTEXT=4096 limits each request to a model with that context.
# The local model needs SUNIYE_SUMMARY_EVAL_LLM_DIR (a folder with the model
# files, for example APFS clones made with `cp -c`) and SUNIYE_LLAMA_SERVER_PATH.
set -euo pipefail

if [ "$#" -lt 3 ] || [ "$#" -gt 4 ]; then
  echo "usage: $0 <checkout> <local|apple> <output folder> [summary|conversations|ask|library]" >&2
  exit 2
fi

EVAL_DIR="$(cd "$(dirname "$0")" && pwd)"
CHECKOUT="$(cd "$1" && pwd)"
MODEL="$2"
TASK="${4:-summary}"
ONLY="$(printf '%s' "${SUNIYE_ASK_EVAL_MEETINGS:-}" | tr -d '[:space:]')"
mkdir -p "$3"
OUTPUT="$(cd "$3" && pwd)"

case "$TASK" in
  summary) TEST=MeetingSummaryEvalTests; MEETINGS=meetings ;;
  conversations) TEST=MeetingAskEvalTests; MEETINGS=meetings-conversations ;;
  ask) TEST=MeetingAskEvalTests; MEETINGS=meetings-ask ;;
  library) TEST=MeetingLibraryEvalTests; MEETINGS=meetings-ask ;;
  *) echo "task is summary, conversations, ask or library, not $TASK" >&2; exit 2 ;;
esac

if [ ! -f "$CHECKOUT/SuniyeTests/$TEST.swift" ]; then
  echo "$CHECKOUT has no SuniyeTests/$TEST.swift" >&2
  exit 2
fi

if [ "$TASK" = conversations ]; then
  python3 -I "$EVAL_DIR/make_conversations.py"
else
  python3 "$EVAL_DIR/make_meetings.py"
fi
if [ "$TASK" = summary ]; then
  find "$OUTPUT" -maxdepth 1 -name "*-$MODEL.json" ! -name 'ask-*' ! -name 'library-*' -delete
elif [ "$TASK" = library ]; then
  rm -f "$OUTPUT/library-$MODEL.json"
else
  for file in "$EVAL_DIR/$MEETINGS"/*.json; do
    name="$(basename "$file" .json)"
    case ",${ONLY:-$name}," in
      *",$name,"*) rm -f "$OUTPUT/ask-$name-$MODEL.json" ;;
    esac
  done
fi

cd "$CHECKOUT"
TEST_RUNNER_SUNIYE_SUMMARY_EVAL_DIR="$EVAL_DIR/$MEETINGS" \
TEST_RUNNER_SUNIYE_SUMMARY_EVAL_OUT="$OUTPUT" \
TEST_RUNNER_SUNIYE_SUMMARY_EVAL_MODEL="$MODEL" \
TEST_RUNNER_SUNIYE_SUMMARY_EVAL_LLM_DIR="${SUNIYE_SUMMARY_EVAL_LLM_DIR:-}" \
TEST_RUNNER_SUNIYE_LLAMA_SERVER_PATH="${SUNIYE_LLAMA_SERVER_PATH:-}" \
TEST_RUNNER_SUNIYE_ASK_EVAL_MEETINGS="$ONLY" \
TEST_RUNNER_SUNIYE_SUMMARY_EVAL_NAMED="${SUNIYE_SUMMARY_EVAL_NAMED:-}" \
TEST_RUNNER_SUNIYE_SUMMARY_EVAL_CONTEXT="${SUNIYE_SUMMARY_EVAL_CONTEXT:-}" \
xcodebuild \
  -project Suniye.xcodeproj \
  -scheme Suniye \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .derivedData \
  -only-testing:SuniyeTests/$TEST \
  CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=YES \
  test

if [ "$TASK" = summary ]; then
  find "$OUTPUT" -maxdepth 1 -name "*-$MODEL.json" ! -name 'ask-*' ! -name 'library-*' | sort
elif [ "$TASK" = library ]; then
  ls "$OUTPUT/library-$MODEL.json"
else
  find "$OUTPUT" -maxdepth 1 -name "ask-*-$MODEL.json" | sort
fi
