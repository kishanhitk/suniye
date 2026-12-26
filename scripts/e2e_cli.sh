#!/bin/bash
# Checks the suniye command line tool of an installed app without starting
# the app and without touching its data: the version, the guide, the skill
# files in a temporary home folder, and the answer when the app does not run.
set -euo pipefail

APP_PATH="${HOME}/Applications/Suniye Preview.app"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --app)
      APP_PATH="$2"
      shift 2
      ;;
    *)
      echo "usage: scripts/e2e_cli.sh [--app <path to Suniye.app>]" >&2
      exit 2
      ;;
  esac
done

TOOL="${APP_PATH}/Contents/Helpers/suniye"
if [[ ! -x "${TOOL}" ]]; then
  echo "Missing ${TOOL}" >&2
  exit 1
fi

BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${APP_PATH}/Contents/Info.plist")"
EXECUTABLE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "${APP_PATH}/Contents/Info.plist")"
COMMAND_NAME="suniye"
if [[ "${BUNDLE_ID}" == *.preview ]]; then
  COMMAND_NAME="suniye-preview"
fi
if /usr/bin/pgrep -xq "${EXECUTABLE}"; then
  echo "${EXECUTABLE} is running. Quit it first: this check needs the app closed." >&2
  exit 1
fi

TEMP_HOME="$(mktemp -d)"
trap 'rm -rf "${TEMP_HOME:?}"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

echo "[1/5] Version"
"${TOOL}" --version >/dev/null || fail "--version"

echo "[2/5] Guide"
GUIDE="$("${TOOL}" skill show)"
grep -q "${COMMAND_NAME} status --json" <<<"${GUIDE}" || fail "the guide does not name ${COMMAND_NAME} status --json"

echo "[3/5] Skill files in a temporary home folder"
HOME="${TEMP_HOME}" "${TOOL}" skill install --json >/dev/null || fail "skill install"
for folder in .claude .agents; do
  [[ -f "${TEMP_HOME}/${folder}/skills/${COMMAND_NAME}/SKILL.md" ]] || fail "no ${folder} skill file"
done
STATUS="$(HOME="${TEMP_HOME}" "${TOOL}" skill status)"
[[ "$(grep -c ': current$' <<<"${STATUS}")" == "2" ]] || fail "skill status: ${STATUS}"
HOME="${TEMP_HOME}" "${TOOL}" skill remove >/dev/null || fail "skill remove"
[[ ! -e "${TEMP_HOME}/.claude/skills/${COMMAND_NAME}" ]] || fail "skill remove left the Claude Code skill"

echo "[4/5] App not running"
set +e
OUTPUT="$("${TOOL}" status --no-launch --json)"
CODE=$?
set -e
[[ "${CODE}" == "1" ]] || fail "status --no-launch exited ${CODE}"
grep -q '"app_not_running"' <<<"${OUTPUT}" || fail "status --no-launch: ${OUTPUT}"

echo "[5/5] Wrong usage"
set +e
"${TOOL}" meetings show latest --part nothing >/dev/null 2>&1
CODE=$?
set -e
[[ "${CODE}" == "2" ]] || fail "wrong usage exited ${CODE}"

echo "CLI checks passed."
