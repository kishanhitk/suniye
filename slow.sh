# slow.sh: why the app answers slowly while it transcribes an imported file. fresh.sh reads this file.
# It pings the app before and during the decode, on the Meetings page (the import card changes) and on the
# Settings page (no card), and samples the app 3 times with the stacks of all its threads.

pings() { # <label> <count>: one ping of the app and one of the Finder (a control) every 2 s into slow/pings.csv
  local i a f
  for i in $(seq "$2"); do
    a=$(./ui ping "$(app)"); f=$(./ui ping "$(pgrep -x Finder | head -1)")
    echo "$(($(date +%s) - from)),$1,$(echo "$a" | grep -oE '[0-9]+ ms' | grep -oE '[0-9]+'),$(echo "$a" | grep -q '^answers' && echo yes || echo no),$(echo "$f" | grep -oE '[0-9]+ ms' | grep -oE '[0-9]+'),$(sysctl -n vm.loadavg | awk '{print $2}')" >> "$OUT/slow/pings.csv"
    sleep 2
  done
}
stacks() { # <name>: a sample of 3 s, the CPU of each thread, and the load
  sudo sample "$(app)" 3 -file "$OUT/slow/sample-$1.txt" > /dev/null 2>&1
  ps -M -p "$(app)" > "$OUT/slow/threads-$1.txt" 2>&1
  note "sample $1 at $(($(date +%s) - from)) s: load $(sysctl -n vm.loadavg), app CPU $(ps -o %cpu= -p "$(app)")%"
}
settings() { ./ui press "$(app)" main-window-section-settings 5; sleep 1; }

slow() {
  local end
  note "=== slow: $(sysctl -n hw.ncpu) cores ($(sysctl -n hw.perflevel0.logicalcpu 2>/dev/null || echo ?) performance), $(sysctl -n hw.memsize | awk '{print $1 / 1073741824}') GB, $(sysctl -n machdep.cpu.brand_string)"
  mkdir -p "$OUT/slow" "$DESK"; echo "seconds,page,app ms,app answers,Finder ms,load" > "$OUT/slow/pings.csv"
  # About 43 minutes of the committee call: the decode takes about 220 s on macos-26.
  # call.py uses part.wav for each line, so the slice has another name.
  head -200 hour.txt > slice.txt; python3 call.py slice > /dev/null || { note "!! no slice.wav"; return 1; }
  afconvert -f m4af -d aac slice.wav "$DESK/slice.m4a"
  quit_app; start_app; to_list; sleep 5
  from=$(date +%s); pings idle-meetings 10; settings; pings idle-settings 10
  before=$(meetings); import_file slice.m4a || return 1; from=$(date +%s)
  until ./ui text "$(app)" | grep -q 'Transcribing slice'; do
    [ $(($(date +%s) - from)) -lt 60 ] || { note "!! no transcribing card in 60 s"; return 1; }
    sleep 1
  done
  note "the decode shows $(($(date +%s) - from)) s after the import panel closed"; shot slow-card
  stacks meetings-1; pings decode-meetings 8
  settings; shot slow-settings; stacks settings; pings decode-settings 8
  to_list; stacks meetings-2; pings decode-meetings 8
  [ -z "$(new_meeting)" ] || note "!! the decode ended before the last sample"
  end=$(($(date +%s) + 600))
  while [ -z "$(new_meeting)" ] && [ "$(date +%s)" -lt $end ]; do pings decode-meetings 1; done
  [ -n "$(new_meeting)" ] || { note "!! no meeting in 600 s"; return 1; }
  note "the meeting shows $(($(date +%s) - from)) s after the import panel closed"
  pings after-meetings 5
  # The median of the app and of the Finder for each page and phase. A ping with no answer keeps its time (2 s or more).
  python3 -I -c 'import csv, sys
rows = list(csv.DictReader(open(sys.argv[1])))
def med(v): v = sorted(v); return v[len(v) // 2] if v else "-"
for page in dict.fromkeys(r["page"] for r in rows):
    got = [r for r in rows if r["page"] == page]
    app = [int(r["app ms"]) for r in got if r["app ms"]]
    finder = [int(r["Finder ms"]) for r in got if r["Finder ms"]]
    print("%s: %d pings, app median %s ms, max %s ms, %d with no answer; Finder median %s ms" % (page, len(got), med(app), max(app) if app else "-", sum(r["app answers"] != "yes" for r in got), med(finder)))' "$OUT/slow/pings.csv" | while IFS= read -r line; do note "$line"; done
}
