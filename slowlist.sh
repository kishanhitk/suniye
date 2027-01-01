# Why the model on this Mac is slow while the list of the meetings is open: for each state of the list, and of the page of a finished
# meeting for comparison, the use of the processor by macOS, the app and the other processes, and the speed of the model. One
# question runs with no reading of the page by this test, and one with it. Then the app runs with probe.dylib, for the layers that
# move. fresh.sh reads this file after drawing.sh, and the step "first" must run before it.

lines_in_log() { grep -cE "$1" "$SUPPORT/logs/app.log"; }
speed() { # <requests>: the speed of the newest requests of the model
  grep 'local gemma generation' "$SUPPORT/logs/app.log" | tail -"$1" |
    sed -E 's/.*prompt_tokens=([0-9]+).*predicted_tokens=([0-9]+) prefill_ms=([0-9]+) decode_ms=([0-9]+).*/\1 \2 \3 \4/' |
    awk '{ printf "reads %.0f/s, writes %.2f/s (%d tokens); ", 1000 * $1 / ($3 + 1), 1000 * $2 / ($4 + 1), $2 }'
}
pages() { vm_stat | awk -F: '/Pageins|Pageouts|Swapins|Swapouts/ { gsub(/[ .]/, "", $2); printf "%s ", $2 }'; }
# The processes that use the processor and the memory, and what macOS reads from the disk and writes to it in 4 seconds: a model whose
# weights do not stay in the memory is read again for each word.
others() { # <what the user sees>
  local was now; was=$(pages); sleep 4; now=$(pages)
  note "TOP $1: $(top -l 2 -s 3 -n 8 -o cpu -stats command,cpu,mem | awk '/^COMMAND/ { n++; next } n == 2' | tr -s ' ' | tr '\n' ';')"
  note "MEMORY $1: $(top -l 1 -n 8 -o mem -stats command,mem | awk '/^COMMAND/ { n++; next } n == 1' | tr -s ' ' | tr '\n' ';') free $(sysctl -n kern.memorystatus_level)%, pressure $(sysctl -n kern.memorystatus_vm_pressure_level), swap$(sysctl -n vm.swapusage | cut -d' ' -f4-7); $(vm_stat | awk -F: '/File-backed|Anonymous|wired|occupied/ { gsub(/[ .]/, "", $2); printf "%s %d MB, ", $1, $2 * 16384 / 1048576 }')"
  note "PAGES $1, MB each second: $(echo "$was $now" | awk '{ printf "in %d, out %d, swap in %d, swap out %d", ($5 - $1) / 256, ($6 - $2) / 256, ($7 - $3) / 256, ($8 - $4) / 256 }')"
}
# A question whose end shows in the log of the app, so that nothing of this test reads the page while the model works.
quiet_ask() { # <name> <field> <question>
  local before ended from; before=$(lines_in_log 'local gemma generation'); ended=$(lines_in_log 'ask (answered|failed)')
  note "$(./ui click "$(app)" "$2" 5 | tail -1)"; sleep 1
  ./ui key 0 command; ./ui type "$3"; sleep 0.5; ./ui key 36; from=$(date +%s); sleep 8
  load "$1, the model works"; others "$1, the model works"; [ -z "$PROBED" ] || listing "$1-works"
  while [ "$(lines_in_log 'ask (answered|failed)')" -le "$ended" ] && [ $(($(date +%s) - from)) -lt 190 ]; do sleep 2; done
  note "ASK $1, \"$3\": $(($(date +%s) - from)) s; $(speed $(($(lines_in_log 'local gemma generation') - before)))"; sleep 1; shot "$1"
}
# The same with the reading of the page each second, as the other steps do it.
read_ask() { # <name> <field> <question>
  local before; before=$(lines_in_log 'local gemma generation')
  ask "$1" "$2" "$3"; note "ASK $1 with the reading: $(speed $(($(lines_in_log 'local gemma generation') - before)))"
}
model_ready() {
  local from state
  ./ui press "$(app)" Summary 3; ./ui press "$(app)" "Download*" 5 || { note "!! no Download button"; return 1; }
  from=$(date +%s)
  while [ $(($(date +%s) - from)) -lt 1800 ]; do
    state=$(grep -oE '"status" *: *"[a-zA-Z]+"' "$MEETING/meeting.json"); case $state in *done* | *summaryFailed*) break ;; esac
    sleep 10; ! ./ui has "$(app)" "Download failed" || ./ui press "$(app)" "Download*" 5
  done
  note "the summary: $state after $(($(date +%s) - from)) s; $(speed 2)"
}

slowlist() {
  local PROBED='' watcher before
  note "=== slowlist"
  model_ready || return 1
  ./watch-server.sh > /dev/null 2>&1 & watcher=$!
  note "--- the page of a finished meeting"
  load "the page, Summary"; others "the page, Summary"
  quiet_ask page "Ask about this meeting" "What did we decide?"
  load "the page with an answer"
  note "--- the list"
  ./ui press "$(app)" "Back to Meetings" 3; sleep 1; load "the list"; others "the list"; shot list
  ./ui click "$(app)" "Ask your meetings" 5 > /dev/null; load "a click into the Ask field of the list"
  quiet_ask list "Ask your meetings" "What did we decide about the price?"
  load "the list with an answer"; ./ui key 53; load "the list after Escape"
  read_ask list-read "Ask your meetings" "What did we decide about the price?"
  note "--- the page again, in the same process"
  open_meeting "$MEETING"; quiet_ask page-again "Ask about this meeting" "What did we decide?"

  note "--- 40 meetings, a new start of the app"
  quit_app; note "$(python3 -I library.py library.json "$SUPPORT/meetings" 2>&1 | tail -1)"; start_app; to_list; sleep 3
  load "the list of 40 meetings"; others "the list of 40 meetings"
  quiet_ask many "Ask your meetings" "What did Vivek say was wrong with the water?"
  open -a Finder; load "Finder in front"; open /Applications/Suniye.app; load "the list in front again"

  note "--- the layers"
  signed_here; start_probed || { kill $watcher; return 1; }
  PROBED=1; to_list; sleep 2; load "the list, with the probe"; listing list
  ./ui click "$(app)" "Ask your meetings" 5 > /dev/null; load "a click into the Ask field, with the probe"; listing ask
  before=$(lines_in_log 'ask (answered|failed)')
  ./ui key 0 command; ./ui type "when is the Whitfield deposition?"; sleep 0.5; ./ui key 36; sleep 10
  load "the model works, with the probe"; listing works
  if [ $LOAD -ge 30 ]; then
    probe focus; load "the model works, no view has the focus"; listing works-no-focus
    note "$(probe strip all)"; load "the model works, no animation in any layer"
  fi
  while [ "$(lines_in_log 'ask (answered|failed)')" -le "$before" ] && [ $SECONDS -lt 3000 ]; do sleep 2; done
  note "ASK with the probe: $(speed 3)"; load "the answer, with the probe"; listing answered
  kill $watcher; grep -hE '"(top|ps)"' "$OUT/server/slots.jsonl" | tail -3 | cut -c1-300 | while IFS= read -r line; do note "  $line"; done
}
