#!/bin/bash
# How long do the pages of Meetings block the window when a user has many meetings? On a GitHub machine: no model, no sound, no recording.
# Usage: pages/run.sh <app folder of the driver> <count of meetings>      Result: pages/out/<app folder>-<count>/result.txt
set -u
D=$(cd "$(dirname "$0")/.." && pwd)
A=$1; N=$2
export E2E_APP_DIR=$D/driver/$A
LANE=t6; EVIDENCE=$D/pages/out/$A-$N
mkdir -p "$EVIDENCE"
. "$D/library/lib.sh"
rm -f "$EVIDENCE/steps.txt" "$EVIDENCE/stalls.txt"
"$E" setup $LANE > "$EVIDENCE/setup.txt" 2>&1 || { echo "setup failed"; exit 1; }
"$E" prove $LANE > "$EVIDENCE/proof.txt" 2>&1 || { echo "proof failed"; exit 1; }
python3 -I "$D/pages/data.py" "$("$E" home $LANE)" "$N" | tee "$EVIDENCE/data.txt" || exit 1
now() { python3 -I -c 'import time; print(f"{time.time():.3f}")'; }
step() { # <name> <text that must show> <command...>
  local name=$1 want=$2 from to ok=shown; shift 2
  from=$(now); "$@" > /dev/null 2>&1
  "$D/driver/axdrv" wait "$P" --text "$want" --wait 60 > /dev/null 2>&1 || ok="NOT SHOWN"
  to=$(now); sleep 2
  echo "$name|$from|$to|$(now)|$ok" >> "$EVIDENCE/steps.txt"
}
open_row() { ax press --role AXButton --text "$1" --nth 0; }
tab() { ax press --role AXRadioButton --exact "$1"; }
to_trash() { context_menu "$1" && ax press --role AXMenuItem --exact "Move to Trash"; }
from=$(now); start_lane || exit 1
P=$("$E" pid $LANE)
"$D/pages/stalls" "$P" 50 > "$EVIDENCE/stalls.txt" & S=$!
trap 'kill $S 2>/dev/null; "$E" hide $LANE > /dev/null 2>&1; "$E" stop $LANE > /dev/null' EXIT
"$E" show $LANE > /dev/null || exit 1
step "Launch and the list" "Search meetings" show_meetings_page
step "Open action items" "Search action items" choose_scope "Open action items"
step "All meetings" "Search meetings" choose_scope "All meetings"
step "All People" "Companies" choose_scope "All People…"
step "A person with a third of the meetings" "Ask about Priya Shah" open_row "Priya Shah"
step "Back to the list" "Search meetings" to_meetings_list
step "All People again" "Companies" choose_scope "All People…"
step "Companies" "Northwind" tab "Companies"
step "A company" "Ask about Northwind" open_row "Northwind"
step "Back to the list" "Search meetings" to_meetings_list
step "A folder with half of the meetings" "Search Product" choose_scope "Product"
step "A search in the folder" "budget" ax set --text "Search Product" budget
step "All meetings" "Search meetings" choose_scope "All meetings"
step "The Trash" "Empty Trash" choose_scope "Trash"
step "All meetings" "Search meetings" choose_scope "All meetings"
step "A meeting" "Ask about this meeting" open_row ", Weekly sync 2, "
step "Its transcript" "Ask about this meeting" tab "Transcript"
step "Its summary" "Ask about this meeting" tab "Summary"
step "Back to the list" "Search meetings" to_meetings_list
step "Move a meeting to the Trash" "Undo" to_trash ", Weekly sync 3, "
step "Meeting settings" "Keep transcripts" open_settings_pane meetings "Keep transcripts"
"$E" ax $LANE shot "$EVIDENCE/end.png" > /dev/null 2>&1
echo "memory $(ps -o rss= -p "$P" | awk '{printf "%d MB", $1 / 1024}')" | tee "$EVIDENCE/memory.txt"
python3 -I "$D/pages/table.py" "$EVIDENCE" | tee "$EVIDENCE/result.txt"
