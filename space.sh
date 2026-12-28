# space.sh: how the app reads the free space of the disk, in the onboarding of a new user. fresh.sh reads this file.

MODELS="$SUPPORT/models"

# The app as after its installation: no settings, no files.
new_user() {
  [ "${GITHUB_ACTIONS:-}" = true ] || { echo "only for a GitHub machine" >&2; exit 1; }
  quit_app; defaults delete $ID; rm -rf "$HOME/Library/Application Support/Suniye"; no_updates
}
# Presses the button of the welcome page, and says if the app starts the download of the speech model.
start_button() { # <case> <folder for the figures>
  ./ui wait "$(app)" "Speak freely." 30 || note "!! $1: no welcome page"
  ./ui press "$(app)" "Try your first dictation" 5 || note "!! $1: no button"
  question 6 && answer Allow
  sleep 4; shot "$1"
  if ./ui has "$(app)" "Not enough free disk space"; then note "$1: THE APP REFUSES"; else note "$1: THE APP GOES ON"; fi
  note "$1: macOS says $(./space "$2"); downloads that started: $(grep -c 'model download started' "$SUPPORT/logs/app.log"); $(grep -o 'free disk space .*' "$SUPPORT/logs/app.log" | tail -1)"
}

# The disk of the Mac is full. The user makes room and presses the button again.
full_disk() {
  note "=== fulldisk: the disk is full, then the user makes room"
  new_user
  ./space "$HOME" fill "$HOME/other.bin" 900000000; note "the disk is full now: $(./space "$HOME")"
  start_app; start_button full-disk "$HOME"
  rm "$HOME/other.bin"; sleep 5; note "room again: $(./space "$HOME")"
  start_button room-again "$HOME"
  if ./ui has "$(app)" "Not enough free disk space"; then
    quit_app; start_app; start_button room-after-restart "$HOME"
  fi
}

# The files of the app are on another volume, as with a second disk.
other_volume() {
  note "=== othervolume: the models are on another volume"
  new_user; mkdir -p "$MODELS"
  hdiutil create -quiet -size 4g -type SPARSE -fs APFS -volname Second second && hdiutil attach -quiet -nobrowse -mountpoint "$MODELS" second.sparseimage || { note "!! no second volume"; return 1; }
  dd if=/dev/zero of="$MODELS/other.bin" bs=1048576 count=3100 2> /dev/null
  start_app; start_button other-volume-full "$MODELS"
  rm "$MODELS/other.bin"; sleep 5
  start_button other-volume "$MODELS"
  quit_app; hdiutil detach -quiet "$MODELS" -force || note "!! the second volume stays"
}

# The macOS service that counts the files that it can delete does not answer the app.
no_space_service() {
  note "=== nospace: no answer from the service of macOS"
  new_user; BLOCKED=1; start_app; start_button no-service "$HOME"
  note "the figures of macOS with no service: $(sandbox-exec -p "$PROFILE" ./space "$HOME")"
  # The old version would never leave the welcome page.
  if ./ui has "$(app)" "Not enough free disk space"; then BLOCKED=; fi
  new_user; start_app
}

# A recording while the service does not answer.
blocked_recording() {
  quit_app; BLOCKED=1; start_app
  call blocked "by hand" 1 Allow 8 0
  note "the figures in the log: $(grep -o 'free disk space .*' "$SUPPORT/logs/app.log" | sort | uniq -c | tr '\n' '|')"
  note "processes of the app: $(pgrep -x Suniye | wc -l | tr -d ' ')"
  quit_app; BLOCKED=; start_app
}

PROFILE='(version 1)(allow default)(deny mach-lookup (global-name "com.apple.cache_delete.public"))'
# launchd starts the app, so that the questions of macOS are about the app and not about the shell.
start_blocked() {
  python3 -I -c 'import plistlib, sys
plistlib.dump({"Label": "dev.suniye.blocked", "RunAtLoad": True, "ProcessType": "Interactive",
               "ProgramArguments": ["/usr/bin/sandbox-exec", "-p", sys.argv[1], "/Applications/Suniye.app/Contents/MacOS/Suniye"]}, open("blocked.plist", "wb"))' "$PROFILE"
  launchctl bootout "gui/$(id -u)/dev.suniye.blocked" 2> /dev/null; sleep 1
  launchctl bootstrap "gui/$(id -u)" "$PWD/blocked.plist" || note "!! launchd does not start the app"
}
