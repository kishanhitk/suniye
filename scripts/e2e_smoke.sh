#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MODEL_DIR="${HOME}/Library/Application Support/Suniye/models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8"

require_file() {
  local path="$1"
  if [[ ! -f "${path}" ]]; then
    echo "Missing required file: ${path}" >&2
    return 1
  fi
}

echo "[1/5] Checking sherpa dylibs"
require_file "${ROOT_DIR}/Suniye/Frameworks/libsherpa-onnx-c-api.dylib"
require_file "${ROOT_DIR}/Suniye/Frameworks/libonnxruntime.dylib"

echo "[2/5] Checking model files"
require_file "${MODEL_DIR}/encoder.int8.onnx"
require_file "${MODEL_DIR}/decoder.int8.onnx"
require_file "${MODEL_DIR}/joiner.int8.onnx"
require_file "${MODEL_DIR}/tokens.txt"

echo "[3/5] Generating project"
xcodegen generate --spec "${ROOT_DIR}/project.yml" >/dev/null

echo "[4/5] Building app"
"${ROOT_DIR}/scripts/build_app.sh" Debug >/dev/null

echo "[5/5] Checking the suniye command line tool"
TOOL_PATH="${ROOT_DIR}/.derivedData/Build/Products/Debug/Suniye.app/Contents/Helpers/suniye"
require_file "${TOOL_PATH}"
"${TOOL_PATH}" --version >/dev/null
# Not piped into grep -q: an early exit of grep would stop the tool with SIGPIPE.
GUIDE="$("${TOOL_PATH}" skill show)"
grep -q "suniye status --json" <<<"${GUIDE}"

echo "E2E smoke passed."
