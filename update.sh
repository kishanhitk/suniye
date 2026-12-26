# update.sh: a released version replaces itself with the next one, as it does on the Mac of a user. fresh.sh reads this file.

version() { /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' -c 'Print :CFBundleVersion' /Applications/Suniye.app/Contents/Info.plist | tr '\n' ' '; }
updates() { grep -E 'sparkle|update status' "$SUPPORT/logs/app.log" | tail -"$1" | sed -E 's/^[^ ]+ ?//' | tr '\n' '|'; }
first_meeting() { # the folder of the oldest meeting
  python3 -I -c 'import glob, json, os, sys
found = [(json.load(open(f))["startedAt"], os.path.dirname(f)) for f in glob.glob(sys.argv[1] + "/meetings/*/meeting.json")]
print(min(found)[1])' "$SUPPORT"
}
settings() { defaults export $ID "$1"; }
changed_settings() { # <before> <after>: the names of the settings that are gone or different
  python3 -I -c 'import plistlib, sys
old, new = (plistlib.load(open(p, "rb")) for p in sys.argv[1:])
print("gone:", [k for k in old if k not in new], "changed:", [k for k in old if k in new and old[k] != new[k]], "new:", [k for k in new if k not in old])' "$1" "$2"
}

# Settings, General: the next version comes from the test builds of main.
tip_channel() {
  note "=== channel: Tip"
  ./ui press "$(app)" main-window-section-settings 5; sleep 1; ./ui press "$(app)" settings-pane-general 3; sleep 1
  ./ui press "$(app)" Stable 3 || note "!! no update channel in Settings"
  sleep 1; ./ui press "$(app)" Tip 3 || note "!! no channel Tip"
  sleep 1; shot channel
}

# The app must ask before the update ends a recording. After Keep Recording, the update waits.
restart_while_recording() {
  ./ui press "$(app)" "Restart to update" 3 || note "!! the window does not offer the update"
  sleep 2; shot update-while-recording
  if ./ui has "$(app)" "A meeting is recording"; then note "the app asks before it ends the recording"; else note "!! no question before the recording ends"; fi
  ./ui press "$(app)" "Keep Recording" 3 || note "!! no Keep Recording button"
  sleep 3; shot update-waits
  if ./ui has "$(app)" "Restart to update"; then note "the update waits"; else note "!! the window does not offer the update again"; fi
}

update() {
  local old from p first interrupted
  old=$(version); note "=== update: the app looks for a new version in the background, from $old"
  mkdir -p "$OUT/update"; first=$(first_meeting)
  # A note of the user, typed into a finished meeting.
  to_list; open_meeting "$first"; ./ui press "$(app)" Notes 3; sleep 1
  # The tab puts the caret in the notes.
  ./ui type "Order the cake for Friday."; sleep 4; shot update-note
  note "the typed note: $(cat "$first/notes.txt" 2>/dev/null | tr '\n' '|')"
  quit_app
  # The settings of the update that every user has.
  defaults delete $ID SUEnableAutomaticChecks; defaults delete $ID SUAutomaticallyUpdate; defaults delete $ID SULastCheckTime 2>/dev/null
  start_app; from=$(date +%s)
  note "$(grep -o 'install: path=.*read_only_volume=[a-z]*' "$SUPPORT/logs/app.log" | tail -1)"
  if shows "Restart to update" 420; then note "the update is ready after $(($(date +%s) - from)) s"; else note "!! no update in 420 s"; shot update-none; note "$(updates 8)"; return 1; fi
  shot update-ready

  call update "by hand" 1 Allow 0 0 "30:update"; interrupted=$MEETING
  [ "$(version)" = "$old" ] || note "!! the app was replaced while it ran"
  settings before.plist; cp -R "$SUPPORT/meetings" before
  p=$(app); from=$(date +%s)
  ./ui menu "$p" "Restart to Update" || note "!! no Restart to Update in the menu bar"
  while [ $(($(date +%s) - from)) -lt 120 ]; do [ -n "$(app)" ] && [ "$(app)" != "$p" ] && break; sleep 0.5; done
  if [ -z "$(app)" ] || [ "$(app)" = "$p" ]; then note "!! the app did not come back in 120 s; $(updates 8)"; shot update-gone; start_app || return 1; fi
  note "the new version runs $(($(date +%s) - from)) s after the click: $(version)"
  [ "$(version)" != "$old" ] || note "!! it is still the old version"
  question 8 && { shot update-question; note "!! macOS asks after the update"; }
  shot update-new-version
  note "signature: $(codesign --verify --deep --strict /Applications/Suniye.app 2>&1 | tr '\n' ' ')$(spctl --assess --type execute -vv /Applications/Suniye.app 2>&1 | tr '\n' ' ')"
  settings after.plist; note "settings $(changed_settings before.plist after.plist)"
  diff -rq before "$SUPPORT/meetings" > "$OUT/update/files.txt"; note "files of the meetings that changed: $(wc -l < "$OUT/update/files.txt" | tr -d ' ') $(head -5 "$OUT/update/files.txt" | tr '\n' '|')"

  to_list; shot update-list; open_meeting "$first"
  for tab in Summary Transcript Notes; do ./ui press "$(app)" $tab 3; sleep 1; shot "update-$tab"; done
  if ./ui has "$(app)" "Order the cake for Friday."; then note "the typed note is there"; else note "!! the page does not show the typed note"; fi
  if step model; then
    # The restart stopped the summary of this meeting. The new version writes it.
    from=$(date +%s)
    until grep -qE '"status" *: *"(done|summaryFailed)"' "$interrupted/meeting.json" || [ $(($(date +%s) - from)) -ge 900 ]; do sleep 5; done
    note "the summary that the restart stopped: $(grep -oE '"status" *: *"[a-zA-Z]+"' "$interrupted/meeting.json") after $(($(date +%s) - from)) s"
    to_list; open_meeting "$interrupted"; ./ui press "$(app)" Summary 3; sleep 1; shot update-interrupted
  fi
  # The permissions of the old version hold for the new one.
  call updated "by hand" 1 Allow 0 0
  if grep -q "question of macOS\|macOS asks" <(tail -40 "$OUT/log.txt" | sed -n '/=== updated/,$p'); then note "!! macOS asked for a permission again"; else note "macOS asked for no permission again"; fi
}
