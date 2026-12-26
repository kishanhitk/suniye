# Shared helpers of the library drivers. Source it; bash 3.2.
E="${E:-$D/driver/e2e.sh}"
LANE="${LANE:-m1a}"
EVIDENCE="${EVIDENCE:-$D/library-evidence}"
mkdir -p "$EVIDENCE"

# PAUSE=0 skips the waits for the page (the dry run only).
pause() { sleep "${PAUSE:-$1}"; }
# want <row>: true when ONLY is unset or names the row (ONLY="T7" runs T7 alone).
want() { [ -z "${ONLY:-}" ] || case " $ONLY " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
RESULTS="${RESULTS:-$EVIDENCE/results-$(date +%Y%m%d-%H%M%S).txt}"
STEPS="${RESULTS%.txt}-steps.log"

# row <id> <pass|fail|not run> <what was seen>
row() {
  local id="$1" status="$2"; shift 2
  printf '%s %s: %s\n' "$id" "$status" "$*" | tee -a "$RESULTS"
}

MEETINGS_DIR="$("$E" home "$LANE")/Library/Application Support/Suniye/meetings"

# Shell code that puts the lane back after the app stops at exit: a driver sets it before a change
# that an early stop (the user came back) must not leave behind, and clears it after it undid the change.
RESTORE=""

# Waits until the user has been away for 125 s, takes the turn, starts the lane, and stops it at exit.
start_lane() {
  until [ "$("$E" idle "$LANE")" -ge 125 ]; do pause 10; done
  E2E_WAIT_TURN=1 "$E" start "$LANE" >/dev/null || return 1
  trap '"$E" hide "$LANE" >/dev/null 2>&1; "$E" stop "$LANE" >/dev/null; eval "$RESTORE"' EXIT
}

# set_pref_json <key> <field> <JSON value>: one field of a JSON settings blob in the lane's
# preferences (dev.suniye.general.settings, dev.suniye.meeting.settings). Only while the app is stopped.
set_pref_json() {
  local stamp before after
  stamp=$(date +%H%M%S)
  before="$EVIDENCE/prefs-before-$stamp.plist" after="$EVIDENCE/prefs-after.plist"
  "$E" defaults "$LANE" export - > "$before" || return 1
  /usr/bin/python3 -I -c 'import json, plistlib, sys
prefs = plistlib.load(open(sys.argv[1], "rb"))
settings = json.loads(prefs[sys.argv[3]]) if sys.argv[3] in prefs else {}
settings[sys.argv[4]] = json.loads(sys.argv[5])
prefs[sys.argv[3]] = json.dumps(settings).encode()
plistlib.dump(prefs, open(sys.argv[2], "wb"))' "$before" "$after" "$1" "$2" "$3" && "$E" defaults "$LANE" import "$after"
}

# Stops the script when the user used the Mac in the last 125 s; the rows after this point are not run.
need_idle() {
  local idle; idle=$("$E" idle "$LANE")
  if [ "${idle:-0}" -lt 125 ]; then
    printf 'stopped: the user used the Mac %ss ago; the rows after this point are not run\n' "$idle" | tee -a "$RESULTS"
    exit 3
  fi
}

slug() { printf '%s' "$1" | /usr/bin/python3 -I -c 'import sys,re; print(re.sub(r"[^A-Za-z0-9]+","-",sys.stdin.read()).strip("-")[:40] or "q")'; }

# The visible text of the main window, saved as evidence; prints the file path.
snapshot() {
  local file="$EVIDENCE/$1.txt"
  "$E" text "$LANE" > "$file" 2>&1
  printf '%s' "$file"
}

# The page text without the field lines, which echo the typed query.
has() { grep -v '^ *\[field ' "$1" | grep -qF -- "$2"; }

# The list of the Meetings section: the sidebar button (by its ID), then "Back to …" until no page is
# left open (the sidebar button keeps an open meeting or person page). Settings hides the sidebar
# behind its own "Back to …" button.
# exists <axdrv query>: true when the query matches an element (axdrv find exits 0 either way).
exists() { [ -n "$("$E" ax "$LANE" find "$@" 2>/dev/null)" ]; }

# press_alert <button>: an alert button reports an AXPress error but acts, so the check is that the
# button is gone afterwards.
press_alert() {
  ax press --role AXButton --exact "$1"
  pause 1
  ! exists --role AXButton --exact "$1"
}

to_meetings_list() {
  if ! exists --text "main-window-section-meetings"; then
    ax press --role AXButton --text "Back to " --nth 0; pause 1
  fi
  ax press --text "main-window-section-meetings" || return 1
  pause 1
  local i
  for i in 1 2 3; do
    exists --role AXButton --text "Back to " || break
    ax press --role AXButton --text "Back to " --nth 0; pause 1
  done
  [ -n "$(scope_label)" ]
}

show_meetings_page() {
  need_idle
  "$E" show "$LANE" >/dev/null || return 1
  to_meetings_list
}

# One accessibility step; its output goes to the step log of the run.
ax() { need_idle; "$E" ax "$LANE" "$@" >>"$STEPS" 2>&1; }
ax_get() { "$E" ax "$LANE" get "$@" 2>&1; }

# The scope menu left of the search field: "<role>|<text>". It is the menu button with a title and no
# help text (the ··· buttons have help: "More", "Folder"); on macOS 15 it is a pop-up button with a value.
scope_menu() {
  { "$E" ax "$LANE" find --role AXMenuButton; "$E" ax "$LANE" find --role AXPopUpButton; } 2>/dev/null | /usr/bin/python3 -I -c 'import re,sys
for line in sys.stdin:
    t = re.search(r"(AXMenuButton|AXPopUpButton).*? (?:title|value)=\"(.+?)\"", line)
    if t and "help=" not in line:
        print(t.group(1) + "|" + t.group(2)); break'
}
scope_label() { scope_menu | cut -d "|" -f 2-; }

# A menu that AXPress opened closes with AXCancel on one of its items.
close_menu() { "$E" ax "$LANE" action AXCancel --role AXMenuItem --nth 0 >>"$STEPS" 2>&1; pause 1; }

# context_menu <row text> [nth]: opens a row's context menu. AXShowMenu on a SwiftUI row reports
# -25204 but opens the menu, so the check is that menu items exist afterwards.
context_menu() {
  need_idle
  "$E" ax "$LANE" action AXShowMenu --text "$1" --nth "${2:-0}" >>"$STEPS" 2>&1
  pause 0.5
  exists --role AXMenuItem
}

# open_settings_pane <pane id> <label of a control in that pane>: Settings, then the pane by its ID.
# A press can report -25204 (no reply in time) and still act, so only the control decides.
open_settings_pane() {
  ax press --text "main-window-section-settings"
  pause 1.5
  ax press --text "settings-pane-$1"
  ax wait --text "$2" --wait 5
}

SCOPE="All meetings"

# Picks a list scope from the menu left of the search field by its menu item:
# "All meetings", "Open action items", "Trash", "All People…" or a folder's name.
choose_scope() {
  SCOPE="$(scope_label)"
  [ "$SCOPE" = "$1" ] && return 0
  ax press --role "$(scope_menu | cut -d "|" -f 1)" --exact "$SCOPE" || return 1
  pause 0.5
  ax press --role AXMenuItem --exact "$1" --wait 3 || return 1
  pause 1
  # The People page has no scope menu; its People and Companies segments show that it opened.
  if [ "$1" = "All People…" ]; then
    SCOPE="People"
    exists --role AXRadioButton --exact "Companies"
    return
  fi
  SCOPE="$(scope_label)"
  [ "$SCOPE" = "$1" ]
}

# Types a query into the search field whose placeholder is $1; prints the snapshot path.
page_search() {
  local placeholder="$1" query="$2"
  ax set --text "$placeholder" "$query" || return 1
  pause 2
  snapshot "page-$(slug "$placeholder")-$(slug "$query")"
}

clear_search() {
  ax set --text "$1" ""
  pause 1
}

# `suniye meetings search` as JSON; prints "<id> <line>" for each match.
cli_search() {
  "$E" cli "$LANE" meetings search "$1" --json | tee "$EVIDENCE/cli-search-$(slug "$1").json" \
    | /usr/bin/python3 -I -c 'import json,sys
d=json.load(sys.stdin)
if "error" in d: print("error", d["error"]["code"]); sys.exit(0)
for m in d["matches"]: print(m["id"], m["line"])'
}
