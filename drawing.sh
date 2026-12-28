# What macOS draws for the app while nothing changes on the page: the use of the processor by WindowServer and by the app, and the
# layers of the app that hold an animation. fresh.sh reads this file.

hundredths() { ps -o time= -p "$1" | awk -F'[:.]' '{ s = 0; for (i = 1; i < NF; i++) s = s * 60 + $i; print s * 100 + $NF }'; }
load() { # <what the user sees>
  local server a was_server was_app seconds=6
  server=$(pgrep -x WindowServer); a=$(app); was_server=$(hundredths "$server"); was_app=$(hundredths "$a"); sleep $seconds
  note "LOAD $1: WindowServer $((($(hundredths "$server") - was_server) / seconds))%, Suniye $((($(hundredths "$a") - was_app) / seconds))%"
}
layers() { # <name>
  local code from; code=$(tr '\n' ' ' < layers.m); from=$(date +%s)
  sudo lldb --batch -p "$(app)" -o "expression -l objc -O -- $code" -o detach > "$OUT/layers-$1.txt" 2>&1
  note "LAYERS $1, $(($(date +%s) - from)) s: $(grep -c '^LAYER' "$OUT/layers-$1.txt") with an animation; $(grep -m2 -iE 'error|layers in all' "$OUT/layers-$1.txt" | cut -c1-200 | tr '\n' ' ')"
}
tab() { # <tab> <state>
  ./ui press "$(app)" "$1" 3 || note "!! no tab $1"; sleep 3; load "$2, $1"
}
summary_end() { # <seconds>: waits for the end of the summary of the last recording
  local from state; from=$(date +%s)
  while [ $(($(date +%s) - from)) -lt "$1" ]; do
    state=$(grep -oE '"status" *: *"[a-zA-Z]+"' "$MEETING/meeting.json"); case $state in *done* | *summaryFailed*) break ;; esac
    sleep 2
  done
  note "the summary: $state after $(($(date +%s) - from)) s"
}

# The debugger may read an app only when macOS allows it. Else the app gets a signature of this machine that allows it.
readable() {
  local from; from=$(date +%s)
  sudo lldb --batch -p "$(app)" -o "expression -- 1 + 1" -o detach > "$OUT/attach.txt" 2>&1
  note "$(csrutil status); the debugger: $(grep -m1 -E '= 2|error' "$OUT/attach.txt"), $(($(date +%s) - from)) s"
  grep -q '= 2' "$OUT/attach.txt" && return 0
  quit_app
  /usr/libexec/PlistBuddy -c "Add :com.apple.security.get-task-allow bool true" -c "Add :com.apple.security.device.audio-input bool true" \
    -c "Add :com.apple.security.cs.disable-library-validation bool true" debug.plist > /dev/null
  codesign --force --deep --sign - --entitlements debug.plist /Applications/Suniye.app 2>&1 | tail -1
  start_app
  sudo lldb --batch -p "$(app)" -o "expression -- 1 + 1" -o detach > "$OUT/attach-2.txt" 2>&1
  note "with a signature of this machine: $(grep -m1 -E '= 2|error' "$OUT/attach-2.txt")"
}

drawing() {
  note "=== drawing. Scroll bars: $(defaults read -g AppleShowScrollBars 2>&1 | tail -1)"
  readable; to_list; load "the empty list"

  note "--- a finished transcript, no model, no answer"
  call one "by hand" 1 Allow 8 0
  load "no model, no answer, Transcript"; layers one-transcript; load "no model, no answer, Transcript, after the debugger"
  tab Notes "no model, no answer"; tab Summary "no model, no answer"

  note "--- the model"
  ./ui press "$(app)" "Download*" 5 || note "!! no Download button"
  sleep 5; load "the download, Summary"
  summary_end 900; sleep 2; shot drawing-summary; load "the summary is done, no answer, Summary"
  tab Transcript "the summary is done, no answer"

  note "--- a finished transcript with an answer"
  ask drawing-answer "Ask about this meeting" "What did we decide?"
  load "an answer, Transcript"; layers answer-transcript; load "an answer, Transcript, after the debugger"
  tab Summary "an answer"; tab Transcript "an answer, again"
  ./ui press "$(app)" Close 3 || note "!! no Close button"; sleep 3; shot drawing-closed; load "the answer is closed, Transcript"

  note "--- a recording with a question in it"
  call two "by hand" 1 none 0 0 "70:ask"
  load "the summary is written, live answer, Transcript"; layers two-writing; load "the summary is written, live answer, Transcript, after the debugger"
  summary_end 300; sleep 2; shot drawing-two; load "after the summary, live answer, Transcript"; layers two-after
  tab Summary "after the summary, live answer"; tab Notes "after the summary, live answer"; tab Transcript "after the summary, live answer, again"
  layers two-again
  ./ui press "$(app)" Close 3 || note "!! no Close button"; sleep 3; load "after the summary, the answer is closed, Transcript"
  to_list; sleep 2; load "the list"

  note "--- a new start"
  quit_app; start_app; to_list; open_meeting "$MEETING"; tab Transcript "a new start, no answer"
  ask drawing-again "Ask about this meeting" "tldr"; load "a new start, an answer, Transcript"
  quit_app; start_app; to_list; open_meeting "$MEETING"; tab Transcript "a new start, the saved answer"; layers new-start
}
