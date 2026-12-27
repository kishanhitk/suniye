# ask_calls.sh: matrix-ask rows 527 and 528, an Ask during the end of a call, with the fake Zoom and the real model.
# fresh.sh reads this file after calendar_rows.sh. Every sound goes from the output to the microphone (BlackHole), so a
# line that `say` speaks after the call is a line of "You".

answer_text() { # <meeting folder>: the sentences of its last answer, or nothing
  [ -f "$1/answer.json" ] && python3 -I -c 'import json, sys; a = json.load(open(sys.argv[1])); print(" ".join(s["text"] for s in a["answer"]["sentences"]))' "$1/answer.json" 2>/dev/null
}
has_line() { grep -qi "$2" "$1/segments.jsonl" 2>/dev/null; } # <meeting folder> <words>
# A call of the fake Zoom that Record Automatically records; MEETING is its meeting.
auto_call() { # <name> [seconds that the call stays silent before it ends]
  local before; before=$(meetings)
  if [ -n "${2:-}" ]; then HOLD_SECONDS=$2 ./us.zoom.xos "$CAL/ship.wav" > /dev/null 2>&1 & else ./us.zoom.xos "$CAL/ship.wav" > /dev/null 2>&1 & fi
  ZOOM=$!; CALL_FROM=$(date +%s)
  question 8 && allow Allow OK
  local _; for _ in $(seq 30); do MEETING=$(comm -13 <(echo "$before") <(meetings) | tail -1); [ -n "$MEETING" ] && break; sleep 1; done
  [ -n "$MEETING" ] || { note "!! $1: no recording started"; shot "$1-no-recording"; return 1; }
  MEETING=$SUPPORT/meetings/$MEETING; note "$1: the recording $(basename "$MEETING") started $(($(date +%s) - CALL_FROM)) s after the call"
  ./ui menu "$(app)" "Open Meeting Notes" > /dev/null; sleep 1; ./ui press "$(app)" Transcript 3 > /dev/null
}
wait_live() { # <words> <seconds>: until the live transcript shows them
  local end=$(($(date +%s) + $2))
  while [ "$(date +%s)" -lt $end ]; do ./ui has "$(app)" "$1" 0 && return 0; sleep 1; done
  return 1
}
ask_now() { # <question>: types it into the Ask field of the open page
  ./ui click "$(app)" "Ask about this meeting*" 5 > /dev/null || note "!! no Ask field"; sleep 0.5
  ./ui type "$1"; ./ui key 36; ASKED=$(date +%s); note "asked \"$1\""
}
# The answer file: a "does not say" answer has no sentences, so the file shows that the Ask ended.
wait_answer() { # <meeting folder> <seconds>
  local end=$(($(date +%s) + $2))
  while [ "$(date +%s)" -lt $end ]; do [ -f "$1/answer.json" ] && return 0; sleep 1; done
  return 1
}
reading_gone() { # <seconds>
  local end=$(($(date +%s) + $1))
  while [ "$(date +%s)" -lt $end ]; do ./ui has "$(app)" "Reading " 0 || return 0; sleep 1; done
  return 1
}
until_epoch() { local w=$(($1 - $(date +%s))); [ $w -gt 0 ] && sleep $w; return 0; } # <epoch>
at_call() { local w=$((CALL_FROM + $1 - $(date +%s))); [ $w -gt 0 ] && sleep $w; return 0; } # <seconds after the call start>
wait_stop() { # <meeting folder> <seconds>: until the recording stops by itself
  local end=$(($(date +%s) + $2))
  while [ "$(date +%s)" -lt $end ]; do case $(status_of "$1") in recording | paused) sleep 1 ;; *) return 0 ;; esac; done
  return 1
}

ask_calls() {
  local texts m seen first held working
  note "=== ask: the countdown after a call, a call that goes silent"
  mkdir -p "$CAL" "$ROWS" "$WAIT" "$DESK"; [ -f "$ROWS/results.tsv" ] || : > "$ROWS/results.tsv"
  if [ -z "${BASE:-}" ] || [ ! -d "$BASE" ]; then
    vtt c-base basalt; import_row c-base.vtt panel; BASE=$(folder_of c-base.vtt)
    [ -d "$BASE" ] || { note "!! FAIL: c-base.vtt made no meeting"; return 1; }
    page "$BASE" Summary; ./ui press "$(app)" "Download*" 5 > /dev/null || note "the Download button is not there"
    wait_status "$BASE" 1500 || return 1
  fi
  # Silence before the line, because the recording starts about 3 s after the call; silence after it, because a line
  # stays only when its chunk (6 s or more) ends by the cut, and a silent end cuts up to 5 s before the sound stops.
  # The silence goes in by sample: some voices of `say` drop [[slnc]].
  say -o "$CAL/line.wav" --file-format=WAVE --data-format=LEI16@22050 "We ship the Android release on Thursday. Priya owns the store listing, and the beta closes on Monday."
  python3 -I -c 'import sys, wave
src = wave.open(sys.argv[1]); p = src.getparams(); frames = src.readframes(p.nframes); src.close()
pad = lambda s: b"\0" * (int(s * p.framerate) * p.sampwidth * p.nchannels)
out = wave.open(sys.argv[2], "wb"); out.setparams(p); out.writeframes(pad(4) + frames + pad(14)); out.close()' "$CAL/line.wav" "$CAL/ship.wav"
  SHIP=$(afinfo "$CAL/ship.wav" | awk '/estimated duration/ {printf "%d", $3}'); note "ship.wav: $SHIP s"
  [ "${SHIP:-0}" -ge 21 ] || { note "!! FAIL: ship.wav has no line or no silence around it"; return 1; }
  meeting_settings 's["callStartAction"] = "recordAutomatically"'
  open /Applications/Suniye.app; sleep 1; to_list

  # Row 527: the call app leaves; during the 30 s countdown, "You" says a line, and an Ask asks about it.
  auto_call ask527 || return 1
  wait $ZOOM 2>/dev/null; note "527: the call ended $(($(date +%s) - CALL_FROM)) s after its start"
  ./ui wait "$(app)" "Recording stops in" 15 && shot ask527-countdown || { note "!! no countdown after the call"; shot ask527-no-countdown; }
  say "I fix the build after the call."
  seen=no; wait_live "fix the build" 12 && seen=yes; note "527: the live transcript shows the line after the call: $seen"
  ask_now "What do I fix after the call?"
  m=$MEETING; wait_answer "$m" 120; texts=$(./ui text "$(app)"); shot ask527-answer; cp "$m/answer.json" "$CAL/answer-527.json" 2>/dev/null
  note "527: the answer $(($(date +%s) - ASKED)) s after the question: $(answer_text "$m"); $(tr -d '\n' < "$m/answer.json" 2>/dev/null | cut -c1-300)"
  wait_stop "$m" 60; ENDED527=$(date +%s); sleep 5
  verdict "527: during the countdown, the Ask does not read the line after the call's end" eval '[ $seen = yes ] && [ -f "$CAL/answer-527.json" ] && ! grep -qi build "$CAL/answer-527.json"'
  verdict "527: the stop keeps no line after the call's end" eval '[ -s "$m/segments.jsonl" ] && has_line "$m" Android && ! has_line "$m" "fix the build"'

  # A call within 2 min of the stop continues the meeting that stopped.
  until_epoch $((ENDED527 + 125))
  # Row 528: the call goes silent; "You" says a line in the silence; an Ask reads it; the stop cuts at the last sound.
  auto_call ask528 400 || return 1
  at_call $((SHIP + 2)); say "My bank code is in the top drawer."
  wait_live "bank code" 15 && note "528: the live transcript shows the line in the silence" || note "!! 528: the line in the silence does not show live"
  # The app ends a silent call only when the call app runs no output.
  local p; p=$(./procs)
  if ! grep -q 'us\.zoom\.xos .* input 1 output 0 ' <<< "$p"; then
    note "!! 528: not valid (kit): the fake call is not input 1 output 0 after its sound: $(tr '\n' '|' <<< "$p")"; shot ask528-kit
    kill $ZOOM 2>/dev/null; meeting_settings 's["callStartAction"] = "ask"'; return 1
  fi
  note "528: the call after its sound: $(tr '\n' '|' <<< "$p")"
  ask_now "Where is my bank code?"
  m=$MEETING; wait_answer "$m" 120; texts=$(./ui text "$(app)"); shot ask528-answer
  first=$(answer_text "$m"); note "528: the answer $(($(date +%s) - ASKED)) s after the question: $first"
  verdict "528: before the stop, the Ask answers from the line in the silence" eval 'grep -qi drawer <<< "$first"'
  ./ui wait "$(app)" "Recording stops in" 180 && shot ask528-countdown || { note "!! no countdown for the silent call"; shot ask528-no-countdown; }
  note "528: the countdown came $(($(date +%s) - CALL_FROM)) s after the call started"
  wait_stop "$m" 60; STOPPED528=$(date +%s); sleep 5; texts=$(./ui text "$(app)"); shot ask528-stopped
  verdict "528: the stop cuts the recording at the call's last sound" eval '[ -s "$m/segments.jsonl" ] && has_line "$m" Android && ! has_line "$m" "bank code"'
  verdict "528: the answer that read the cut line goes" eval 'grep -qi drawer <<< "$first" && [ ! -f "$m/answer.json" ] && ! grep -qi drawer <<< "$texts"'
  kill $ZOOM 2>/dev/null

  # Row 528, second part: an Ask that reads the line in the silence still works at the stop. A dictation holds the
  # model work through the stop. If the stop does not end the Ask, it answers after the dictation.
  until_epoch $((STOPPED528 + 125))
  auto_call ask528b 400 || return 1
  at_call $((SHIP + 2)); say "My bank code is in the top drawer."
  seen=no; wait_live "bank code" 15 && seen=yes; note "528: the live transcript shows the line in the silence: $seen"
  # The call detector does not read during a dictation, so the hold starts only after the countdown shows.
  m=$MEETING; at_call $((SHIP + 111)); ask_now "Where is my bank code?"
  ./ui wait "$(app)" "Recording stops in" 60 || note "!! no countdown for the silent call"
  working=no; ./ui has "$(app)" "Reading " 0 && working=yes; note "528: the Ask works when the countdown shows: $working"
  ./ui fn 45 > /dev/null & held=$!
  wait_stop "$m" 40; wait $held; reading_gone 120; sleep 3; texts=$(./ui text "$(app)"); shot ask528b-stopped
  note "528: after the stop and the dictation: answer file $([ -f "$m/answer.json" ] && echo yes || echo no); $(answer_text "$m")"
  verdict "528: an Ask that reads a cut line and works at the stop ends, and no answer shows" eval '[ $seen = yes ] && [ $working = yes ] && [ ! -f "$m/answer.json" ] && ! grep -qi drawer <<< "$texts"'
  kill $ZOOM 2>/dev/null
  meeting_settings 's["callStartAction"] = "ask"'
}

# The fake call against the Core Audio process list and the app's call card, in both modes of the fake call.
zoom_check() {
  local zoom
  note "=== the fake call: Core Audio and the call card"
  open /Applications/Suniye.app; sleep 1; to_list
  note "before the call: $(./procs | tr '\n' '|')"
  ./us.zoom.xos call.wav call.wav call.wav > zoom.out 2>&1 & zoom=$!
  sleep 4; note "the plain call after 4 s: $(./procs | tr '\n' '|'); it prints: $(tr '\n' '|' < zoom.out)"
  question 4 && { shot zoom-question; allow Allow OK; }
  ./ui wait "$(app)" "is using the microphone." 25 && note "the card of the plain call shows" || note "!! no card for the plain call"
  shot zoom-plain-card; note "the plain call after the wait: $(./procs | tr '\n' '|')"
  ./ui press "$(app)" "Not Now" 2 > /dev/null; kill $zoom 2>/dev/null; sleep 130
  say -o short.aiff "We ship the Android release on Thursday."
  HOLD_SECONDS=60 ./us.zoom.xos short.aiff > zoom.out 2>&1 & zoom=$!
  sleep 4; note "the held call after 4 s: $(./procs | tr '\n' '|'); it prints: $(tr '\n' '|' < zoom.out)"
  ./ui wait "$(app)" "is using the microphone." 25 && note "the card of the held call shows" || note "!! no card for the held call"
  shot zoom-held-card; ./ui press "$(app)" "Not Now" 2 > /dev/null
  local _; for _ in $(seq 30); do grep -q "the sound stopped" zoom.out && break; sleep 1; done
  sleep 10; note "the held call 10 s after its sound: $(./procs | tr '\n' '|'); it prints: $(tr '\n' '|' < zoom.out)"
  kill $zoom 2>/dev/null
}
