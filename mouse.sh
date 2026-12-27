# mouse.sh: the rows that need a real mouse. fresh.sh reads this file after edit.sh.
# mouse_pill: T3, the pill on hover during a call, at the bottom and at the top of the screen.
# mouse_folder: D1, the folder of "Save a copy as Markdown": the panel, Cancel, Folder, Choose… and the file after a summary.
# mouse_links: 631, link clicks in the summary and the notes, and clicks at the first and the last letter of a link.
# mouse_locks: 632, no edit of the transcript or the summary while a summary or a transcript is written.

LINKS=$OUT/rows/link-requests.txt

seg_text() { # <meeting folder>: the text of all lines
  python3 -I -c 'import json, sys
rows = [s for r in map(json.loads, filter(str.strip, open(sys.argv[1] + "/segments.jsonl", encoding="utf-8"))) for s in (r if isinstance(r, list) else [r])]
print("\n".join(s["text"] for s in rows))' "$1" 2>/dev/null
}
last_lines() { # <meeting folder>: the last 3 lines, as the pill shows them
  python3 -I -c 'import json, sys
rows = [s for r in map(json.loads, filter(str.strip, open(sys.argv[1] + "/segments.jsonl", encoding="utf-8"))) for s in (r if isinstance(r, list) else [r])]
rows.sort(key=lambda s: s["audioStart"])
print(" | ".join("%s: %s" % (s.get("speaker") or s["track"], s["text"][:60]) for s in rows[-3:]))' "$1" 2>/dev/null
}
pill_state() { grep 'floating indicator update state=' "$SUPPORT/logs/app.log" | tail -1 | sed 's/.*state=//'; }

# The elements of the pill window, read while the pointer is over the pill: the pill is wider than at rest, and one element
# above it (or below it, at the top of the screen) holds the last 3 lines of the transcript.
pill_check() { # <file of ui panel> <above|below> <width at rest> <meeting folder> <lines in the Transcript tab>
  python3 -I -c 'import json, re, sys
items = []
for line in open(sys.argv[1], encoding="utf-8"):
    parts = line.rstrip("\n").split(" ", 5)
    if len(parts) == 6 and all(p.lstrip("-").isdigit() for p in parts[:4]):
        items.append((*map(int, parts[:4]), parts[4], parts[5]))
pill = [i for i in items if "Meeting recording" in i[5] or "Meeting paused" in i[5]]
def parsed(line):
    try: return json.loads(line)
    except ValueError: return []
rows = [s for r in map(parsed, filter(str.strip, open(sys.argv[4] + "/segments.jsonl", encoding="utf-8"))) for s in (r if isinstance(r, list) else [r])]
starts = {s["id"]: s["text"].strip()[:15].lower() for s in rows if len(s["text"].strip()) >= 8}
def shown(i): return [k for k, t in starts.items() if t in i[5].lower()]
peeks = sorted((i for i in items if i not in pill and i[4] != "AXWindow" and shown(i)), key=lambda i: -len(shown(i)))
if not pill: sys.exit(print("no pill element") or 1)
x, y, w, h = pill[0][:4]
if not peeks: sys.exit(print("pill %d x %d at y %d; no element with lines of the transcript" % (w, h, y)) or 1)
# The microphone hears the call, so two segments can hold the same words: the lines are counted by their times.
px, py, pw, ph = peeks[0][:4]; n = len(re.findall(r"(?<![\d:])\d{1,2}(?::\d\d){1,2}(?![\d:])", peeks[0][5]))
side = "above" if py + ph <= y + 2 else "below" if py >= y + h - 2 else "over"
want = min(3, int(sys.argv[5]))
print("pill %d x %d at y %d (at rest %s wide); lines %d x %d at y %d, %s the pill, with %d lines (the Transcript tab has %s): %s" % (w, h, y, sys.argv[3], pw, ph, py, side, n, sys.argv[5], peeks[0][5][:160]))
sys.exit(0 if w >= int(sys.argv[3]) + 150 and n == want > 0 and side == sys.argv[2] else 1)' "$@"
}
pill_width() { ./ui frame "$(app)" "Meeting recording" 2> /dev/null | awk '{print $3}'; }

# The pointer goes over the pill; a picture shows the pill and its lines.
pill_hover() { # <picture> <above|below>
  local p rest out first try code fc; p=$(app); rest=$(pill_width)
  ./ui over "$p" "Meeting recording" 3 > /dev/null || { note "!! T3: no pill with the name “Meeting recording”"; return 1; }
  sleep 1.5
  # The pill shows the last 3 of the lines that the Transcript tab shows; the disk also has lines that do not show yet.
  # A new line can show while the picture is taken: the reads before and after the picture must both pass.
  for try in 1 2 3; do
    first=$(pill_read "$1" "$2" "$rest"); fc=$?; shot "$1"; out=$(pill_read "$1" "$2" "$rest"); code=$?
    [ $fc = 0 ] && [ $code = 0 ] && break
    note "T3 $1: before the picture: $first"
  done
  note "T3 $1: $(./ui front); $out; the state in app.log: $(pill_state); the last lines on the disk: $(last_lines "$MEETING")"
  [ $fc = 0 ] && [ $code = 0 ]
}
# The lines of the transcript field. ui text prints its label in the brackets, then the same text as its value after "] ".
tab_lines() {
  ./ui text "$(app)" | awk '/^\[field [0-9][0-9]?:[0-9][0-9](:[0-9][0-9])?\t/ {f=1} f && /^\]/ {exit} f && /^(\[field )?[0-9][0-9]?:[0-9][0-9](:[0-9][0-9])?\t/ {n++} END {print n+0}'
}
# One read of the pill and the Transcript tab, as pill_check prints it.
pill_read() { # <picture> <above|below> <width at rest>
  ./ui panel "$(app)" "Meeting recording" > "$OUT/pill/$1.txt" 2>&1
  pill_check "$OUT/pill/$1.txt" "$2" "${3:-0}" "$MEETING" "$(tab_lines)"
}
pill_away() { # <picture>
  ./ui pointer 40 300 > /dev/null; sleep 1.5; shot "$1"; note "T3 $1: the state in app.log: $(pill_state); the pill is $(pill_width) wide"
}

mouse_pill() {
  local player w h end
  note "=== T3: the pill on hover during a call"
  mkdir -p "$OUT/pill"; before=$(meetings)
  open /Applications/Suniye.app; sleep 1
  ./ui press "$(app)" main-window-section-meetings 5; sleep 1
  play 3; sleep 3
  ./ui press "$(app)" "Record Meeting" 5 || { note "!! T3: no Record Meeting button"; kill $player; return 1; }
  question 12 && answer Allow
  end=$(($(date +%s) + 30))
  until MEETING=$(new_meeting); [ -n "$MEETING" ] || [ "$(date +%s)" -ge $end ]; do sleep 1; done
  [ -n "$MEETING" ] || { note "!! T3: no new meeting"; kill $player; return 1; }
  MEETING=$SUPPORT/meetings/$MEETING
  # The lines of the pill are the live lines: 5 or more of them show that the pill holds only the last 3.
  end=$(($(date +%s) + 150))
  while [ "$(seg_count "$MEETING" 2>/dev/null || echo 0)" -lt 5 ] && [ "$(date +%s)" -lt $end ]; do sleep 2; done
  note "T3: $(seg_count "$MEETING" 2>/dev/null) lines on the disk"
  ./ui press "$(app)" Transcript 3 > /dev/null || note "!! T3: no Transcript tab on the page"
  # The Allow answer leaves another app in front.
  open /Applications/Suniye.app; sleep 2
  ./ui front | grep -qx 'front: Suniye' || note "!! T3: $(./ui front): the next check does not have Suniye in front"
  pill_away pill-rest
  verdict "T3: with Suniye in front, the pointer over the pill opens it, with the last 3 lines above it" pill_hover pill-hover-app-in-front above
  # In a call the user is in the call app, and Suniye is not in front.
  open -a Finder; sleep 2
  pill_away pill-rest-finder-in-front
  verdict "T3: with another app in front, the pointer over the pill opens it, with the last 3 lines above it" pill_hover pill-hover-finder-in-front above
  pill_away pill-away
  # A drag puts the pill at the top of the screen. Its lines then show below it.
  read -r w h <<< "$(./ui screen)"
  note "T3: the screen is $w x $h; $(./ui dragto "$(app)" "Meeting recording" $((w / 2)) 50 2>&1)"
  sleep 1; pill_away pill-top-rest
  note "T3: after the drag: the pill at $(./ui frame "$(app)" "Meeting recording"); status $(status_of "$MEETING"); muted: $(grep -c -i 'mute' "$SUPPORT/logs/app.log") log lines with mute"
  verdict "T3: at the top of the screen, the pointer over the pill opens it, with the last 3 lines below it" pill_hover pill-hover-top below
  pill_away pill-top-away
  ./ui action "$(app)" Stop || stop_recording
  kill $player 2>/dev/null
  keep pill "$MEETING"
}

md_settings() {
  defaults export $ID - > md-settings.plist 2>&1
  python3 -I -c 'import json, plistlib, sys
p = plistlib.load(open(sys.argv[1], "rb"))
s = json.loads(p.get("dev.suniye.meeting.settings", b"{}"))
print("markdownCopy=%s folder=%s" % (s.get("markdownCopy"), s.get("markdownCopyFolder")))' md-settings.plist 2>&1 | tail -1
}
md_switch() { ./ui text "$(app)" | grep -F 'Save a copy as Markdown' | grep -E '^\[(CheckBox|Switch)' | head -1; }
md_folder_row() { ./ui text "$(app)" | grep -A3 -x 'Folder' | tr '\n' '|'; }
panel_shows() { ./ui wait "$(app)" "New Folder" 8; }

mouse_folder() {
  local m id copy end out
  note "=== D1: the folder of the Markdown copy"
  mkdir -p "$ROWS" "$DESK" "$WAIT"; : > "$ROWS/results.tsv"
  open /Applications/Suniye.app; sleep 1
  # The Markdown rows are the last ones of Settings → Meetings: a tall window shows them with no scroll.
  read -r w h <<< "$(./ui screen)"; note "D1: $(./ui window "$(app)" 0 25 900 $((h - 25)))"
  settings_page d1-settings
  note "D1: before: $(md_settings); the switch: $(md_switch)"
  note "D1: $(./ui reveal "$(app)" "Save a copy as Markdown" 2>&1)"
  ./ui click "$(app)" "Save a copy as Markdown" 3 > /dev/null || { note "!! D1: no switch Save a copy as Markdown"; return 1; }
  if panel_shows; then note "pass D1: the switch with no folder opens the folder panel"; else note "!! FAIL D1: the switch with no folder opens the folder panel"; shot d1-no-panel; return 1; fi
  sleep 1; shot d1-panel-first
  ./ui click "$(app)" Cancel 3 > /dev/null || note "!! D1: no Cancel in the panel"
  sleep 2; shot d1-after-cancel
  out=$(md_switch)
  verdict "D1: Cancel leaves the copy off ($(md_settings); the switch: $out)" eval '! panel_shows && md_settings | grep -qE "markdownCopy=(None|False)" && grep -qE "\| 0(\]| \|)" <<< "$out"'

  ./ui click "$(app)" "Save a copy as Markdown" 3 > /dev/null
  panel_shows || note "!! D1: no folder panel after the second switch"
  ./ui left "$(app)" Desktop 5 > /dev/null || note "!! D1: no Desktop in the panel"
  sleep 2; shot d1-panel-desktop
  ./ui click "$(app)" Choose 3 > /dev/null || note "!! D1: no Choose button in the panel"
  question 3 && { shot d1-macos-asks-desktop; answer Allow; }
  sleep 2; shot d1-folder-desktop
  verdict "D1: a chosen folder turns the copy on and shows in Folder ($(md_settings); row: $(md_folder_row))" eval 'md_settings | grep -q "markdownCopy=True folder=$HOME/Desktop$" && md_folder_row | grep -qF "~/Desktop"'

  ./ui reveal "$(app)" "Choose…" > /dev/null 2>&1
  ./ui click "$(app)" "Choose…" 3 > /dev/null || note "!! D1: no Choose… button"
  panel_shows || note "!! D1: no folder panel after Choose…"
  ./ui left "$(app)" Documents 5 > /dev/null || note "!! D1: no Documents in the panel"
  sleep 2; shot d1-panel-documents
  ./ui click "$(app)" Choose 3 > /dev/null || note "!! D1: no Choose button in the panel"
  question 3 && { shot d1-macos-asks-documents; answer Allow; }
  sleep 2; shot d1-folder-documents
  verdict "D1: Choose… changes the folder ($(md_settings); row: $(md_folder_row))" eval 'md_settings | grep -q "markdownCopy=True folder=$HOME/Documents$" && md_folder_row | grep -qF "~/Documents"'

  vtt d1-copy copper
  import_row d1-copy.vtt panel; m=$(folder_of d1-copy.vtt)
  [ -d "$m" ] || { note "!! D1: d1-copy.vtt made no meeting"; return 1; }
  page "$m" Summary
  ./ui press "$(app)" "Download*" 5 || note "the Download button is not there"
  wait_status "$m" 1500
  question 3 && { shot d1-macos-asks-at-save; answer Allow; }
  id=$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1] + "/meeting.json"))["id"])' "$m")
  end=$(($(date +%s) + 30)); copy=
  while [ -z "$copy" ] && [ "$(date +%s)" -lt $end ]; do copy=$(grep -l "^suniye: $id" "$HOME/Documents"/*.md 2>/dev/null | head -1); sleep 1; done
  [ -n "$copy" ] && cp "$copy" "$ROWS/d1-copy.md"
  note "D1: the files in Documents: $(ls "$HOME/Documents" | tr '\n' '|'); on the Desktop: $(ls "$DESK" | grep '\.md$' | tr '\n' '|')"
  verdict "D1: after the summary ($(status_of "$m")) the file is in the chosen folder (${copy:-no file})" eval '[ "$(status_of "$m")" = done ] && [ -n "$copy" ] && [ "$(sed -n 2p "$copy")" = "suniye: $id" ]'
  verdict "D1: the first folder has no copy" eval '! grep -l "^suniye: $id" "$DESK"/*.md > /dev/null 2>&1'
  settings_page d1-settings-end
}

# A web server on this machine for the links: each request is a line "<path> <browser>" in $LINKS.
link_server() {
  [ -f "$LINKS" ] && return 0
  mkdir -p "$(dirname "$LINKS")"; : > "$LINKS"
  sudo python3 -I -c 'import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        with open(sys.argv[1], "a") as f: f.write("%s %s\n" % (self.path, self.headers.get("User-Agent", "-")[:80]))
        self.send_response(200); self.send_header("Content-Type", "text/html"); self.send_header("Cache-Control", "no-store"); self.end_headers()
        self.wfile.write(("<title>link %s</title><h1>link %s</h1>" % (self.path, self.path)).encode())
    def log_message(self, *a): pass
http.server.ThreadingHTTPServer(("127.0.0.1", 80), H).serve_forever()' "$LINKS" > /dev/null 2>&1 &
  sleep 2
  curl -s -m 3 -o /dev/null http://127.0.0.1/probe && note "631: the link server answers" || note "!! 631: the link server does not answer"
  # The first start of the browser on a new Mac is slow; it comes here, before the checks. The browser stays open: a new start
  # opens the tabs of the last one again, and those requests would count as clicks.
  open http://127.0.0.1/warm
  local end=$(($(date +%s) + 60))
  until grep -q '^/warm ' "$LINKS" || [ "$(date +%s)" -ge $end ]; do sleep 1; done
  sleep 3; shot link-browser-warm
  note "631: the browser: $(grep -m1 '^/warm ' "$LINKS" || echo '!! no request in 60 s')"
}
requested() { # <path> <count before> <seconds>: until the server has a new request of the path
  local end=$(($(date +%s) + $3))
  until [ "$(grep -c "^$1 " "$LINKS")" -gt "$2" ]; do [ "$(date +%s)" -lt $end ] || return 1; sleep 0.5; done
}
browser_shows() { # <path>: the text of a browser window holds the path
  local b p
  for b in Safari "Google Chrome" firefox "Microsoft Edge"; do
    for p in $(pgrep -x "$b"); do ./ui text "$p" 2>/dev/null | grep -qF "$1" && { echo "$b"; return 0; }; done
  done
  return 1
}
# A click on a link: the browser opens it. True when the server got the path. A browser window that shows the path is only
# noted: a browser can open the windows of its last run again.
link_click() { # <picture> <text> <offset> <share> <path>
  local n out shown
  n=$(grep -c "^$5 " "$LINKS")
  out=$(./ui clickchar "$(app)" "$2" "$3" "$4" 2>&1)
  requested "$5" "$n" 20; sleep 2; shot "$1"
  shown=$(browser_shows "$5")
  note "631 $1: $out; requests of $5: $n before, $(grep -c "^$5 " "$LINKS") now; a browser shows it: ${shown:-no}; $(./ui caret "$(app)" 2>&1 | head -1)"
  [ "$(grep -c "^$5 " "$LINKS")" -gt "$n" ]
}
# A click at the first or the last letter: no browser, and the caret next to the link.
edge_click() { # <picture> <text> <offset> <share> <path> <whole link> <start|end>
  local n out caret where
  n=$(grep -c "^$5 " "$LINKS")
  out=$(./ui clickchar "$(app)" "$2" "$3" "$4" 2>&1)
  sleep 1; caret=$(./ui caret "$(app)" "$6" 2>&1 | tr '\n' ' ')
  requested "$5" "$n" 8; shot "$1"
  note "631 $1: $out; requests of $5: $n before, $(grep -c "^$5 " "$LINKS") now; $caret"
  if [ "$7" = start ]; then where=$(sed -n 's/.*the text starts at \([0-9]*\) .*/\1/p' <<< "$caret"); else where=$(sed -n 's/.*and ends at \([0-9]*\).*/\1/p' <<< "$caret"); fi
  [ "$(grep -c "^$5 " "$LINKS")" -eq "$n" ] && [ -n "$where" ] && grep -q "^caret: $where length 0" <<< "$caret"
}
# The rows of one editor: a link and a web address, while the caret is in the editor, after a new open, and at their edges.
link_rows() { # <meeting folder> <Summary|Notes> <prefix of the paths>
  local m=$1 tab=$2 k=$3 bare link file
  bare="http://127.0.0.1/$k-bare"; link="[zeta notes](http://localhost/$k-link)"
  page "$m" "$tab"
  # The line goes at the top of the summary: a page that opens again shows the top.
  if [ "$tab" = Summary ]; then ./ui clickarea "$(app)" "## Overview" > /dev/null; ./ui key 126 command; file=$m/summary.md; else file=$m/notes.txt; fi
  # Then Return: the caret stays in the editor, on the next line, where the link shows as a link.
  ./ui type "Read $bare and $link today."; ./ui key 36
  [ "$tab" = Notes ] && ./ui type "Next line."
  sleep 3; note "631 $tab: $(./ui caret "$(app)" 2>&1 | head -1)"
  note "631 $tab: the line on the disk: $(grep -F "$k-bare" "$file" | head -1)"
  verdict "631 $tab: a link opens in the browser while the caret is in the editor" link_click "$k-link-editing" "zeta notes" 2 0.5 "/$k-link"
  open /Applications/Suniye.app; sleep 1
  verdict "631 $tab: a web address opens in the browser while the caret is in the editor" link_click "$k-bare-editing" "$bare" 10 0.5 "/$k-bare"
  page "$m" "$tab"
  verdict "631 $tab: a link opens in the browser after a new open of the page" link_click "$k-link-open" "zeta notes" 2 0.5 "/$k-link"
  page "$m" "$tab"
  verdict "631 $tab: a web address opens in the browser after a new open of the page" link_click "$k-bare-open" "$bare" 10 0.5 "/$k-bare"
  page "$m" "$tab"
  verdict "631 $tab: a click at the first letter of a link puts the caret before it" edge_click "$k-link-first" "zeta notes" 0 0.1 "/$k-link" "$link" start
  page "$m" "$tab"
  verdict "631 $tab: a click at the last letter of a link puts the caret after it" edge_click "$k-link-last" "zeta notes" 9 0.9 "/$k-link" "$link" end
  page "$m" "$tab"
  verdict "631 $tab: a click at the first letter of a web address puts the caret before it" edge_click "$k-bare-first" "$bare" 0 0.1 "/$k-bare" "$bare" start
  page "$m" "$tab"
  verdict "631 $tab: a click at the last letter of a web address puts the caret after it" edge_click "$k-bare-last" "$bare" $((${#bare} - 1)) 0.9 "/$k-bare" "$bare" end
  note "631 $tab: the line on the disk at the end: $(grep -F "$k-bare" "$file" | head -1)"
}

mouse_links() {
  local m
  note "=== 631: link clicks in the summary and the notes"
  mkdir -p "$ROWS" "$DESK" "$WAIT"; : > "$ROWS/results.tsv"
  link_server
  vtt l-links lantern
  import_row l-links.vtt panel; m=$(folder_of l-links.vtt)
  [ -d "$m" ] || { note "!! 631: l-links.vtt made no meeting"; return 1; }
  page "$m" Summary
  ./ui press "$(app)" "Download*" 5 || note "the Download button is not there"
  wait_status "$m" 1500 || return 1
  link_rows "$m" Summary s
  link_rows "$m" Notes n
  cp "$m/summary.md" "$ROWS/631-summary.md"; cp "$m/notes.txt" "$ROWS/631-notes.txt" 2> /dev/null
  cp "$LINKS" "$ROWS/631-link-requests.txt"
}

# One typing in one part of the page. It prints what has the focus. 2: the part has no text area to type in.
type_in() { # <Transcript|Summary> <word in the transcript> <mark>
  local f
  ./ui press "$(app)" "$1" 3 > /dev/null; sleep 1
  if [ "$1" = Transcript ]; then
    ./ui clickchar "$(app)" "$2" 0 0.5 > /dev/null || { echo "no transcript text “$2” to click"; return 2; }
  else
    ./ui clickarea "$(app)" "## " > /dev/null 2>&1 || { echo "the Summary tab shows no editor"; return 2; }
  fi
  f=$(./ui focus "$(app)")
  grep -q '^focus: AXTextArea' <<< "$f" || { echo "the click put the focus elsewhere: $f"; return 2; }
  ./ui type "$3" > /dev/null; ./ui key 36 > /dev/null; sleep 1
  cut -c1-80 <<< "$f"
}
no_marks() { # <meeting folder> <marks as a grep -E pattern>
  ! seg_text "$1" | grep -qE "$2" && ! grep -qE "$2" "$1/summary.md" 2> /dev/null
}
# The typing in a part counts only when the writing still runs after it. lock_marks gets the marks that count.
lock_check() { # <row text> <meeting folder> <word in the transcript> <mark> <command that is true while the writing runs>
  local part mark focus code shown=""
  lock_marks=""
  for part in Summary Transcript; do
    mark=$(cut -c1 <<< "$part")$4
    focus=$(type_in "$part" "$3" "$mark"); code=$?
    if [ $code != 0 ] && [ "$4" = 632r ] && [ "$focus" = "the Summary tab shows no editor" ]; then
      note "632 $mark: $focus while the summary is written"; continue
    fi
    if [ $code != 0 ]; then note "!! not valid: $1 ($part): $focus"; continue; fi
    if eval "$5"; then
      lock_marks="$lock_marks${lock_marks:+|}$mark"; note "632 $mark: $focus; the writing still runs after the typing"
      ./ui text "$(app)" | grep -q "$mark" && shown="$shown $mark"
    else
      note "!! not valid: $1 ($part): the writing ended before the typing ended"
    fi
    shot "locks-$mark"
  done
  [ -n "$lock_marks" ] || return 0
  [ -z "$shown" ] || note "632: the page shows the typed text:$shown"
  verdict "$1 ($lock_marks)" eval "[ -z '$shown' ] && no_marks \"$2\" '$lock_marks'"
}
# The transcript passes of a meeting that ended, written or not. The log moves to app.log.1 when it is full.
passes_of() { # <meeting folder>
  cat "$SUPPORT/logs/app.log.1" "$SUPPORT/logs/app.log" 2> /dev/null | grep -ciE "meeting transcript (finished|not written again) id=$(basename "$1")"
}
after_check() { # <row text> <meeting folder>
  if [ -n "$lock_marks" ]; then verdict "$1 ($lock_marks)" no_marks "$2" "$lock_marks"; else note "!! not valid: $1: no typing counts"; fi
}

mouse_locks() {
  local a b out end passes
  note "=== 632: no edit while a transcript or a summary is written"
  mkdir -p "$ROWS" "$DESK" "$WAIT"; : > "$ROWS/results.tsv"
  vtt k-locks kestrel
  import_row k-locks.vtt panel; a=$(folder_of k-locks.vtt)
  [ -d "$a" ] || { note "!! 632: k-locks.vtt made no meeting"; return 1; }
  page "$a" Summary
  ./ui press "$(app)" "Download*" 5 || note "the Download button is not there"
  wait_status "$a" 1500 || return 1

  # A summary is written: Regenerate, on the Summary tab.
  page "$a" Summary
  ./ui click "$(app)" "Regenerate Summary" 3 > /dev/null; sleep 1
  ./ui press "$(app)" "Automatic*" 3 > /dev/null || { note "!! 632: no Automatic in the Regenerate menu"; ./ui key 53; }
  ./ui press "$(app)" Replace 2 > /dev/null
  end=$(($(date +%s) + 10)); until [ "$(status_of "$a")" = summarizing ] || [ "$(date +%s)" -ge $end ]; do sleep 0.2; done
  note "632: after Regenerate the status is $(status_of "$a")"
  if [ "$(status_of "$a")" = summarizing ]; then
    lock_check "632: while the summary is written, typing changes neither the transcript nor the summary" "$a" "budget holds" 632r '[ "$(status_of "$a")" = summarizing ]'
  else
    note "!! not valid: 632 regenerate: the status did not become summarizing"; shot locks-no-summarizing
  fi
  wait_status "$a" 600
  after_check "632: after the summary, the typed text is not on the disk" "$a"

  # A transcript is written: Transcribe Again of an audio import. Transcribe Again needs the audio, which the app deletes
  # after the transcript unless the user keeps it. The call plays 40 times, so the new transcript takes minutes, not seconds.
  meeting_settings 's["audioRetention"] = "sevenDays"'
  python3 -I -c 'import wave
with wave.open("call.wav", "rb") as w: params, frames = w.getparams(), w.readframes(w.getnframes())
with wave.open("locks-call.wav", "wb") as out:
    out.setparams(params)
    for _ in range(40): out.writeframes(frames)' && mv locks-call.wav "$WAIT/"
  import_row locks-call.wav panel 1200; b=$(folder_of locks-call.wav)
  [ -d "$b" ] || { note "!! 632: locks-call.wav made no meeting"; return 1; }
  wait_status "$b" 1800
  page "$b" Transcript
  passes=$(passes_of "$b")
  ./ui click "$(app)" More 3 > /dev/null; sleep 1
  ./ui press "$(app)" "Transcribe Again…" 3 > /dev/null || { note "!! 632: no Transcribe Again…"; shot locks-no-again; ./ui key 53; return 1; }
  sleep 1; shot locks-again-question; ./ui press "$(app)" "Transcribe Again" 3 > /dev/null || note "!! 632: no Transcribe Again button"
  ./ui wait "$(app)" "Transcribing again…" 10 || { note "!! not valid: 632: no “Transcribing again…”"; shot locks-no-pass; return 1; }
  lock_check "632: while the transcript is written again, typing changes neither the transcript nor the summary" "$b" booking 632t '[ "$(passes_of "$b")" = "$passes" ]'
  end=$(($(date +%s) + 1200))
  while [ "$(passes_of "$b")" = "$passes" ] && [ "$(date +%s)" -lt $end ]; do sleep 3; done
  [ "$(passes_of "$b")" != "$passes" ] || { note "!! not valid: 632: the new transcript did not end in 20 min"; return 1; }
  wait_status "$b" 1800
  after_check "632: after the new transcript, the typed text is not on the disk" "$b"
}
