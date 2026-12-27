# edit.sh: the Edit and Trash rows of the after-call matrix, in the running app. fresh.sh reads this file after imports.sh.
# edits_trash: text typed just before a quit, a tab change, leaving the page and Move to Trash (rows 639, 644), and the Trash
# (rows 643 to 650). edits_text: the Edit rows 628 to 638. Typed text saves 750 ms after the last key (MeetingTextSaves.pause), so each check acts within that time
# and then stops the app with kill -9: the text is on the disk only when the action itself saved it.

CLI=/Applications/Suniye.app/Contents/Helpers/suniye

vtt() { # <name> <word>: a transcript file of 3 speakers that holds the word; enough words for a summary
  cat > "$WAIT/$1.vtt" <<VTT
WEBVTT

00:00:01.000 --> 00:00:06.000
<v Priya>We meet about the $2 plan for the next quarter, and we start with the budget.

00:00:06.000 --> 00:00:11.000
<v Rohan>The $2 budget holds, and the release notes are ready for the store review on Thursday.

00:00:11.000 --> 00:00:16.000
<v Marta>Ship the $2 build on Friday, after the crash reports are clean for two days in a row.

00:00:16.000 --> 00:00:21.000
<v Priya>Rohan sends the $2 report to the team by Wednesday, and Marta checks the prices.
VTT
}

title_of() { python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1] + "/meeting.json"))["title"])' "$1"; }
trashed_at() { python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1] + "/meeting.json")).get("trashedAt", ""))' "$1" 2>/dev/null; }
has_text() { grep -qF "$2" "$1" 2>/dev/null; } # <file> <text>

# Sets trashedAt of a meeting in the Trash to this many seconds ago, while the app is quit.
set_status() { # <meeting folder> <status>, while the app is quit
  python3 -I -c 'import re, sys
p = sys.argv[1] + "/meeting.json"; text = open(p, encoding="utf-8").read()
new, n = re.subn(r"(\"status\" *: *\")[a-zA-Z]+\"", lambda m: m.group(1) + sys.argv[2] + "\"", text)
assert n == 1, "no status"
open(p, "w", encoding="utf-8").write(new)' "$1" "$2" && note "$(basename "$1"): status $(status_of "$1")"
}

set_trashed() { # <meeting folder> <seconds ago>
  python3 -I -c 'import re, sys, datetime
p = sys.argv[1] + "/meeting.json"; text = open(p, encoding="utf-8").read()
when = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(seconds=int(sys.argv[2]))
new, n = re.subn(r"\"trashedAt\":\"[^\"]*\"", "\"trashedAt\":\"" + when.strftime("%Y-%m-%dT%H:%M:%S.") + "%03dZ\"" % (when.microsecond // 1000), text)
assert n == 1, "no trashedAt"
open(p, "w", encoding="utf-8").write(new)' "$1" "$2" && note "$(basename "$1"): trashedAt $(trashed_at "$1")"
}

wait_status() { # <meeting folder> <seconds>: until the summary ends
  local end=$(($(date +%s) + $2))
  until case $(status_of "$1") in done | summaryFailed | noSpeech) true ;; *) false ;; esac; do
    [ "$(date +%s)" -lt $end ] && [ $SECONDS -lt $LIMIT ] || { note "!! no end of the summary of $(basename "$1") in $2 s: $(status_of "$1")"; return 1; }
    sleep 5
  done
}

# The app stops at once, as in a crash: only the text that is on the disk stays.
crash_restart() {
  local p; p=$(app); [ -n "$p" ] && kill -9 "$p"
  sleep 2; start_app
}
now_ms() { perl -MTime::HiRes=time -e 'printf "%d", time * 1000'; }
# ui typepress stops the app after its action (KILL_AFTER_MS, or KILL_WHEN_FILE with KILL_WHEN_TEXT). True only when the kill
# came less than 700 ms after the last key, before the save after the pause; for a file, only when the file held the text.
crash_after() { # <output of ui typepress>
  local gap; gap=$(sed -n 's/^killed \([0-9]*\) ms after the last key$/\1/p' <<< "$1")
  note "$(tr '\n' ' ' <<< "$1")"
  sleep 2; start_app
  [ -n "$gap" ] && [ "$gap" -lt 700 ] && ! grep -q 'does not hold' <<< "$1"
}
# Text typed just before ⌘Q. The check counts only when the app ended before the save pause; an app that runs on is shown in a
# picture and then stopped, and its app.log lines go to the log.
quit_check() { # <part> <text> <file>
  local out p; p=$(app)
  out=$(./ui typequit "$p" "$2"); note "⌘Q with typed $1: $(tr '\n' ' ' <<< "$out")"
  if grep -q '^still runs' <<< "$out" || grep -q 'holds the text: no' <<< "$out"; then
    shot "quit-stays-$1"; note "app.log at the ⌘Q: $(tail -8 "$SUPPORT/logs/app.log" | cut -c1-140 | tr '\n' '|')"; kill -9 "$p"
  fi
  start_app
  local took; took=$(sed -n 's/^ended \([0-9]*\) ms after the last key$/\1/p' <<< "$out")
  if ! grep -q 'holds the text: yes' <<< "$out"; then
    note "!! not valid: 639 ⌘Q with $1: the typed text was not in the editor before ⌘Q"
  elif [ -n "$took" ] && [ "$took" -lt 700 ]; then
    verdict "639: $1 typed just before ⌘Q is there after a new start (the app ended $took ms after the last key)" has_text "$3" "${2# }"
  else
    note "!! not valid: 639 ⌘Q with $1: the app did not end before the save pause ($out); text there: $(has_text "$3" "${2# }" && echo yes || echo no)"
  fi
}

timed_verdict() { # <row text> <output of ui typepress> <file> <text>
  if crash_after "$2"; then verdict "$1" has_text "$3" "$4"; else note "!! not valid: $1: the kill did not come before the save after the pause"; fi
}
# The caret at the end of the summary, or at the end of the title, as a click and a key put it there.
summary_end() { ./ui clickarea "$(app)" "## Overview" > /dev/null || note "!! no summary text"; ./ui key 125 command; note "summary caret: $(./ui focus "$(app)")"; }
title_end() { ./ui left "$(app)" "$(title_of "$1")" 3 > /dev/null || note "!! no title text"; ./ui key 124 command; note "title caret: $(./ui focus "$(app)")"; }
trashed_count() { local m; for m in $(meetings); do in_trash "$SUPPORT/meetings/$m" && echo x; done | wc -l | tr -d ' '; }

# The page of a meeting on a tab. The page can open on that tab already, so another tab comes first: the tab opens as a user
# opens it.
page() { # <meeting folder> <tab>
  to_list; open_meeting "$1"
  # A real click makes the app active: after a new start, keys go to the app only after one.
  ./ui left "$(app)" " · " 3 > /dev/null || note "!! no date line on the page"
  ./ui press "$(app)" "$([ "$2" = Transcript ] && echo Summary || echo Transcript)" 3 > /dev/null; sleep 0.5
  ./ui press "$(app)" "$2" 3 > /dev/null || note "!! no tab $2"; sleep 1
}
menu_trash() { ./ui click "$(app)" More 3 > /dev/null; sleep 1; ./ui press "$(app)" "Move to Trash" 3; }
in_trash() { [ -n "$(trashed_at "$1")" ]; }
to_trash_list() { to_list; scope "All meetings" Trash; }
from_trash_list() { scope Trash "All meetings"; }
# Restore in the context menu of its row in the Trash. Each row also has a Restore button, and the driver reads the
# window before the menu, so the menu item is the one after the row buttons.
restore() { # <meeting folder>
  local n; n=$(trashed_count)
  to_trash_list
  ./ui right "$(app)" "$(title_of "$1")" 3 > /dev/null && sleep 1 && ./ui press "$(app)" Restore 3 $((n + 1)) > /dev/null || { note "!! no Restore for $(basename "$1")"; ./ui key 53; }
  sleep 2; from_trash_list
}
cli_on() {
  ./ui press "$(app)" main-window-section-settings 5; sleep 1; ./ui press "$(app)" settings-pane-general 3; sleep 1
  ./ui press "$(app)" "Command line access*" 3 || { note "!! no Command line access switch"; shot cli-switch; }
  sleep 1; note "suniye status: $("$CLI" status 2>&1 | grep -i access | tr '\n' ' ')"
}

edits_trash() {
  local a b c d e f s out p end order answer t alert
  note "=== edit and Trash: saves, Move to Trash, the Trash"
  mkdir -p "$ROWS" "$DESK" "$WAIT"; : > "$ROWS/results.tsv"
  vtt e-quarry quarry; vtt e-lantern lantern; vtt e-harbor harbor; vtt e-cedar cedar; vtt e-maple maple
  printf 'WEBVTT\n\n00:00:01.000 --> 00:00:04.000\n<v Priya>Short call, see you.\n' > "$WAIT/e-short.vtt"

  # A meeting with a summary: the first summary downloads the local model.
  import_row e-quarry.vtt panel; a=$(folder_of e-quarry.vtt)
  [ -d "$a" ] || { note "!! FAIL: e-quarry.vtt made no meeting"; return 1; }
  page "$a" Summary
  ./ui press "$(app)" "Download*" 5 || note "the Download button is not there"
  wait_status "$a" 1500 || return 1
  import_row e-lantern.vtt panel; b=$(folder_of e-lantern.vtt)
  wait_status "$b" 600
  note "meetings: A $(title_of "$a") ($(status_of "$a")), B $(title_of "$b") ($(status_of "$b"))"
  [ "$(title_of "$a")" != "$(title_of "$b")" ] || { note "!! A and B have the same title"; return 1; }

  # Row 639 and row 633: the Notes tab puts the caret in the notes, so the keys go there with no click.
  page "$a" Notes
  ./ui type "Keys check"; sleep 0.3; out=$(./ui text "$(app)")
  verdict "633: the Notes tab took the keys with no click in the notes" eval 'grep -q "Keys check" <<< "$out"'
  page "$a" Notes
  quit_check notes "Quit note alpha" "$a/notes.txt"

  page "$a" Notes
  out=$(KILL_AFTER_MS=300 ./ui typepress "$(app)" Summary " tab note beta")
  timed_verdict "639: notes typed just before a tab change are on the disk 0.3 s after it" "$out" "$a/notes.txt" "tab note beta"

  page "$a" Notes
  out=$(KILL_AFTER_MS=300 ./ui typepress "$(app)" "Back to Meetings" " leave note gamma")
  timed_verdict "639: notes typed just before leaving the page are on the disk 0.3 s after it" "$out" "$a/notes.txt" "leave note gamma"

  page "$a" Summary
  summary_end
  quit_check summary " sumquit" "$a/summary.md"
  note "639: status of A at the ⌘Q: $(status_of "$a")"

  # A failed summary has no editor, so no typed summary can be lost there.
  quit_app; set_status "$a" summaryFailed; start_app; page "$a" Summary; out=$(./ui text "$(app)"); shot summary-failed-tab
  verdict "639: a failed summary shows no summary editor" eval 'grep -qF "Couldn’t write the summary" <<< "$out" && ! grep -q "^\[field ## Overview" <<< "$out"'
  quit_app; set_status "$a" done; start_app
  cp "$a/notes.txt" "$a/summary.md" "$ROWS/" 2>/dev/null

  # Row 639 and rows 643, 644, 650: Move to Trash saves the typed text first; the toast; Undo; trashedAt.
  page "$a" Notes
  out=$(KILL_WHEN_FILE="$a/meeting.json" KILL_WHEN_TEXT='"trashedAt"' ./ui typepress "$(app)" More " trash note delta" "Move to Trash")
  timed_verdict "644: Move to Trash saved the notes typed just before it (the kill when trashedAt shows)" "$out" "$a/notes.txt" "trash note delta"
  restore "$a"; page "$a" Notes; menu_trash > /dev/null; sleep 1
  out=$(./ui text "$(app)"); shot trash-toast
  verdict "643: the toast says “Moved to Trash” with Undo" eval 'grep -q "Moved to Trash" <<< "$out" && grep -q "Undo" <<< "$out"'
  verdict "650: meeting.json has trashedAt ($(trashed_at "$a"))" in_trash "$a"
  ./ui press "$(app)" Undo 3 > /dev/null; sleep 2
  verdict "643: Undo on the toast brings the meeting back" eval '! in_trash "$a"'

  page "$a" Summary
  ./ui left "$(app)" " · " 3 > /dev/null; note "643: before ⌘⌫: $(./ui focus "$(app)")"
  ./ui key 51 command; sleep 2; shot command-delete-page
  verdict "643: ⌘⌫ on the page leaves the meeting in place (no shortcut)" eval '! in_trash "$a"'
  in_trash "$a" && restore "$a"
  to_list; ./ui right "$(app)" "$(title_of "$a")" 3 > /dev/null; sleep 1; ./ui press "$(app)" "Move to Trash" 3 > /dev/null; sleep 2
  verdict "643: Move to Trash in the context menu of a row" in_trash "$a"
  in_trash "$a" && restore "$a"
  # After the ··· menu was open one time, ⌘⌫ in a notes line must delete the line, not move the meeting to the Trash.
  page "$a" Summary; ./ui click "$(app)" More 3 > /dev/null; sleep 1; shot menu-open-once; ./ui key 53; sleep 1
  ./ui press "$(app)" Notes 3 > /dev/null; sleep 1; ./ui clickarea "$(app)" "Keys check" > /dev/null; ./ui key 125 command
  ./ui key 36; ./ui type "line to delete"; sleep 0.3; typed=$(./ui text "$(app)"); held=$(trashed_count); note "643: before ⌘⌫ in the notes: $(./ui focus "$(app)")"
  ./ui key 51 command; sleep 2; out=$(./ui text "$(app)"); shot command-delete-after-menu
  note "643: before ⌘⌫ the notes hold the typed line: $(grep -qi "line to delete" <<< "$typed" && echo yes || echo no); the Trash: $held before, $(trashed_count) after"
  verdict "643: after the ··· menu was open, ⌘⌫ in the notes deletes the typed line" eval 'grep -qi "line to delete" <<< "$typed" && ! grep -qi "line to delete" <<< "$out"'
  verdict "643: after the ··· menu was open, ⌘⌫ in the notes leaves the meeting in place and nothing new in the Trash" eval 'grep -qi "line to delete" <<< "$typed" && ! in_trash "$a" && [ "$(trashed_count)" = "$held" ]'
  in_trash "$a" && restore "$a"
  page "$a" Notes
  ./ui type " cmd line"; ./ui key 51 command; sleep 2; shot command-delete-notes
  note "643: ⌘⌫ with the caret in the notes: $(in_trash "$a" && echo "the meeting went to the Trash" || echo "the meeting stays"); notes: $(tr '\n' ' ' < "$a/notes.txt")"
  in_trash "$a" && restore "$a"

  # Row 639: the text of a move to the Trash is there after a new start.
  page "$a" Notes
  out=$(KILL_WHEN_FILE="$a/meeting.json" KILL_WHEN_TEXT='"trashedAt"' ./ui typepress "$(app)" More " trash note epsilon" "Move to Trash")
  if crash_after "$out"; then
    restore "$a"; page "$a" Notes
    verdict "639: notes typed just before Move to Trash are on the page after a new start and a Restore" eval './ui text "$(app)" | grep -q "trash note epsilon"'
  else
    note "!! not valid: 639 Move to Trash: the kill did not come before the save after the pause"; in_trash "$a" && restore "$a"
  fi

  # Row 644: a save that fails keeps the meeting and names the text. The folder is read-only before the edit, so each save fails.
  for part in notes summary title transcript; do
    t=f644$part
    case $part in
      notes) page "$a" Notes; chmod 555 "$a"; ./ui type " $t" ;;
      summary) page "$a" Summary; chmod 555 "$a"; summary_end; ./ui type " $t" ;;
      title) page "$a" Summary; chmod 555 "$a"; title_end "$a"; ./ui type " $t"; ./ui key 36 ;;
      transcript) page "$a" Transcript; chmod 555 "$a"; ./ui left "$(app)" "quarry budget" 3 > /dev/null; ./ui type " $t"; ./ui key 36 ;;
    esac
    sleep 2; note "644 $part: before the move: $(./ui text "$(app)" | grep -E "Couldn’t" | sort -u | tr '\n' '|')"
    menu_trash > /dev/null; sleep 3; out=$(./ui text "$(app)"); shot "trash-fails-$part"
    note "644 $part: $(grep -E "Couldn’t" <<< "$out" | sort -u | tr '\n' '|')"
    case $part in notes) alert="Couldn’t save your notes" ;; summary) alert="Couldn’t save your summary" ;; title) alert="Couldn’t save the title" ;; transcript) alert="Couldn’t save the transcript" ;; esac
    verdict "644: a $part save that fails: the alert “${alert}” and the meeting stays" eval 'grep -qF "$alert" <<< "$out" && ! in_trash "$a"'
    ./ui press "$(app)" OK 3 > /dev/null; chmod 755 "$a"; sleep 1
    menu_trash > /dev/null; sleep 3
    verdict "644: after the folder is writable again, Move to Trash saves the $part and moves the meeting ($(grep -rlF "$t" "$a" | xargs -n1 basename | tr '\n' ' '))" eval 'in_trash "$a" && grep -rqF "$t" "$a"'
    restore "$a"
  done
  chmod 755 "$a"

  # Row 645: Move to Trash stops a summary that the model writes, and Restore writes it again.
  import_row e-harbor.vtt panel; c=$(folder_of e-harbor.vtt)
  note "645: the new meeting is $(status_of "$c")"
  page "$c" Summary; t=$(status_of "$c"); menu_trash > /dev/null; sleep 3; shot trash-while-summarizing
  verdict "645: Move to Trash works while the summary is written (before the move: $t)" eval '[ "$t" = summarizing ] && in_trash "$c"'
  sleep 120
  verdict "645: in the Trash, the summary is not written for 120 s ($(status_of "$c"), summary.md: $([ -f "$c/summary.md" ] && echo yes || echo no))" eval '[ "$(status_of "$c")" = summarizing ] && [ ! -f "$c/summary.md" ]'
  restore "$c"; wait_status "$c" 900
  verdict "645: after Restore the summary is written ($(status_of "$c"))" eval '[ "$(status_of "$c")" = done ] && [ -s "$c/summary.md" ]'
  grep -E "$(basename "$c" | tr a-z A-Z)|summary" "$SUPPORT/logs/app.log" | tail -12 > "$ROWS/645-app-log.txt"

  # Row 643: the "Too little speech to summarize" state has Move to Trash, with no question.
  import_row e-short.vtt panel; d=$(folder_of e-short.vtt); wait_status "$d" 120
  page "$d" Summary; shot short-state
  ./ui press "$(app)" "Move to Trash" 3 > /dev/null; sleep 2
  verdict "643: “Too little speech to summarize” ($(status_of "$d")) has Move to Trash, with no question" in_trash "$d"

  # Row 646: a meeting in the Trash is in no list, search, Ask and suniye output; Restore brings back its last answer.
  cli_on
  page "$b" Summary
  ask ask-before-trash "Ask about this meeting" "What is the lantern plan?"
  answer=$([ -f "$b/answer.json" ] && python3 -I -c 'import json, sys; a = json.load(open(sys.argv[1])); print(a["answer"]["sentences"][0]["text"][:40])' "$b/answer.json")
  note "646: the answer of B: $answer"
  page "$b" Summary; menu_trash > /dev/null; sleep 2
  to_list; out=$(./ui text "$(app)")
  verdict "646: B is not in the meetings list" eval '! grep -qF "$(title_of "$b")" <<< "$out"'
  ./ui click "$(app)" "Search*" 3 > /dev/null; ./ui type "lantern"; sleep 3; out=$(./ui text "$(app)"); shot search-trashed; ./ui key 53
  verdict "646: Search for “lantern” shows no line of B" eval 'grep -q "^\[field Search meetings\] lantern" <<< "$out" && ! grep -qi "lantern" <<< "$(grep -v "^\[field" <<< "$out")"'
  "$CLI" meetings list --json > "$ROWS/cli-list.json" 2>&1; "$CLI" meetings search lantern --json > "$ROWS/cli-search.json" 2>&1
  "$CLI" meetings show "$(basename "$b" | tr a-z A-Z)" --json > "$ROWS/cli-show.json" 2>&1
  note "646: suniye show of B: $(head -c 160 "$ROWS/cli-show.json")"
  verdict "646: suniye meetings list and search leave out B" eval '! grep -qi "$(basename "$b")" "$ROWS/cli-list.json" && ! grep -qi "$(basename "$b")" "$ROWS/cli-search.json" && grep -q "\"id\"" "$ROWS/cli-list.json"'
  to_list; ask ask-library-trashed "Ask your meetings" "What is the lantern plan?"
  out=$(./ui text "$(app)")
  note "646: the library answer: $(grep -i -E 'lantern|does not|no meeting' <<< "$out" | head -3 | tr '\n' '|')"
  restore "$b"; page "$b" Summary; out=$(./ui text "$(app)")
  verdict "646: after Restore the page shows the last answer of B" eval '[ -n "$answer" ] && grep -qF "$answer" <<< "$out"'

  # Row 647: the Trash list, the last moved first, the days left, Delete Immediately and its question.
  page "$b" Summary; menu_trash > /dev/null; sleep 2
  page "$a" Summary; menu_trash > /dev/null; sleep 2
  to_trash_list; out=$(./ui text "$(app)"); shot trash-list
  order=$(grep -n -F -e "$(title_of "$a")" -e "$(title_of "$b")" <<< "$out" | head -2 | cut -d: -f2- | tr '\n' '|')
  verdict "647: the Trash shows A (moved last) above B: $order" eval '[ "${order%%|*}" = "$(title_of "$a")" ]'
  verdict "647: the rows say “30 days left”" eval 'grep -q "30 days left" <<< "$out"'
  ./ui right "$(app)" "$(title_of "$b")" 3 > /dev/null; sleep 1; ./ui press "$(app)" "Delete Immediately…" 3 > /dev/null; sleep 1
  out=$(./ui text "$(app)"); shot delete-question
  verdict "647: Delete Immediately asks “Delete “$(title_of "$b")”?” with the message" eval 'grep -qF "Delete “$(title_of "$b")”?" <<< "$out" && grep -qF "You can’t undo it." <<< "$out"'
  ./ui press "$(app)" Cancel 3 > /dev/null; sleep 1
  verdict "647: Cancel keeps B" eval '[ -d "$b" ]'

  # Row 648: the delete 30 days after the move: at the launch, at the 30 s check, and a delete that fails.
  quit_app
  set_trashed "$a" $((31 * 86400)); set_trashed "$b" $((30 * 86400 - 40))
  start_app; sleep 5
  verdict "648: A, 31 days in the Trash, is deleted at the launch" eval '[ ! -d "$a" ]'
  to_trash_list; shot trash-one-day
  verdict "648: B shows “1 day left”" eval './ui text "$(app)" | grep -q "1 day left"'
  end=$(($(date +%s) + 120)); while [ -d "$b" ] && [ "$(date +%s)" -lt $end ]; do sleep 5; done
  verdict "648: B is deleted at a check after its 30 days ($(($(date +%s) - end + 120)) s after the check began)" eval '[ ! -d "$b" ]'
  from_trash_list

  page "$c" Summary; menu_trash > /dev/null; sleep 2; t=$(title_of "$c")
  quit_app; set_trashed "$c" $((31 * 86400)); chmod 555 "$c"
  start_app; sleep 40; to_trash_list; out=$(./ui text "$(app)"); shot trash-delete-fails
  verdict "648: a delete that fails: the row says “Couldn’t delete. Suniye tries again.”" eval 'grep -qF "Couldn’t delete. Suniye tries again." <<< "$out" && [ -d "$c" ]'
  ./ui right "$(app)" "$t" 3 > /dev/null; sleep 1; ./ui press "$(app)" "Delete Immediately…" 3 > /dev/null; sleep 1
  ./ui press "$(app)" Delete 3 > /dev/null; sleep 2; out=$(./ui text "$(app)"); shot delete-immediately-fails
  verdict "648: Delete Immediately that fails: an alert with the error and the row stays" eval 'grep -qF "Couldn’t delete the meeting" <<< "$out" && [ -d "$c" ]'
  ./ui press "$(app)" OK 3 > /dev/null
  chmod 755 "$c"
  end=$(($(date +%s) + 90)); while [ -d "$c" ] && [ "$(date +%s)" -lt $end ]; do sleep 5; done
  verdict "648: when the file can go, a later check deletes it" eval '[ ! -d "$c" ]'
  from_trash_list

  # Row 649: Empty Trash deletes the meetings that the Trash showed. The short meeting is in the Trash from row 643.
  import_row e-cedar.vtt panel; e=$(folder_of e-cedar.vtt); import_row e-maple.vtt panel; f=$(folder_of e-maple.vtt)
  for m in "$e" "$f"; do page "$m" Summary; menu_trash > /dev/null; sleep 2; done
  note "649: in the Trash: $(for m in $(meetings); do in_trash "$SUPPORT/meetings/$m" && printf '%s; ' "$(title_of "$SUPPORT/meetings/$m")"; done)"
  to_trash_list; ./ui press "$(app)" "Empty Trash…" 3 > /dev/null; sleep 1; out=$(./ui text "$(app)"); shot empty-question
  verdict "649: Empty Trash asks “Empty the Trash?” with the count" eval 'grep -qF "Empty the Trash?" <<< "$out" && grep -qE "This deletes [0-9]+ meetings? with" <<< "$out"'
  ./ui press "$(app)" "Empty Trash" 3 > /dev/null; sleep 3
  verdict "649: Empty Trash deletes every meeting it showed" eval '[ ! -d "$d" ] && [ ! -d "$e" ] && [ ! -d "$f" ]'
  from_trash_list
}

source_of() { python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1] + "/meeting.json")).get("titleSource", ""))' "$1"; }
seg_of() { # <meeting folder> <text>: the start, the speaker and the id of the first line that holds the text
  python3 -I -c 'import json, sys
rows = [s for r in map(json.loads, filter(str.strip, open(sys.argv[1] + "/segments.jsonl", encoding="utf-8"))) for s in (r if isinstance(r, list) else [r])]
hit = [s for s in rows if sys.argv[2] in s["text"]]
print("%s %s %s" % (hit[0]["audioStart"], hit[0].get("speaker", hit[0].get("track")), hit[0]["id"]) if hit else "none")' "$1" "$2"
}
seg_count() { python3 -I -c 'import json, sys
print(sum(len(r) if isinstance(r, list) else 1 for r in map(json.loads, filter(str.strip, open(sys.argv[1] + "/segments.jsonl", encoding="utf-8")))))' "$1"; }
wait_change() { # <file> <modification time before> <seconds>: until the file changes
  local end=$(($(date +%s) + $3))
  while [ "$(stat -f %m "$1" 2>/dev/null)" = "$2" ]; do
    [ "$(date +%s)" -lt $end ] && [ $SECONDS -lt $LIMIT ] || { note "!! $(basename "$1") did not change in $3 s"; return 1; }
    sleep 5
  done
}
search_for() { # <text>: the texts of the list after a search
  local texts
  to_list; ./ui click "$(app)" "Search*" 3 > /dev/null; ./ui key 0 command; ./ui type "$1"; sleep 3
  texts=$(./ui text "$(app)"); shot "search-$SECONDS-$(tr -cd 'a-zA-Z0-9' <<< "$1")" >&2
  note "search $1: $(grep -E '^\[field Search' <<< "$texts")" >&2
  grep -v '^\[field' <<< "$texts"; ./ui key 53
  grep -qF "[field Search meetings] $1" <<< "$texts" || { note "!! the search field does not hold “$1”" >&2; return 3; }
}

# edits_text: the Edit rows 628 to 638: the title, a transcript line, the Markdown editor, the Notes tab, the memory of closed
# editors, the edited text in Copy, Export, Search and Regenerate, files that Suniye cannot read, and plain text in Search.
edits_text() {
  local a b old t out before after
  note "=== edit: the title, transcript lines, Markdown, files that cannot be read"
  mkdir -p "$ROWS" "$DESK" "$WAIT"; : > "$ROWS/results.tsv"
  vtt t-quarry quarry; vtt t-lantern lantern
  import_row t-quarry.vtt panel; a=$(folder_of t-quarry.vtt)
  [ -d "$a" ] || { note "!! FAIL: t-quarry.vtt made no meeting"; return 1; }
  page "$a" Summary; ./ui press "$(app)" "Download*" 5 || note "the Download button is not there"
  wait_status "$a" 1500 || return 1
  old=$(title_of "$a"); note "A: $old ($(source_of "$a"))"

  # Row 628: the title.
  page "$a" Summary; title_end "$a"; ./ui type " renamed"; ./ui key 36; sleep 2
  verdict "628: Return keeps the new title ($(title_of "$a"), $(source_of "$a"))" eval '[ "$(title_of "$a")" = "$old renamed" ] && [ "$(source_of "$a")" = user ]'
  title_end "$a"; ./ui type " dropped"; ./ui key 53; sleep 2
  verdict "628: Esc drops the typed title ($(title_of "$a"))" eval '[ "$(title_of "$a")" = "$old renamed" ] && ! ./ui text "$(app)" | grep -q "renamed dropped"'
  title_end "$a"; ./ui type " kept"; ./ui clickarea "$(app)" "## Overview" > /dev/null; sleep 2
  verdict "628: a click elsewhere keeps the new title ($(title_of "$a"))" eval '[ "$(title_of "$a")" = "$old renamed kept" ]'
  title_end "$a"; ./ui key 0 command; ./ui key 51; ./ui key 36; sleep 2; shot title-emptied
  verdict "628: an empty title goes back to the old one ($(title_of "$a"))" eval '[ "$(title_of "$a")" = "$old renamed kept" ] && ./ui text "$(app)" | grep -qF "$old renamed kept"'
  t=$(stat -f %m "$a/summary.md")
  ./ui click "$(app)" "Regenerate Summary" 3 > /dev/null; sleep 1
  ./ui press "$(app)" "Automatic*" 3 > /dev/null || { note "!! no Automatic in the Regenerate menu"; shot regenerate-menu; ./ui key 53; }
  wait_change "$a/summary.md" "$t" 900; wait_status "$a" 300
  verdict "628: a title that you set stays when a new summary is written ($(title_of "$a"))" eval '[ "$(stat -f %m "$a/summary.md")" != "$t" ] && [ "$(title_of "$a")" = "$old renamed kept" ]'

  # Row 629: a transcript line.
  page "$a" Transcript
  before=$(seg_of "$a" "budget holds")
  ./ui left "$(app)" "budget holds" 3 > /dev/null; ./ui type "Z629"; ./ui key 36; sleep 2
  after=$(seg_of "$a" Z629)
  verdict "629: Return keeps the edit, and the line keeps its time, speaker and id ($before; $after)" eval '[ "$after" != none ] && [ "$before" = "$after" ]'
  ./ui left "$(app)" "crash reports" 3 > /dev/null; ./ui type "E629"; ./ui key 53; sleep 2
  verdict "629: Esc ends the edit, and the text stays ($(seg_of "$a" E629))" eval '[ "$(seg_of "$a" E629)" != none ]'
  ./ui left "$(app)" "store review" 3 > /dev/null; ./ui type "U629"; sleep 0.3; typed=$(./ui text "$(app)"); ./ui key 6 command; sleep 1; out=$(./ui text "$(app)"); ./ui key 36; sleep 2
  verdict "629: ⌘Z undoes the typing while the page is open" eval 'grep -q U629 <<< "$typed" && ! grep -q U629 <<< "$out" && [ "$(seg_of "$a" U629)" = none ]'
  t=$(seg_count "$a")
  ./ui left "$(app)" "prices." 3 > /dev/null; ./ui key 124 command
  for _ in $(seq 30); do ./ui key 51 option; done
  ./ui key 36; sleep 2; shot line-emptied
  verdict "629: a line that you empty goes when the edit ends ($t lines, now $(seg_count "$a"))" eval '[ "$(seg_count "$a")" = $((t - 1)) ] && [ "$(seg_of "$a" "checks the prices")" = none ]'

  # Row 633: an empty Notes tab shows the empty editor. Row 630: Markdown in the notes, typed as a user types it.
  import_row t-lantern.vtt panel; b=$(folder_of t-lantern.vtt)
  page "$b" Notes; shot notes-empty
  verdict "633: the empty Notes tab shows the empty editor" eval './ui text "$(app)" | grep -vF "[field Ask about this meeting]" | grep -qE "^\[field [^]]*\] *$"'
  ./ui type "# Plan head"; ./ui key 36; ./ui type "- one item"; ./ui key 36; ./ui type "two item"; ./ui key 36; ./ui key 36
  ./ui type "after list **bold** and *slant* and [site](https://example.com)"; ./ui key 36
  ./ui type "1. first"; ./ui key 36; ./ui type "second"; ./ui key 36; ./ui key 36; ./ui type "- [ ] task one"
  sleep 2; shot markdown-caret-last; ./ui left "$(app)" "Plan head" 3 > /dev/null; sleep 1; shot markdown-caret-first
  cp "$b/notes.txt" "$ROWS/630-notes.txt"
  verdict "630: Return in an item starts a new item, Return in an empty item ends the list ($(tr '\n' '|' < "$b/notes.txt"))" eval 'grep -qx -- "- two item" "$b/notes.txt" && grep -qx "2. second" "$b/notes.txt" && grep -qi "^after list" "$b/notes.txt" && grep -qx -- "- \[ \] task one" "$b/notes.txt"'

  # Row 634: closed editors do not stay in memory.
  note "634: memory before (resident MB, footprint): $(memory "$(app)")"
  for t in $(seq 40); do page "$a" Summary; page "$a" Notes; [ $((t % 20)) -eq 0 ] && note "634: after $t page opens: $(memory "$(app)")"; done

  # Row 635: Copy, Export, Search and Regenerate use the edited text.
  page "$a" Summary; summary_end; ./ui type " zephyr635"; sleep 2
  printf 'nothing' | pbcopy; ./ui press "$(app)" "Copy Summary" 3 > /dev/null; sleep 1
  verdict "635: Copy Summary has the edited summary" eval 'pbpaste | grep -q zephyr635'
  export_md "$a" 635-export.md
  verdict "635: Export as Markdown has the edited summary and transcript" eval 'grep -q zephyr635 "$ROWS/635-export.md" && grep -q Z629 "$ROWS/635-export.md"'
  verdict "635: Search finds the edited summary and the edited line" eval 'search_for zephyr635 | grep -q zephyr635 && search_for Z629 | grep -q Z629'
  page "$a" Transcript; ./ui left "$(app)" Friday 3 > /dev/null; ./ui key 124 option; ./ui key 51 option; ./ui type "Sunday"; ./ui key 36; sleep 2
  note "635: the changed line: $(seg_of "$a" Sunday)"
  page "$a" Summary; out=$(./ui text "$(app)"); shot changes-notice
  t=$(stat -f %m "$a/summary.md")
  ./ui press "$(app)" Regenerate 3 > /dev/null; sleep 2; ./ui press "$(app)" Replace 3 > /dev/null
  wait_change "$a/summary.md" "$t" 900; wait_status "$a" 300; sleep 2; out=$(./ui text "$(app)")
  note "635: the new summary: $(grep -i -E 'sunday|friday' "$a/summary.md" | tr '\n' '|')"
  verdict "635: Regenerate reads the edited transcript: the summary says Sunday, and the change notice is gone" eval 'grep -qi sunday "$a/summary.md" && ! grep -qi friday "$a/summary.md" && ! grep -qE "^\[(Button|Link) Regenerate(\]| \|)" <<< "$out"'

  # Rows 636, 637: files that Suniye cannot read. The app reads them again at the next start.
  quit_app; chmod 000 "$a/summary.md"; start_app
  "$CLI" status 2>&1 | grep -q "Command line access: on" || cli_on
  page "$a" Summary; out=$(./ui text "$(app)"); shot summary-unreadable
  verdict "637: the Summary tab says “Couldn’t read the summary.”" eval 'grep -qF "Couldn’t read the summary." <<< "$out"'
  "$CLI" meetings show "$(basename "$a" | tr a-z A-Z)" --part summary --json > "$ROWS/636-cli-summary.json" 2>&1
  verdict "636: suniye meetings show gives unreadable for the summary ($(head -c 120 "$ROWS/636-cli-summary.json"))" eval 'grep -qi unreadable "$ROWS/636-cli-summary.json"'
  touch "$ROWS/export-from"; ./ui click "$(app)" More 3 > /dev/null; sleep 1; ./ui press "$(app)" "Export as Markdown…" 3 > /dev/null; sleep 3
  ./ui press "$(app)" Save 3 > /dev/null; sleep 2; ./ui press "$(app)" Replace 1 > /dev/null; out=$(./ui text "$(app)"); shot export-unreadable
  verdict "636: Export of an unreadable summary shows the cause and writes no file" eval 'grep -qi "summary.md" <<< "$out" && [ -z "$(find "$DESK" "$HOME/Documents" "$HOME" -maxdepth 1 -name "*.md" -newer "$ROWS/export-from" 2>/dev/null)" ]'
  ./ui press "$(app)" OK 3 > /dev/null; ./ui key 53
  quit_app; chmod 644 "$a/summary.md"; chmod 000 "$b/notes.txt"; start_app
  page "$b" Notes; out=$(./ui text "$(app)"); shot notes-unreadable
  verdict "637: the Notes tab says “Couldn’t read the notes.” and Ask is off" eval 'grep -qF "Couldn’t read the notes." <<< "$out" && grep -qE "^\[field Ask about this meeting\] \(off\)" <<< "$out"'
  verdict "637: Search does not match the lines of notes that cannot be read" eval 'out=$(search_for "two item") && ! grep -qF "$(title_of "$b")" <<< "$out"'
  quit_app; chmod 644 "$b/notes.txt"; start_app
  verdict "637: once the notes can be read again, Search finds the same words" eval 'search_for "two item" | grep -q "two item"'

  # Row 638: the list and Search read the summary and the notes as plain text; Search finds headings of the notes only.
  out=$(search_for bold); shot search-plain
  verdict "638: a Search line of the notes has no Markdown marks" eval 'grep -qi "after list bold and slant" <<< "$out" && ! grep -q "\*\*bold" <<< "$out"'
  verdict "638: Search finds the heading of the notes" eval 'search_for "Plan head" | grep -q "Plan head"'
  verdict "638: Search leaves out the headings of the summary" eval 'out=$(search_for Overview) && ! grep -qi "overview" <<< "$out"'
}
