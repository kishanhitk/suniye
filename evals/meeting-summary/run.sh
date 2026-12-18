#!/bin/bash
# Writes the summaries of meetings/ with one model through the app's summary
# writer, or asks the questions of meetings-ask/ through the app's answer
# writer, or asks "What did I miss?" near the end of each meetings-ask/
# meeting, or runs recipes on meetings/ through the app's recipe writer, or
# asks the questions of meetings-ask/ across those meetings and
# meetings-library/ through the app's index and library writer, in the test
# host of a checkout.
#
#   evals/meeting-summary/run.sh <checkout> <local|apple> <output folder> [summary|ask|missed|recipe|library]
#
# The checkout must hold the test of the task (SuniyeTests/MeetingSummaryEvalTests.swift,
# SuniyeTests/MeetingAskEvalTests.swift, SuniyeTests/MeetingRecipeEvalTests.swift or
# SuniyeTests/MeetingLibraryEvalTests.swift); copy it in to measure an older
# commit, then run xcodegen there.
# ask, missed, recipe and library: SUNIYE_ASK_EVAL_MEETINGS can limit the meetings, for example A-45,B-45.
# recipe: SUNIYE_RECIPE_EVAL_RECIPES can name the recipes, for example action-items,decisions.
# The local model needs SUNIYE_SUMMARY_EVAL_LLM_DIR (a folder with the model
# files, for example APFS clones made with `cp -c`) and SUNIYE_LLAMA_SERVER_PATH.
set -euo pipefail

if [ "$#" -lt 3 ] || [ "$#" -gt 4 ]; then
  echo "usage: $0 <checkout> <local|apple> <output folder> [summary|ask|missed|recipe|library]" >&2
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
  ask) TEST=MeetingAskEvalTests/testAskQuestions; MEETINGS=meetings-ask; PREFIX=ask- ;;
  missed) TEST=MeetingAskEvalTests/testWhatDidIMiss; MEETINGS=meetings-ask; PREFIX=missed- ;;
  recipe) TEST=MeetingRecipeEvalTests; MEETINGS=meetings; PREFIX=recipe- ;;
  library) TEST=MeetingLibraryEvalTests; MEETINGS=meetings-ask ;;
  *) echo "task is summary, ask, missed, recipe or library, not $TASK" >&2; exit 2 ;;
esac

if [ ! -f "$CHECKOUT/SuniyeTests/${TEST%%/*}.swift" ]; then
  echo "$CHECKOUT has no SuniyeTests/${TEST%%/*}.swift" >&2
  exit 2
fi

python3 "$EVAL_DIR/make_meetings.py"
if [ "$TASK" = summary ]; then
  find "$OUTPUT" -maxdepth 1 -name "*-$MODEL.json" ! -name 'ask-*' ! -name 'missed-*' ! -name 'recipe-*' ! -name 'library-*' -delete
elif [ "$TASK" = library ]; then
  rm -f "$OUTPUT/library-$MODEL.json"
elif [ -n "$ONLY" ]; then
  echo "$ONLY" | tr ',' '\n' | while IFS= read -r name; do
    [ -n "$name" ] && rm -f "$OUTPUT/$PREFIX$name-$MODEL.json"
  done
else
  find "$OUTPUT" -maxdepth 1 -name "$PREFIX*-$MODEL.json" -delete
fi

cd "$CHECKOUT"
TEST_RUNNER_SUNIYE_SUMMARY_EVAL_DIR="$EVAL_DIR/$MEETINGS" \
TEST_RUNNER_SUNIYE_SUMMARY_EVAL_OUT="$OUTPUT" \
TEST_RUNNER_SUNIYE_SUMMARY_EVAL_MODEL="$MODEL" \
TEST_RUNNER_SUNIYE_SUMMARY_EVAL_LLM_DIR="${SUNIYE_SUMMARY_EVAL_LLM_DIR:-}" \
TEST_RUNNER_SUNIYE_LLAMA_SERVER_PATH="${SUNIYE_LLAMA_SERVER_PATH:-}" \
TEST_RUNNER_SUNIYE_ASK_EVAL_MEETINGS="$ONLY" \
TEST_RUNNER_SUNIYE_RECIPE_EVAL_RECIPES="${SUNIYE_RECIPE_EVAL_RECIPES:-}" \
xcodebuild \
  -project Suniye.xcodeproj \
  -scheme Suniye \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .derivedData \
  -only-testing:SuniyeTests/$TEST \
  CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=YES \
  test

if [ "$TASK" = summary ]; then
  find "$OUTPUT" -maxdepth 1 -name "*-$MODEL.json" ! -name 'ask-*' ! -name 'missed-*' ! -name 'recipe-*' ! -name 'library-*' | sort
elif [ "$TASK" = library ]; then
  ls "$OUTPUT/library-$MODEL.json"
else
  find "$OUTPUT" -maxdepth 1 -name "$PREFIX*-$MODEL.json" | sort
fi
