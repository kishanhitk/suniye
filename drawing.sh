# What macOS draws for the app while nothing changes on the page: the use of the processor by WindowServer and by the app, and the
# layers that cause it. The app runs with probe.dylib in it, so it gets a signature of this machine. fresh.sh reads this file.

hundredths() { ps -o time= -p "$1" | awk -F'[:.]' '{ s = 0; for (i = 1; i < NF; i++) s = s * 60 + $i; print s * 100 + $NF }'; }
LOAD=0
load() { # <what the user sees>
  local server a was_server was_app seconds=5
  server=$(pgrep -x WindowServer); a=$(app); sleep 1; was_server=$(hundredths "$server"); was_app=$(hundredths "$a"); sleep $seconds
  LOAD=$((($(hundredths "$server") - was_server) / seconds))
  note "LOAD $1: WindowServer $LOAD%, Suniye $((($(hundredths "$a") - was_app) / seconds))%"
}
probe() { python3 -I probe.py ask "$@"; }
listing() { # <name>
  note "LIST $1: $(probe list "$OUT/list-$1.txt"); $(grep '^window' "$OUT/list-$1.txt" | grep 'key=1' | cut -c1-300)"
  grep -h ANIMATION "$OUT/list-$1.txt" | cut -c1-400 | while IFS= read -r line; do note "  $line"; done
}
search() { # <name>
  note "SEARCH $1"
  python3 -I probe.py search "$OUT/before-$1.txt" "$(pgrep -x WindowServer)" > "$OUT/search-$1.txt" 2>&1
  grep -A3 -E '^(FOUND|the load|with all|window|!!|Traceback)|Error' "$OUT/search-$1.txt" | cut -c1-330 | while IFS= read -r line; do note "  $line"; done
}
tab() { # <tab> <state>
  ./ui press "$(app)" "$1" 3 || note "!! no tab $1"; sleep 2; load "$2, $1"
}

signed_here() {
  quit_app; sleep 1
  /usr/libexec/PlistBuddy -c "Add :com.apple.security.get-task-allow bool true" -c "Add :com.apple.security.device.audio-input bool true" \
    -c "Add :com.apple.security.personal-information.calendars bool true" "$PWD/debug.plist" > /dev/null
  ditto /Applications/Suniye.app "$PWD/probed/Suniye.app" && xattr -cr "$PWD/probed/Suniye.app"
  codesign --force --deep --sign - --entitlements debug.plist "$PWD/probed/Suniye.app" 2>&1 | tail -1
  sudo rm -rf /Applications/Suniye.app && ditto "$PWD/probed/Suniye.app" /Applications/Suniye.app || note "!! the app stays as it was"
  note "$(codesign -dv /Applications/Suniye.app 2>&1 | grep -E 'flags|Signature' | tr '\n' ' ')"
  # The answers of the user hold for the old signature. Without it, they hold for this one too.
  sudo sqlite3 "$HOME/Library/Application Support/com.apple.TCC/TCC.db" "UPDATE access SET csreq = NULL WHERE client = '$ID';" 2>&1 | tail -1
  sudo killall tccd; sleep 1
}
start_probed() {
  local _; rm -f /tmp/probe/loaded
  open --env "DYLD_INSERT_LIBRARIES=$PWD/probe.dylib" /Applications/Suniye.app
  for _ in $(seq 40); do [ -e /tmp/probe/loaded ] && break; sleep 0.5; done
  if [ ! -e /tmp/probe/loaded ]; then
    note "the probe did not come with the start, so the debugger loads it"
    sudo lldb --batch -p "$(app)" -o "expression -l objc -- (void *)dlopen(\"$PWD/probe.dylib\", 2)" -o "expression -l objc -- (char *)dlerror()" -o detach > "$OUT/attach.txt" 2>&1
    sleep 2; [ -e /tmp/probe/loaded ] || { note "!! no probe: $(tail -5 "$OUT/attach.txt" | tr '\n' ' ')"; return 1; }
  fi
  question 4 && answer Allow
  sleep 2; note "the app runs with the probe: $(probe list "$OUT/list-start.txt")"
}
# The page of the newest meeting, on the Transcript tab.
page() { to_list; open_meeting "$MEETING"; ./ui press "$(app)" Transcript 3 || note "!! no Transcript tab"; sleep 2; }
again() { quit_app; start_probed && page; }
# Tries what gave a high load in earlier runs.
busy() {
  [ $LOAD -lt 30 ] || return 0
  again; load "after a new start, Transcript"; [ $LOAD -lt 30 ] || return 0
  ./ui click "$(app)" "Ask about this meeting" 3 > /dev/null; ./ui key 53; tab Summary "after a click into the Ask field"; [ $LOAD -lt 30 ] || return 0
  note "--- a saved meeting gives no high load, so a recording"
  call one "by hand" 1 Allow 8 0; load "a recorded meeting, Transcript"; listing recorded; [ $LOAD -ge 30 ]
}

drawing() {
  note "=== drawing. Scroll bars: $(defaults read -g AppleShowScrollBars 2>&1 | tail -1)"
  signed_here
  note "$(python3 -I library.py library.json "$SUPPORT/meetings" 2>&1 | tail -1)"
  MEETING=$SUPPORT/meetings/$(python3 -I -c 'import json, pathlib, sys
rows = [(json.loads((f / "meeting.json").read_text())["startedAt"], f.name) for f in pathlib.Path(sys.argv[1]).iterdir()
        if (f / "segments.jsonl").exists() and 15 <= len((f / "segments.jsonl").read_text().splitlines()) <= 100]
print(max(rows)[1])' "$SUPPORT/meetings")
  start_probed || return 1
  to_list; load "the list"; listing list
  open_meeting "$MEETING"; load "the page as it opens"; listing opened; shot opened
  tab Notes "a saved meeting"; tab Summary "a saved meeting"; tab Transcript "a saved meeting"; listing transcript; shot transcript
  if busy; then
    search first; load "after the search"
    note "$(probe strip all)"; load "with no animation in any layer"; listing stripped
    again; load "after a new start, Transcript"
  fi

  note "--- the focus"
  ./ui click "$(app)" Title 3 > /dev/null || ./ui area "$(app)"; load "a click into the title"; listing title; shot title
  ./ui key 36; load "after Return in the title"; listing after-title
  ./ui click "$(app)" "Ask about this meeting" 3 > /dev/null; load "a click into the Ask field"; listing ask; shot ask
  ./ui key 53; load "after Escape"
  probe focus; load "no view has the focus"; listing no-focus
  open -a Finder; load "Finder in front"; listing finder; open /Applications/Suniye.app; load "Suniye in front again"

  note "--- other pages"
  ./ui press "$(app)" main-window-section-dashboard 3; load "the page Transcripts"
  ./ui press "$(app)" main-window-section-settings 3; load "Settings"; ./ui press "$(app)" "Back to *" 2
  to_list; load "the list again"

  note "--- scroll bars that show only while the user scrolls"
  quit_app; defaults write -g AppleShowScrollBars -string WhenScrolling; start_probed && page; load "scroll bars when scrolling, Transcript"; listing thin
  quit_app; defaults delete -g AppleShowScrollBars; start_probed && page; load "as before, Transcript"
  tab Summary "the second search"; [ $LOAD -lt 30 ] || search summary
}

# The text cursor of the page. No cursor blinks in a text without the focus. After a click into a text, its cursor shows,
# and a key types at the cursor and moves it. Two rounds over the tabs: the second one after a return to the page from the list.
CURSOR_FAULTS=0
cursor_fault() { CURSOR_FAULTS=$((CURSOR_FAULTS + 1)); note "!! $*"; }
value() { echo "$1" | sed -nE "s/.* $2=([-0-9]+).*/\1/p"; } # <line of a text> <key>
text_line() { grep -m1 -E "^text ([A-Za-z_]+\.)?$2 ${3:-}" "$OUT/texts-$1.txt"; } # <name> <class> [focus=1]
moved() { # <line before> <line after>: the cursor is on a later line (a wrap), or further right on the same line
  local y1 y2; y1=$(value "$1" y); y2=$(value "$2" y)
  [ "$y2" -gt "$y1" ] 2>/dev/null || { [ "$y2" = "$y1" ] && [ "$(value "$2" x)" -gt "$(value "$1" x)" ]; } 2>/dev/null
}
blinking() { # <name>
  local summary; summary=$(probe texts "$OUT/texts-$1.txt"); note "TEXTS $1: $summary"
  case $summary in *"focus: []"*) ;; *) cursor_fault "a cursor blinks in a text without the focus: $1" ;; esac
}
write_in() { # <name> <class>: clicks into the text, goes to the end of the line and types W
  local line before after
  probe texts "$OUT/texts-$1-a.txt" > /dev/null
  line=$(text_line "$1-a" "$2") || { cursor_fault "no text $2: $1"; return; }
  set -- "$1" "$2" $(echo "$line" | sed -E 's/.* screen=([-0-9]+),([-0-9]+),([0-9]+),([0-9]+).*/\1 \2 \3 \4/')
  ./ui at $(($3 + $5 / 2)) $(($4 + 10)) > /dev/null; sleep 1
  ./ui key 124 command; sleep 1
  probe texts "$OUT/texts-$1-b.txt" > /dev/null
  before=$(text_line "$1-b" "$2" "focus=1") || { cursor_fault "a click gives $2 no focus: $1"; return; }
  ./ui type W; sleep 1
  probe texts "$OUT/texts-$1-c.txt" > /dev/null
  after=$(text_line "$1-c" "$2" "focus=1") || { cursor_fault "$2 lost the focus after a key: $1"; return; }
  note "  $1 before the key: ${before#* focus=1 } | after: ${after#* focus=1 }"
  [ "$(value "$before" hidden)" = 0 ] && [ "$(value "$before" height)" -gt 0 ] 2>/dev/null || cursor_fault "no visible cursor after a click: $1"
  [ "$(value "$after" length)" = $(($(value "$before" length) + 1)) ] || cursor_fault "the key typed nothing: $1"
  moved "$before" "$after" || cursor_fault "the cursor did not move after a key: $1"
}
cursor() {
  local round tab body
  note "=== cursor"
  again || return 1
  blinking opened
  for round in 1 2; do
    for tab in Summary Notes Transcript; do
      ./ui press "$(app)" "$tab" 3 > /dev/null || cursor_fault "no tab $tab"; sleep 2
      blinking "$round-$tab"
      body=NativeTextView; [ "$tab" = Transcript ] && body=MeetingTranscriptTextView
      write_in "$round-$tab-title" TitleTextView
      write_in "$round-$tab-body" "$body"
      probe focus > /dev/null; sleep 1
    done
    note "--- back to the list, and to the page again"
    to_list; sleep 2; open_meeting "$MEETING"; sleep 2; blinking "$round-reopened"
  done
  note "CURSOR: $CURSOR_FAULTS faults"
}
