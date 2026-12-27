# openwork.sh: the list of open action items in Ask your meetings, with a real mouse. fresh.sh reads this file.
# mouse_openwork: after the step first. It gets the model, gives the meeting a known summary, asks for the open work, checks
# a row, opens the meeting of a row, adds one item to Reminders, and asks again.

QUESTION="What do we have to do?"

# The model for answers: the Download button of the meeting page, as in the step model, without its questions.
openwork_model() {
  local from state
  open_meeting "$MEETING"; ./ui press "$(app)" Summary 3
  ./ui press "$(app)" "Download*" 5 || { note "!! no Download button"; return 1; }
  from=$(date +%s); sleep 4; shot openwork-download
  while [ $(($(date +%s) - from)) -lt 1800 ]; do
    state=$(grep -oE '"status" *: *"[a-zA-Z]+"' "$MEETING/meeting.json")
    case $state in *done* | *summaryFailed*) break ;; esac
    sleep 15
  done
  note "the model: the summary is $state after $(($(date +%s) - from)) s"
}

mouse_openwork() {
  local one two three title second item
  note "=== open work list"
  mkdir -p "$OUT/openwork"
  [ -f "$MEETING/segments.jsonl" ] || { note "!! no meeting: the step first must run before"; return 1; }
  openwork_model || return 1
  close_others; quit_app; note "$(python3 -I finish.py "$MEETING")"; start_app
  one=$(open_item 1); two=$(open_item 2); three=$(open_item 3)
  title=$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1] + "/meeting.json"))["title"])' "$MEETING")
  note "the meeting: $title; the items: $one | $two | $three"

  to_list
  ask openwork-asked "Ask your meetings" "$QUESTION"
  ./ui text "$(app)" > "$OUT/openwork/asked.txt" 2>&1
  for item in "$one" "$two" "$three"; do ./ui has "$(app)" "$item" || note "!! the list has no row $item"; done

  # The box of the first row. Its name is the text of the item; the row's button comes after it.
  ./ui click "$(app)" "$one*" 3 || note "!! no box for $one"
  sleep 1; shot openwork-checked
  for second in $(seq 10); do is_checked "$one" && break; sleep 1; done
  if is_checked "$one"; then note "a check in the list: the summary has the check after $second s"; else note "!! a check in the list: the summary has no check"; fi

  # The title and day under a row open the summary of its meeting.
  ./ui left "$(app)" "$title · " 3 || note "!! no meeting line under a row"
  sleep 2; shot openwork-opened
  ./ui has "$(app)" "Back to Meetings" && note "the meeting page shows" || note "!! no meeting page after the click"

  ./ui press "$(app)" Summary 3; sleep 1
  ./ui over "$(app)" "$two" 3; sleep 1; shot openwork-pointer
  if ! ./ui click "$(app)" "Add to Reminders" 2; then
    note "!! no button on the line; its menu is next"
    ./ui right "$(app)" "$two" 3; sleep 1; ./ui press "$(app)" "Add to Reminders" 3
  fi
  question 15 && { shot openwork-reminders-question; allow "Allow Full Access" Allow OK; }
  sleep 3; shot openwork-reminder-added
  note "Reminders holds: $(held)"
  held | grep -qF "$two" || note "!! Reminders has no $two"

  ./ui press "$(app)" OK 1; close_others; to_list
  ask openwork-asked-again "Ask your meetings" "$QUESTION"
  ./ui text "$(app)" > "$OUT/openwork/asked-again.txt" 2>&1
  if ./ui has "$(app)" "$one"; then note "!! the checked item still shows: $one"; else note "the checked item does not show"; fi
  ./ui has "$(app)" "$two" && note "the row shows: $two" || note "!! no row $two"
  ./ui has "$(app)" "In Reminders" && note "a row shows In Reminders" || note "!! no row shows In Reminders"
  cp "$MEETING/summary.md" "$MEETING/meeting.json" "$OUT/openwork/"
}
