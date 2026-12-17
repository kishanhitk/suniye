#!/bin/bash
# Writes the summaries of meetings/ with one model through the app's summary
# writer, in the test host of a checkout.
#
#   evals/meeting-summary/run.sh <checkout> <local|apple> <output folder>
#
# The checkout must hold SuniyeTests/MeetingSummaryEvalTests.swift; copy it in
# to measure an older commit, then run xcodegen there.
# The local model needs SUNIYE_SUMMARY_EVAL_LLM_DIR (a folder with the model
# files, for example APFS clones made with `cp -c`) and SUNIYE_LLAMA_SERVER_PATH.
set -euo pipefail

if [ "$#" -ne 3 ]; then
  echo "usage: $0 <checkout> <local|apple> <output folder>" >&2
  exit 2
fi

EVAL_DIR="$(cd "$(dirname "$0")" && pwd)"
CHECKOUT="$(cd "$1" && pwd)"
MODEL="$2"
mkdir -p "$3"
OUTPUT="$(cd "$3" && pwd)"

if [ ! -f "$CHECKOUT/SuniyeTests/MeetingSummaryEvalTests.swift" ]; then
  echo "$CHECKOUT has no SuniyeTests/MeetingSummaryEvalTests.swift" >&2
  exit 2
fi

python3 "$EVAL_DIR/make_meetings.py"
rm -f "$OUTPUT"/*-"$MODEL".json

cd "$CHECKOUT"
TEST_RUNNER_SUNIYE_SUMMARY_EVAL_DIR="$EVAL_DIR/meetings" \
TEST_RUNNER_SUNIYE_SUMMARY_EVAL_OUT="$OUTPUT" \
TEST_RUNNER_SUNIYE_SUMMARY_EVAL_MODEL="$MODEL" \
TEST_RUNNER_SUNIYE_SUMMARY_EVAL_LLM_DIR="${SUNIYE_SUMMARY_EVAL_LLM_DIR:-}" \
TEST_RUNNER_SUNIYE_LLAMA_SERVER_PATH="${SUNIYE_LLAMA_SERVER_PATH:-}" \
xcodebuild \
  -project Suniye.xcodeproj \
  -scheme Suniye \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .derivedData \
  -only-testing:SuniyeTests/MeetingSummaryEvalTests \
  CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=YES \
  test

ls "$OUTPUT"/*-"$MODEL".json
