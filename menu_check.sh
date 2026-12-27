#!/bin/bash
# menu_check.sh [variant ...]: runs each variant of menutest 3 times. Each time Calendar is in front and a real click
# goes to More. The result of a click comes from the app's menu tracking events: never (no tracking), closes (the
# tracking ended within 2.7 s with no answer), stays. The on-screen windows are sampled as a cross-check, with no
# accessibility read.
set -u
OUT=out; mkdir -p "$OUT"; N=0
note() { echo "$(date +%H:%M:%S)  $*" | tee -a "$OUT/log.txt"; }
front() { lsappinfo info -only name "$(lsappinfo front)" | head -1 | sed 's/.*="//; s/"$//'; }
ms() { perl -MTime::HiRes=time -e 'printf "%.0f", time * 1000'; }
SAMPLES=
samples() { # for 3 s: the ms when a menu window (layer 101) of menutest is on the screen
  local start now; SAMPLES=; start=$(ms)
  while now=$(ms); [ $((now - start)) -lt 3000 ]; do
    ./ui windows | grep -q '^menutest, layer 101,' && SAMPLES="$SAMPLES $((now - start))"
    sleep 0.15
  done
}
state() { # <app log> <click ms>: never, closes after N ms, or stays
  awk -v t="$2" '$1 >= t && /menu began tracking/ && !b { b = $1 } $1 >= t && /menu ended tracking/ && b && !e { e = $1 }
    END { if (!b) print "never"; else if (e && e - t < 2700) print "closes after " e - t " ms"; else print "stays" }' "$1"
}
click() { # <pid> <name>: a real click on More; prints the ms of the click
  local t; t=$(ms); echo "click at $t" >> "$OUT/$2.click.txt"
  ./ui click "$1" More 3 >> "$OUT/$2.click.txt" 2>&1; echo "$t"
}
one() { # <variant> <try>
  local pid t first second=- name="$1-$2"
  open -a Calendar; sleep 2
  ./menutest "$1" > "$OUT/$name.app.txt" 2>&1 & pid=$!
  sleep 2; open -a Calendar; sleep 2
  note "$name: front before the click: $(front)"
  t=$(click $pid "$name"); samples; first=$(state "$OUT/$name.app.txt" "$t")
  N=$((N + 1)); screencapture -x "$OUT/$(printf '%02d' $N)-$name-first.png"
  note "$name: first click: $first; windows at ms:${SAMPLES:- none}; front after: $(front)"
  if [ "$first" != stays ]; then
    t=$(click $pid "$name"); samples; second=$(state "$OUT/$name.app.txt" "$t")
    note "$name: second click: $second; windows at ms:${SAMPLES:- none}; front after: $(front)"
  fi
  RESULT="$RESULT
$1	$2	$first	$second"
  kill $pid 2>/dev/null; wait $pid 2>/dev/null
  sed "s/^/$name app: /" "$OUT/$name.app.txt" >> "$OUT/log.txt"
}
RESULT=
note "=== menu check on $(sw_vers -productVersion)"
for variant in "${@:-swiftui popup nsmenu activating regular key}"; do
  for v in $variant; do for t in 1 2 3; do one "$v" "$t"; done; done
done
note "=== variant, try, first click, second click:$RESULT"
echo "$RESULT" > "$OUT/result.tsv"
