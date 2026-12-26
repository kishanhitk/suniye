# edit.sh: the Edit and Trash rows of the after-call matrix, in the running app. fresh.sh reads this file after imports.sh.
# edits_trash: text typed just before a quit, a tab change, leaving the page and Move to Trash (rows 639, 644), and the Trash
# (rows 643 to 650). Typed text saves 750 ms after the last key (MeetingTextSaves.pause), so each check acts within that time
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
# Stops the app after the action of typepress, as in a crash: 0.3 s after a tab change or a page close, or at once when
# meeting.json of the given folder has trashedAt (Move to Trash writes it only after it saved the text). True only when the
# kill came less than 700 ms after the last key, before the save after the pause, and the press saw the typed text.
crash_after() { # <output of ui typepress> [meeting folder of a Move to Trash]
  local key gap end; key=$(sed -n 's/.*last key at \([0-9]*\).*/\1/p' <<< "$1" | tail -1)
  if [ -n "${2:-}" ]; then
    end=$(($(date +%s) + 3)); until grep -q '"trashedAt"' "$2/meeting.json" 2>/dev/null || [ "$(date +%s)" -ge $end ]; do sleep 0.02; done
  else
    sleep 0.3
  fi
  [ -n "$(app)" ] && kill -9 "$(app)"; gap=$(($(now_ms) - ${key:-0}))
  note "$(grep -E '^!!|ms after' <<< "$1" | tr '\n' ' '); the kill came $gap ms after the last key"
  sleep 2; start_app
  [ -n "$key" ] && [ $gap -lt 700 ] && ! grep -q '^!!' <<< "$1"
}
timed_verdict() { # <row text> <output of ui typepress> <file> <text> [meeting folder of a Move to Trash]
  if crash_after "$2" "${5:-}"; then verdict "$1" has_text "$3" "$4"; else note "!! not valid: $1: the kill did not come before the save after the pause"; fi
}
trashed_count() { local m; for m in $(meetings); do in_trash "$SUPPORT/meetings/$m" && echo x; done | wc -l | tr -d ' '; }

page() { to_list; open_meeting "$1"; ./ui press "$(app)" "$2" 3 > /dev/null || note "!! no tab $2"; sleep 1; }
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
  ./ui type "Quit note alpha"; ./ui key 12 command; s=$(date +%s)
  p=$(app); for t in $(seq 20); do kill -0 "$p" 2>/dev/null || break; sleep 0.5; done
  note "the app quit after $(($(date +%s) - s)) s: $(kill -0 "$p" 2>/dev/null && echo no || echo yes)"
  kill -0 "$p" 2>/dev/null && { shot quit-stays; kill -9 "$p"; }
  start_app
  verdict "639: notes typed just before ⌘Q are there after a new start (notes: $(tr '\n' ' ' < "$a/notes.txt" 2>/dev/null))" has_text "$a/notes.txt" "Quit note alpha"

  page "$a" Notes
  out=$(./ui typepress "$(app)" Summary " tab note beta")
  timed_verdict "639: notes typed just before a tab change are on the disk 0.3 s after it" "$out" "$a/notes.txt" "tab note beta"

  page "$a" Notes
  out=$(./ui typepress "$(app)" "Back to Meetings" " leave note gamma")
  timed_verdict "639: notes typed just before leaving the page are on the disk 0.3 s after it" "$out" "$a/notes.txt" "leave note gamma"

  page "$a" Summary
  ./ui left "$(app)" "Overview" 3 > /dev/null || note "!! no Overview in the summary"
  ./ui key 124 command; ./ui type " sumquit"; ./ui key 12 command; sleep 5; [ -n "$(app)" ] && kill -9 "$(app)"
  start_app
  verdict "639: summary text typed just before ⌘Q is there after a new start" has_text "$a/summary.md" "sumquit"
  cp "$a/notes.txt" "$a/summary.md" "$ROWS/" 2>/dev/null

  # Row 639 and rows 643, 644, 650: Move to Trash saves the typed text first; the toast; Undo; trashedAt.
  page "$a" Notes
  out=$(./ui typepress "$(app)" More " trash note delta" "Move to Trash")
  timed_verdict "644: Move to Trash saved the notes typed just before it (the kill when trashedAt shows)" "$out" "$a/notes.txt" "trash note delta" "$a"
  restore "$a"; page "$a" Notes; menu_trash > /dev/null; sleep 1
  out=$(./ui text "$(app)"); shot trash-toast
  verdict "643: the toast says “Moved to Trash” with Undo" eval 'grep -q "Moved to Trash" <<< "$out" && grep -q "Undo" <<< "$out"'
  verdict "650: meeting.json has trashedAt ($(trashed_at "$a"))" in_trash "$a"
  ./ui press "$(app)" Undo 3 > /dev/null; sleep 2
  verdict "643: Undo on the toast brings the meeting back" eval '! in_trash "$a"'

  page "$a" Summary
  ./ui key 51 command; sleep 2; shot command-delete-page
  verdict "643: ⌘⌫ on the page moves the meeting to the Trash" in_trash "$a"
  in_trash "$a" && restore "$a"
  to_list; ./ui right "$(app)" "$(title_of "$a")" 3 > /dev/null; sleep 1; ./ui press "$(app)" "Move to Trash" 3 > /dev/null; sleep 2
  verdict "643: Move to Trash in the context menu of a row" in_trash "$a"
  in_trash "$a" && restore "$a"
  page "$a" Notes
  ./ui type " cmd line"; ./ui key 51 command; sleep 2; shot command-delete-notes
  note "643: ⌘⌫ with the caret in the notes: $(in_trash "$a" && echo "the meeting went to the Trash" || echo "the meeting stays"); notes: $(tr '\n' ' ' < "$a/notes.txt")"
  in_trash "$a" && restore "$a"

  # Row 639: the text of a move to the Trash is there after a new start.
  page "$a" Notes
  out=$(./ui typepress "$(app)" More " trash note epsilon" "Move to Trash")
  if crash_after "$out" "$a"; then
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
      summary) page "$a" Summary; chmod 555 "$a"; ./ui left "$(app)" "Overview" 3 > /dev/null; ./ui key 124 command; ./ui type " $t" ;;
      title) page "$a" Summary; chmod 555 "$a"; ./ui left "$(app)" Title 3 > /dev/null; ./ui key 124 command; ./ui type " $t"; ./ui key 36 ;;
      transcript) page "$a" Transcript; chmod 555 "$a"; ./ui left "$(app)" "quarry budget" 3 > /dev/null; ./ui type " $t"; ./ui key 36 ;;
    esac
    sleep 2; note "644 $part: before the move: $(./ui text "$(app)" | grep -E "Couldn’t" | sort -u | tr '\n' '|')"
    menu_trash > /dev/null; sleep 3; out=$(./ui text "$(app)"); shot "trash-fails-$part"
    note "644 $part: $(grep -E "Couldn’t" <<< "$out" | sort -u | tr '\n' '|')"
    case $part in notes) alert="Couldn’t save your notes" ;; summary) alert="Couldn’t save your summary" ;; title) alert="Couldn’t save the title" ;; transcript) alert="Couldn’t save the transcript" ;; esac
    verdict "644: a $part save that fails: the alert “$alert” and the meeting stays" eval 'grep -qF "$alert" <<< "$out" && ! in_trash "$a"'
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
  answer=$([ -f "$b/answer.json" ] && python3 -I -c 'import json, sys; a = json.load(open(sys.argv[1])); print(" ".join(s["text"] for s in a["answer"]["sentences"])[:60])' "$b/answer.json")
  note "646: the answer of B: $answer"
  page "$b" Summary; menu_trash > /dev/null; sleep 2
  to_list; out=$(./ui text "$(app)")
  verdict "646: B is not in the meetings list" eval '! grep -qF "$(title_of "$b")" <<< "$out"'
  ./ui click "$(app)" "Search*" 3 > /dev/null; ./ui type "lantern"; sleep 3; out=$(./ui text "$(app)"); shot search-trashed; ./ui key 53
  verdict "646: Search for “lantern” shows no line of B" eval '! grep -qi "lantern" <<< "$(grep -v "^\[field" <<< "$out")"'
  "$CLI" meetings list --json > "$ROWS/cli-list.json" 2>&1; "$CLI" meetings search lantern --json > "$ROWS/cli-search.json" 2>&1
  "$CLI" meetings show "$(basename "$b" | tr a-z A-Z)" --json > "$ROWS/cli-show.json" 2>&1
  note "646: suniye show of B: $(head -c 160 "$ROWS/cli-show.json")"
  verdict "646: suniye meetings list and search leave out B" eval '! grep -qi "$(basename "$b")" "$ROWS/cli-list.json" && ! grep -qi "$(basename "$b")" "$ROWS/cli-search.json" && grep -q "\"id\"" "$ROWS/cli-list.json"'
  to_list; ask ask-library-trashed "Ask your meetings" "What is the lantern plan?"
  out=$(./ui text "$(app)")
  note "646: the library answer: $(grep -i -E 'lantern|does not|no meeting' <<< "$out" | head -3 | tr '\n' '|')"
  restore "$b"; page "$b" Summary; out=$(./ui text "$(app)")
  verdict "646: after Restore the page shows the last answer of B" eval '[ -n "$answer" ] && grep -qF "${answer:0:30}" <<< "$out"'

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
