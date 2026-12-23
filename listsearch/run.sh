#!/bin/bash
# How long does a search of the meeting list block the window? On a GitHub machine: no model, no sound, no recording.
# Usage: run.sh <app folder of the driver> <count of meetings> <limit in seconds for each text>      Result: out/<app folder>-<count>.txt
set -u
D=$(cd "$(dirname "$0")/.." && pwd)
A=$1; N=$2; LIMIT=$3; L=t6; E=$D/driver/e2e.sh; AX=$D/driver/axdrv; O=$D/listsearch/out; R=$O/$A-$N.txt
export E2E_APP_DIR=$D/driver/$A
mkdir -p "$O"
"$E" setup $L > "$O/setup.txt" 2>&1 || { echo "setup failed"; exit 1; }
"$E" prove $L > "$O/proof-$A.txt" 2>&1 || { echo "proof failed"; exit 1; }
{ echo "$A $(cat "$E2E_APP_DIR/commit.txt" 2>/dev/null | head -1)"; python3 -I "$D/listsearch/data.py" "$("$E" home $L)" "$N"; } | tee "$R" || exit 1
E2E_WAIT_TURN=1 "$E" start $L > /dev/null || exit 1
trap '"$E" hide $L > /dev/null 2>&1; "$E" stop $L > /dev/null' EXIT
"$E" show $L > /dev/null || exit 1
P=$("$E" pid $L)
"$E" ax $L press --exact "Meetings" > /dev/null 2>&1
"$AX" wait "$P" --role AXTextField --text "Search meetings" --wait 60 > /dev/null || { echo "no list" | tee -a "$R"; exit 1; }
# The search index of a first launch works in the background: measure when the app is quiet.
quiet=0
for _ in $(seq 120); do
  if [ "$(ps -o %cpu= -p "$P" | awk '{print ($1 < 4)}')" = 1 ]; then quiet=$((quiet + 1)); else quiet=0; fi
  [ $quiet -ge 4 ] && break
  sleep 0.5
done
# The first text reads every meeting, as a pasted word does. Then the letters one by one.
"$D/listsearch/block" "$P" "$LIMIT" budget "" b bu bud budg budge budget "" "फ़ाइनल" "" zebra 2>&1 | tee -a "$R"
"$E" ax $L shot "$O/$A-$N.png" > /dev/null 2>&1
"$E" text $L 2>/dev/null | grep -i -E "[0-9]+ meetings?$|No Matches" | head -3 | tee -a "$R"
echo "memory $(ps -o rss= -p "$P" | awk '{printf "%d MB", $1 / 1024}')" | tee -a "$R"
