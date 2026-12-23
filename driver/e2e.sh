#!/bin/bash
# The driver for a GitHub machine: Suniye in /Applications, with the home of the machine. The second argument, a lane, has no use here.
set -u
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "only for a GitHub machine" >&2; exit 1; }
AX=$(cd "$(dirname "$0")" && pwd)/axdrv; CMD=$1; shift 2
ID=dev.suniye.app
running() { P=$(pgrep -x Suniye | head -1); [ -n "$P" ] || { echo "not running" >&2; exit 1; }; }

# A user who finished the onboarding, with no analytics and no updates.
prefs() {
  /usr/bin/python3 -I - prefs.plist <<'PY'
import json, plistlib, sys
general = {
    "onboardingProgress": "finished", "hasSeenOnboardingWelcome": True, "hasCompletedCoreOnboarding": True, "firstLaunchRecorded": True,
    "shareAnalyticsEnabled": False, "updateChannel": "stable", "hideFloatingIndicatorWhenIdle": True, "soundFeedbackEnabled": False,
    "magicFormatNudgeDismissed": True, "localGemmaDownloadCancelled": True, "accessibilityDragHelperEnabled": False,
}
meeting = {"callStartAction": "doNothing", "calendarConnected": False, "calendarCardAnswered": True, "remindBeforeMeetings": False, "showNextMeetingInMenuBar": False}
with open(sys.argv[1], "wb") as f:
    plistlib.dump({
        "dev.suniye.general.settings": json.dumps(general).encode(), "dev.suniye.meeting.settings": json.dumps(meeting).encode(),
        "SUEnableAutomaticChecks": False, "SUAutomaticallyUpdate": False,
    }, f)
PY
  defaults import $ID prefs.plist && rm prefs.plist
}
start() {
  open /Applications/Suniye.app
  local _; for _ in $(seq 60); do pgrep -x Suniye > /dev/null && break; sleep 0.5; done
  running; "$AX" wait "$P" --role AXWindow --wait 60 > /dev/null || { echo "no window" >&2; exit 1; }
}

case $CMD in
  home) echo "$HOME" ;;
  idle) echo 9999 ;;
  pid) running; echo "$P" ;;
  setup) prefs ;;
  prove) defaults read $ID | head -5 ;;
  start | show) start ;;
  hide) running; "$AX" press "$P" --role AXCloseButton > /dev/null 2>&1 ;;
  stop) running; kill -TERM "$P"; for _ in $(seq 40); do kill -0 "$P" 2> /dev/null || exit 0; sleep 0.5; done; kill -KILL "$P" ;;
  ax) sub=$1; shift; running; "$AX" "$sub" "$P" "$@" ;;
  text) running; "$AX" text "$P" "$@" ;;
  *) echo "no command $CMD" >&2; exit 2 ;;
esac
