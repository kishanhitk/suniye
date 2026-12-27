# calendar_rows.sh: the calendar rows of the library matrix (K4, K7 to K16, K18 to K20, K22) with the real Calendar.
# fresh.sh reads this file after edit.sh. Each step imports its own events, with times that count from T0.

CAL=$OUT/calendar-rows

# Waits until T0 + <seconds>; a step that comes late says so, because its events moved on without it.
at() { # <seconds after T0>
  local now; now=$(date +%s)
  [ "$now" -le $((T0 + $1 + 20)) ] || note "!! late: $((now - T0 - $1)) s after T0+$1 s"
  [ "$now" -ge $((T0 + $1)) ] || sleep $((T0 + $1 - now))
}
# The day of a date as the app writes it, in the two orders of the locales: "Dec 13" and "13 Dec".
day_us() { python3 -I -c 'import sys, datetime; d = datetime.datetime.fromtimestamp(int(sys.argv[1])); print(d.strftime("%b"), d.day)' "$1"; }
day_eu() { python3 -I -c 'import sys, datetime; d = datetime.datetime.fromtimestamp(int(sys.argv[1])); print(d.day, d.strftime("%b"))' "$1"; }
has_day() { grep -qwF "$(day_us "$2")" <<< "$1" || grep -qwF "$(day_eu "$2")" <<< "$1"; } # <texts> <date>
# The start time of a row of Coming up without AM or PM, which follows a narrow no-break space: "4:05".
clock_of() { python3 -I -c 'import sys, datetime; d = datetime.datetime.fromtimestamp(int(sys.argv[1])); print(d.strftime("%I:%M").lstrip("0"))' "$1"; }

# The records of an event: folder, status, follow-up link.
records_of() { # <event title>
  python3 -I - "$SUPPORT/meetings" "$1" <<'PY'
import json, os, sys
root, title = sys.argv[1], sys.argv[2]
for name in sorted(os.listdir(root)):
    try:
        record = json.load(open(os.path.join(root, name, "meeting.json"), encoding="utf-8"))
    except (OSError, ValueError):
        continue
    if (record.get("event") or {}).get("title") == title:
        print(os.path.join(root, name), record.get("status"), record.get("followUpOf") or "-")
PY
}
plan_of() { records_of "$1" | sed -n 's/ planned [^ ]*$//p' | head -1; } # <event title>
# Coming up and the list, from the texts of the meetings page.
upcoming() { awk '$0 == "COMING UP" {on = 1; next} /^\[MenuButton All meetings\]/ {on = 0} on' <<< "$1"; }
listed() { awk '/^\[field Search meetings\]/ {on = 1; next} /^\[Button v[0-9]/ {on = 0} on' <<< "$1"; }
# The rows under "EARLIER IN THIS SERIES" on an event page.
# The rows after the header; the empty buttons of the window that follow them are not rows.
earlier_rows() { awk '$0 == "EARLIER IN THIS SERIES" {on = 1; next} on && /^\[Button [^]]*, / {print; next} on {on = 0}' <<< "$1"; }

clear_search() {
  ./ui click "$(app)" "Search meetings" 2 > /dev/null || return 0
  ./ui key 0 command; ./ui key 51; ./ui key 53; sleep 1
}
# An event page from its row in Coming up; Show All when the row is not among the first three.
open_event() { # <event title> [pattern of the row]
  local row=${2:-"*, $1, *"}
  to_list; clear_search
  ./ui press "$(app)" "$row" 3 > /dev/null || { ./ui press "$(app)" "Show All*" 2 > /dev/null; sleep 1; ./ui press "$(app)" "$row" 3 > /dev/null; } || { note "!! no row of $1 in Coming up"; shot "no-row-$(tr -cd 'a-zA-Z' <<< "$1")"; return 1; }
  sleep 2
}
# A meeting page from a word of its transcript.
open_by_word() { # <word> <meeting folder>
  to_list; ./ui click "$(app)" "Search meetings" 3 > /dev/null; ./ui key 0 command; ./ui type "$1"; sleep 3
  ./ui press "$(app)" "*$(title_of "$2")*" 3 > /dev/null || { note "!! no row for $1"; shot "no-meeting-$1"; return 1; }
  sleep 2
}
notes_type() { ./ui area "$(app)" > /dev/null; sleep 0.5; ./ui type "$1"; sleep 2; } # <text>: in the notes of the open page
# The follow-up sheet of the open event page, and its row.
link_follow_up() { # <pattern of the row in the sheet>
  ./ui click "$(app)" More 3 > /dev/null; sleep 1
  ./ui press "$(app)" "Link as Follow-up…" 2 > /dev/null || ./ui press "$(app)" "Change Follow-up Link…" 2 > /dev/null || { note "!! no follow-up item in the menu"; shot no-follow-up-item; ./ui key 53; return 1; }
  sleep 2; ./ui press "$(app)" "$1" 3 > /dev/null || { note "!! no row $1 in the sheet"; shot no-follow-up-row; ./ui press "$(app)" Cancel 2 > /dev/null; return 1; }
  ./ui press "$(app)" Link 3 > /dev/null; sleep 2
}
# A command to Calendar for each event with this title. The get makes a list of the events first: a loop over the
# query itself runs the query again at each use of e, and then finds no event after a change.
cal_each() { # <event title> <AppleScript lines with e>
  script "tell application \"Calendar\"
  repeat with c in calendars
    set found to (get every event of c whose summary is \"$1\")
    repeat with e in found
      $2
    end repeat
  end repeat
end tell"
}
move_event() { # <event title> <seconds since 1970 of the new start>
  local pid second
  ./calmove "$1" "$2" > calmove.out 2>&1 & pid=$!
  for second in $(seq 40); do
    kill -0 $pid 2>/dev/null || break
    [ -z "$(questions)" ] || { shot calmove-question; allow "Allow Full Access" Allow OK; }
    sleep 1
  done
  kill $pid 2>/dev/null && note "!! calmove did not end in $second s"
  note "EventKit after the move to $(date -r "$2" +%H:%M:%S): $(tr '\n' '|' < calmove.out)"
}
# Calendar, the question of macOS for the app's access, and a meeting with a summary, which downloads the model.
cal_prepare() { # <name of the meeting file> <word>
  local cal
  mkdir -p "$CAL" "$ROWS" "$WAIT" "$DESK"; [ -f "$ROWS/results.tsv" ] || : > "$ROWS/results.tsv"
  printf '0.0.0.0 us02web.zoom.us\n0.0.0.0 meet.google.com\n' | sudo tee -a /etc/hosts > /dev/null
  open -a Calendar; sleep 10; cal=$(pgrep -x Calendar | head -1)
  [ -z "$(questions)" ] || allow "Don’t Allow" "Not Now" OK
  ./ui press "$cal" Continue 1 > /dev/null; sleep 1
  to_list
  if [ -z "${BASE:-}" ]; then
    ./ui press "$(app)" "Connect Calendar" 5 > /dev/null || note "!! no Connect Calendar button"
    question 20 && { shot cal-question; allow "Allow Full Access" Allow OK; }
  fi
  sleep 2; note "macOS has: $(permissions)"
  [ -n "${BASE:-}" ] && [ -d "$BASE" ] && return 0
  vtt "$1" "$2"; import_row "$1.vtt" panel; BASE=$(folder_of "$1.vtt")
  [ -d "$BASE" ] || { note "!! FAIL: $1.vtt made no meeting"; return 1; }
  page "$BASE" Summary; ./ui press "$(app)" "Download*" 5 > /dev/null || note "the Download button is not there"
  wait_status "$BASE" 1500 || return 1
  note "the first meeting: $(title_of "$BASE") ($(status_of "$BASE"))"
}
# Remind me before meetings: off for the steps whose clicks a reminder card would take, on for the reminder step.
set_reminders() { # <on|off>
  local want=1 line; [ "$1" = on ] || want=0
  settings_page "reminders-$1"; line=$(./ui text "$(app)" | grep -m1 '^\[CheckBox Remind me before meetings')
  case $line in *"| $want]"*) ;; *) ./ui press "$(app)" "Remind me before meetings*" 3 > /dev/null || note "!! no Remind me before meetings switch" ;; esac
  sleep 1; line=$(./ui text "$(app)" | grep -m1 '^\[CheckBox Remind me before meetings')
  case $line in *"| $want]"*) note "Remind me before meetings: $1" ;; *) note "!! Remind me before meetings is not $1: $line"; shot "reminders-not-$1" ;; esac
  to_list
}
cal_import() { # <scenario>: its events in Calendar, with T0 now
  T0=$(date +%s)
  python3 -I cal_events.py "$1" "$T0" > "$CAL/$1.ics"
  import_events "$CAL/$1.ics"
  note "T0 $(date -r "$T0" '+%H:%M:%S'); Calendar holds: $(events_held)"
}

# K4, K7, K8, K13, K15, K16: plans of one-time events, a moved event, follow-up links, a recording of an event.
cal_plans() {
  local texts p v sum before tz retro recordme
  note "=== calendar: plans, a moved event, follow-up links"
  cal_prepare c-base basalt || return 1
  set_reminders off
  cal_import plans
  sleep 30; to_list; shot plans-coming-up

  open_event "Plan review"; texts=$(./ui text "$(app)"); shot plans-event-page
  verdict "K4: a row of Coming up opens the event page (title, With)" eval 'grep -qx "Plan review" <<< "$texts" && grep -q "With Priya Shah" <<< "$texts"'
  notes_type "Agenda for plan review"; p=$(plan_of "Plan review")
  note "K7: the plan of Plan review: $p; notes: $(tr '\n' '|' < "$p/notes.txt" 2>/dev/null)"
  to_list; texts=$(./ui text "$(app)"); "$CLI" status 2>&1 | grep -q "Command line access: on" || cli_on; "$CLI" meetings list --json > "$CAL/cli-list-plans.json" 2>&1
  verdict "K7: the plan shows under Coming up, and suniye meetings list does not list it" eval 'upcoming "$texts" | grep -q "Plan review" && [ -n "$p" ] && grep -q "\"id\"" "$CAL/cli-list-plans.json" && ! grep -qi "$(basename "$p")" "$CAL/cli-list-plans.json"'

  open_event "Vendor call"; notes_type "Vendor notes line"; v=$(plan_of "Vendor call"); to_list
  move_event "Vendor call" $((T0 + 100 * 60))
  sleep 45; to_list; ./ui press "$(app)" "Show All*" 2 > /dev/null; sleep 1; texts=$(./ui text "$(app)"); shot plans-moved
  note "K8: Coming up after the move: $(upcoming "$texts" | grep 'Vendor call' | tr '\n' '|'); the records: $(records_of "Vendor call" | tr '\n' '|')"
  open_event "Vendor call" "$(clock_of $((T0 + 100 * 60)))*, Vendor call, *"; texts=$(./ui text "$(app)"); shot plans-moved-page
  verdict "K8: the moved one-time event shows at its new time and keeps its notes in the same record" eval 'grep -q "Vendor notes line" <<< "$texts" && [ "$(plan_of "Vendor call")" = "$v" ] && [ "$(records_of "Vendor call" | wc -l | tr -d " ")" = 1 ]'

  open_event "Retro"; link_follow_up "$(title_of "$BASE"), *"; retro=$(records_of Retro)
  note "K15: Retro (no notes) after the link: $(tr '\n' '|' <<< "$retro")"
  sum=$(md5 -q "$BASE/summary.md")
  open_event "Partner sync"; notes_type "Partner notes"; link_follow_up "$(title_of "$BASE"), *"; texts=$(./ui text "$(app)"); shot plans-last-time
  verdict "K13: a follow-up link on a one-time event shows its meeting in the Last time card" eval 'grep -qx "Last time" <<< "$texts" && grep -q "Open Meeting" <<< "$texts" && has_day "$texts" "$(date +%s)"'
  verdict "K13: the link does not change the summary of the linked meeting" eval '[ "$(md5 -q "$BASE/summary.md")" = "$sum" ]'
  open_event "Record me"; link_follow_up "$(title_of "$BASE"), *"; recordme=$(records_of "Record me")
  note "K16: Record me after the link: $(tr '\n' '|' <<< "$recordme")"
  to_list

  at $((5 * 60 + 40))
  to_list; texts=$(./ui text "$(app)"); shot plans-after-end; "$CLI" meetings list --json > "$CAL/cli-list-after.json" 2>&1
  p=$(plan_of "Plan review")
  verdict "K7: after its event ended, the plan shows in the meetings list with its notes line, not in Coming up" eval '! upcoming "$texts" | grep -q "Plan review" && listed "$texts" | grep -q "Plan review.*Agenda for plan review"'
  verdict "K7: suniye meetings list still does not list the plan" eval '[ -n "$p" ] && grep -q "\"id\"" "$CAL/cli-list-after.json" && ! grep -qi "$(basename "$p")" "$CAL/cli-list-after.json"'

  at $((9 * 60 + 40))
  to_list; texts=$(./ui text "$(app)"); shot plans-links-after-end
  note "K15: Retro: $(records_of Retro | tr '\n' '|'); Partner sync: $(records_of "Partner sync" | tr '\n' '|')"
  verdict "K15: a link on an event with no notes goes when the event leaves Coming up" eval 'grep -q " planned [0-9A-F-]\{36\}$" <<< "$retro" && [ -z "$(records_of Retro)" ]'
  verdict "K15: a link on an event with notes stays with the notes" eval 'records_of "Partner sync" | grep -q " planned [0-9A-F-]\{36\}$" && listed "$texts" | grep -q "Partner sync"'

  at $((10 * 60 + 20))
  to_list; before=$(meetings); ./ui press "$(app)" Record 3 > /dev/null || { note "!! no Record button on the row of Record me"; shot plans-no-record; }
  question 12 && { shot plans-audio-question; allow Allow OK; }
  sleep 15; shot plans-recording
  note "K16: the records of Record me while it records: $(records_of "Record me" | tr '\n' '|'); new folders: $(comm -13 <(echo "$before") <(meetings) | tr '\n' ' ')"
  verdict "K16: the recording of the event does not keep the follow-up link" eval 'grep -q " planned [0-9A-F-]\{36\}$" <<< "$recordme" && records_of "Record me" | grep -qE " (recording|paused) -$"'
  stop_recording; sleep 4; shot plans-stopped; ./ui press "$(app)" "Keep Meeting" 3 > /dev/null
  open_event "Record me"; texts=$(./ui text "$(app)"); shot plans-recorded-row
  verdict "K4: the row of an event that recorded opens its meeting" eval 'grep -q "^\[RadioButton Transcript" <<< "$texts"'

  # More than the rows: a renamed event, a deleted event, another time zone. The notes say what the app did.
  cal_each "Vendor call" "set summary of e to \"Vendor call renamed\""
  sleep 45; to_list; ./ui press "$(app)" "Show All*" 2 > /dev/null; sleep 1; texts=$(./ui text "$(app)"); shot plans-renamed
  note "extra: after the rename, Coming up: $(upcoming "$texts" | grep -i vendor | tr '\n' '|'); records: $(records_of "Vendor call" | tr '\n' '|') / $(records_of "Vendor call renamed" | tr '\n' '|'); notes: $(tr '\n' '|' < "$v/notes.txt" 2>/dev/null)"
  cal_each "Vendor call renamed" "delete e"
  sleep 45; to_list; texts=$(./ui text "$(app)"); shot plans-deleted
  note "extra: after the delete, the plan $v: $([ -f "$v/meeting.json" ] && echo "status $(status_of "$v"), notes $(tr '\n' '|' < "$v/notes.txt")" || echo gone); the list: $(listed "$texts" | grep -i vendor | tr '\n' '|')"
  tz=$(sudo systemsetup -gettimezone 2>/dev/null | sed 's/^Time Zone: //')
  sudo systemsetup -settimezone Asia/Tokyo > /dev/null 2>&1; sleep 35; to_list; texts=$(./ui text "$(app)"); shot plans-time-zone
  note "extra: time zone $tz, then Asia/Tokyo: Coming up shows $(upcoming "$texts" | tr '\n' '|')"
  sudo systemsetup -settimezone "$tz" > /dev/null 2>&1; note "the time zone is $(sudo systemsetup -gettimezone 2>/dev/null) again"
}

# The text of a meeting of the series: the word marks the week; the last week also has an open question.
vtt_week() { # <name> <word>
  vtt "$1" "$2"
  printf '\n00:00:21.000 --> 00:00:26.000\n<v Rohan>Who owns the %s launch email? Nobody has said yet, so it stays open.\n' "$2" >> "$WAIT/$1.vtt"
}
# Link to Event on the meeting page, with the event of that week.
link_event() { # <meeting folder> <word>
  open_by_word "$2" "$1" || return 1
  ./ui click "$(app)" More 3 > /dev/null; sleep 1
  ./ui press "$(app)" "Link to Event…" 3 > /dev/null || { note "!! no Link to Event"; shot "no-link-to-event-$2"; ./ui key 53; return 1; }
  sleep 3
  ./ui press "$(app)" "*Weekly product sync*" 3 > /dev/null || { ./ui press "$(app)" "Show All of That Day" 2 > /dev/null; sleep 2; ./ui press "$(app)" "*Weekly product sync*" 3 > /dev/null; } || { note "!! no event in the Link sheet of $2"; shot "no-event-$2"; ./ui press "$(app)" Cancel 2 > /dev/null; return 1; }
  ./ui press "$(app)" Link 3 > /dev/null; sleep 2
  note "linked $2: $(python3 -I -c 'import json, sys; m = json.load(open(sys.argv[1] + "/meeting.json")); e = m.get("event") or {}; print(m["title"], m["startedAt"], "series" if e.get("seriesID") else "no series")' "$1" 2>&1)"
}
week_folder() { eval "echo \"\$W$1\""; }
week_date() { eval "echo \"\$D$1\""; }
# The event page of today's meeting of the series: its row in Coming up is the one of 30 min.
series_page() { open_event "Weekly product sync" "*, Weekly product sync, *, 30 min"; }
# The Last time card comes before the Earlier header in reading order, so only its own texts count.
last_time_is() { # <texts> <week>
  local card; card=$(awk '$0 == "Last time" {on = 1} $0 == "EARLIER IN THIS SERIES" {on = 0} on' <<< "$1")
  [ -n "$card" ] && has_day "$card" "$(week_date "$2")"
}
# The weeks that the rows of Earlier in this series show, newest first.
earlier_weeks() { # <texts>
  local rows k out=; rows=$(earlier_rows "$1")
  for k in 1 2 3 4 5 6 7; do has_day "$rows" "$(week_date "$k")" && out="$out$k"; done
  echo "$out"
}
delete_now() { # <meeting folder>: Delete Immediately in the Trash
  to_trash_list
  ./ui right "$(app)" "$(title_of "$1")" 3 > /dev/null && sleep 1 && ./ui press "$(app)" "Delete Immediately…" 3 > /dev/null || note "!! no Delete Immediately"
  sleep 1; ./ui press "$(app)" Delete 3 > /dev/null || note "!! no Delete in the question"; sleep 2; from_trash_list
}
trash_meeting() { open_by_word "$2" "$1" && menu_trash; sleep 2; } # <meeting folder> <word>

# K9 to K12, K14: a repeating event with the meetings of seven earlier weeks.
cal_series() {
  local words="osprey heron egret plover avocet curlew dunlin" k w f texts rows order
  note "=== calendar: a repeating event, Earlier in this series, Last time, follow-up links"
  cal_prepare c-base basalt || return 1
  set_reminders off
  cal_import series
  k=0
  for w in $words; do
    k=$((k + 1)); eval "D$k=$((T0 + 25 * 60 - k * 7 * 86400 + 60))"
    vtt_week "s-$w" "$w"
    SetFile -d "$(date -r "$(week_date $k)" '+%m/%d/%Y %H:%M:%S')" "$WAIT/s-$w.vtt" || note "!! SetFile did not change the date of s-$w.vtt"
    import_row "s-$w.vtt" panel; f=$(folder_of "s-$w.vtt"); eval "W$k=\$f"
    [ -d "$f" ] || { note "!! FAIL: s-$w.vtt made no meeting"; return 1; }
  done
  k=0; for w in $words; do k=$((k + 1)); wait_status "$(week_folder $k)" 600; done
  k=0; for w in $words; do k=$((k + 1)); link_event "$(week_folder $k)" "$w"; done
  clear_search

  series_page; texts=$(./ui text "$(app)"); shot series-page
  note "Earlier in this series: $(earlier_rows "$texts" | tr '\n' '|')"
  verdict "K10: Last time shows the meeting of last week, with Open Meeting, open action items and checks" eval 'last_time_is "$texts" 1 && grep -q "Open Meeting" <<< "$texts" && grep -q "Open action items" <<< "$texts" && grep -q "^\[CheckBox" <<< "$texts"'
  note "K10: open questions on the card: $(grep -A3 'Open questions' <<< "$texts" | tr '\n' '|')"
  verdict "K9: Earlier in this series shows the last 5 meetings, without the one of the Last time card" eval '[ "$(earlier_weeks "$texts")" = 23456 ] && [ "$(earlier_rows "$texts" | wc -l | tr -d " ")" = 5 ]'
  note "K10: $(./ui checkbox "$(app)" 1)"; sleep 2; shot series-checked
  verdict "K10: a check on the card writes the summary of that meeting" eval 'grep -q "^- \[x\] " "$(week_folder 1)/summary.md"'

  trash_meeting "$(week_folder 1)" osprey
  series_page; texts=$(./ui text "$(app)"); shot series-week1-trashed
  verdict "K11: a meeting in the Trash does not count: Last time shows the week before" eval 'last_time_is "$texts" 2 && [ "$(earlier_weeks "$texts")" = 34567 ]'
  restore "$(week_folder 1)"
  series_page; texts=$(./ui text "$(app)")
  verdict "K11: after Restore, Last time shows last week again" eval 'last_time_is "$texts" 1'

  ./ui click "$(app)" More 3 > /dev/null; sleep 1; ./ui press "$(app)" "Link as Follow-up…" 3 > /dev/null || note "!! no Link as Follow-up"
  sleep 2; texts=$(./ui text "$(app)"); shot series-sheet
  rows=$(grep '^\[Button Weekly product sync, ' <<< "$texts"); order=
  while IFS= read -r f; do for k in 1 2 3 4 5 6 7; do has_day "$f" "$(week_date $k)" && order="$order$k"; done; done <<< "$rows"
  note "K12: the rows of the sheet: $(tr '\n' '|' <<< "$rows")"
  verdict "K12: the sheet lists the recorded meetings before the event, newest first" eval '[ "${order:0:7}" = 1234567 ]'
  ./ui click "$(app)" "Search meetings" 3 > /dev/null; ./ui type "zzqq"; sleep 1; texts=$(./ui text "$(app)"); shot series-sheet-nothing
  verdict "K12: a title search with no match says so" eval 'grep -q "No meetings match." <<< "$texts"'
  ./ui key 0 command; ./ui type "Weekly"; sleep 1; texts=$(./ui text "$(app)")
  verdict "K12: the title search finds the meetings" eval '[ "$(grep -c "^\[Button Weekly product sync, " <<< "$texts")" -ge 7 ]'
  ./ui press "$(app)" "Weekly product sync, *$(day_us "$(week_date 4)")" 2 > /dev/null || ./ui press "$(app)" "Weekly product sync, *$(day_eu "$(week_date 4)")" 2 > /dev/null || note "!! no row of week 4"
  ./ui press "$(app)" Link 3 > /dev/null; sleep 2
  series_page; texts=$(./ui text "$(app)"); shot series-linked
  verdict "K11: the follow-up link wins over the last meeting of the series" eval 'last_time_is "$texts" 4 && [ "$(earlier_weeks "$texts")" = 12356 ]'

  trash_meeting "$(week_folder 4)" plover
  series_page; texts=$(./ui text "$(app)"); shot series-link-trashed
  verdict "K14: a link to a meeting in the Trash does not count" eval 'last_time_is "$texts" 1'
  restore "$(week_folder 4)"
  series_page; texts=$(./ui text "$(app)")
  verdict "K14: after Restore, the link counts again" eval 'last_time_is "$texts" 4'
  trash_meeting "$(week_folder 4)" plover; delete_now "$(week_folder 4)"
  series_page; texts=$(./ui text "$(app)"); shot series-link-deleted
  verdict "K14: a link to a deleted meeting counts as no link" eval '[ ! -d "$(week_folder 4)" ] && last_time_is "$texts" 1 && [ "$(earlier_weeks "$texts")" = 23567 ]'
  cal_each "Weekly product sync" "delete e"; note "after the delete of the series, Calendar holds: $(events_held)"
}

# The reminder card shows when one of its texts is on the screen.
reminder_shows() { ./ui has "$(app)" "Starts in" 0 || ./ui has "$(app)" "Starts now" 0 || ./ui has "$(app)" "Started " 0; }
wait_reminder() { # <seconds>
  local end=$(($(date +%s) + $1))
  while [ "$(date +%s)" -lt $end ]; do reminder_shows && return 0; sleep 1; done
  return 1
}
record_by_hand() { open /Applications/Suniye.app; sleep 1; ./ui press "$(app)" main-window-section-meetings 5 > /dev/null; ./ui press "$(app)" "Record Meeting" 5 > /dev/null || note "!! no Record Meeting button"; question 8 && allow Allow OK; ./ui close "$(app)" > /dev/null; }
fewwords_card() { ./ui has "$(app)" "Only a few words were recorded" 0; }
# For 6 s, with no accessibility read: the times when a menu window of the app (layer 101) is on the screen. LIFE has
# the times, GAP is "yes" when the window went away after its first sample.
menu_life() { # <label>
  local start now seen= first= gap=
  start=$(perl -MTime::HiRes=time -e 'printf "%.0f", time * 1000')
  while :; do
    now=$(perl -MTime::HiRes=time -e 'printf "%.0f", time * 1000'); [ $((now - start)) -ge 6000 ] && break
    [ -z "$first" ] && first=$(./ui windows | tr '\n' '|')
    if ./ui windows | grep -q '^Suniye, layer 101,'; then seen="$seen $((now - start))"; elif [ -n "$seen" ]; then gap=yes; fi
    sleep 0.2
  done
  LIFE=$seen; GAP=$gap
  note "$1: the menu window shows at ms:${seen:- never}${gap:+ (it went away between)}; all windows at the first look: $first"
}
# The ··· menu of the reminder card. MORE_TRIES says what opened it: a click, a second click, an accessibility press, or none.
open_more() { # <picture name> [watch: sample the menu window after each try]
  local out try
  for try in click click press; do
    [ -n "${2:-}" ] && note "$1 $try: all windows before: $(./ui windows | tr '\n' '|')"
    out=$(./ui "$try" "$(app)" More 3 2>&1); [ -n "${2:-}" ] && menu_life "$1 $try" && [ -z "$MORE_TRIES" ] && FIRST_LIFE=$LIFE FIRST_GAP=$GAP
    if ./ui has "$(app)" "Don’t Remind for This Event" 3; then MORE_TRIES="${MORE_TRIES:+$MORE_TRIES, }$try opened it"; note "$1: the menu shows after: $MORE_TRIES"; return 0; fi
    MORE_TRIES="${MORE_TRIES:+$MORE_TRIES, }$try did not"; shot "$1-no-menu"; note "!! $1: $try on More shows no menu: $(tr '\n' '|' <<< "$out")"
  done
  return 1
}

# K18 to K20, K22: the reminder card, its menu, a reminder during a recording, other cards, the call card.
cal_reminders() {
  local texts before m zoom
  note "=== calendar: reminders"
  cal_prepare c-base basalt || return 1
  set_reminders on
  cal_import reminders
  killall Safari 2>/dev/null
  open /Applications/Suniye.app; sleep 2; ./ui close "$(app)" > /dev/null

  at $((4 * 60 - 20))
  wait_reminder 60 || { note "!! no reminder for Menu check"; shot rem-none-menu; }
  shot rem-menu-card; MORE_TRIES=; FIRST_LIFE=; FIRST_GAP=; open_more rem-menu watch; texts=$(./ui text "$(app)"); shot rem-menu
  verdict "K19: a click on ··· of the reminder opens its menu" eval '[ -n "$FIRST_LIFE" ]'
  verdict "K19: the menu stays open 5 s with no answer" eval '[ -n "$FIRST_LIFE" ] && [ -z "$FIRST_GAP" ] && [ "${FIRST_LIFE##* }" -ge 5000 ]'
  verdict "K19: the menu of the reminder has Record Without Joining, Join Without Recording, Don’t Remind for This Event and Meeting Settings…" eval 'grep -q "Record Without Joining" <<< "$texts" && grep -q "Join Without Recording" <<< "$texts" && grep -q "Don’t Remind for This Event" <<< "$texts" && grep -q "Meeting Settings…" <<< "$texts"'
  ./ui press "$(app)" "Don’t Remind for This Event" 3 > /dev/null; sleep 2
  quit_app; start_app; sleep 2; ./ui close "$(app)" > /dev/null
  if wait_reminder 75; then texts=$(./ui text "$(app)"); shot rem-after-relaunch; else texts=; fi
  verdict "K19: Don’t Remind for This Event stays after a new start of the app" eval '! grep -q "Menu check" <<< "$texts"'

  at $((8 * 60 - 20))
  wait_reminder 60 || { note "!! no reminder for Join only"; shot rem-none-join; }
  # The cause check: the same first click after open -a, which brings Suniye to the front with its main window.
  open -a /Applications/Suniye.app; sleep 2
  note "K19: the front app before the click on ··· of Join only: $(lsappinfo info -only name "$(lsappinfo front)" | head -1)"
  before=$(meetings); MORE_TRIES=; FIRST_LIFE=; FIRST_GAP=; open_more rem-join watch
  note "K19: with Suniye in front, its main window key and its policy regular (open -a), the first click: the menu window at ms:${FIRST_LIFE:- never}${FIRST_GAP:+ (it went away between)}"
  ./ui press "$(app)" "Join Without Recording" 3 > /dev/null
  sleep 8; shot rem-joined; ./ui close "$(app)" > /dev/null
  note "K19: after Join Without Recording, the browser: $(pgrep -x Safari > /dev/null && echo opened || echo none); new meetings: $(comm -13 <(echo "$before") <(meetings) | tr '\n' ' ')"
  verdict "K19: Join Without Recording opens the call link and records nothing" eval 'pgrep -x Safari > /dev/null && [ "$(meetings)" = "$before" ]'
  killall Safari 2>/dev/null

  at $((11 * 60 + 10))
  play 6; record_by_hand; sleep 5; m=$(comm -13 <(echo "$before") <(meetings) | tail -1); m=$SUPPORT/meetings/$m
  note "K20: the recording by hand: $(python3 -I -c 'import json, sys; r = json.load(open(sys.argv[1] + "/meeting.json")); print(r["status"], (r.get("event") or {}).get("title"))' "$m" 2>&1)"
  at $((13 * 60 - 20))
  wait_reminder 60 || { note "!! no reminder for Keep going"; shot rem-none-keep; }
  texts=$(./ui text "$(app)"); shot rem-during-recording
  verdict "K20: during another recording the reminder says that it stops it, with Stop, Join and Record and Keep Recording and no menu" eval 'grep -q "This stops the recording of" <<< "$texts" && grep -q "Stop, Join and Record" <<< "$texts" && grep -q "Keep Recording" <<< "$texts" && ! grep -q "MenuButton More" <<< "$texts"'
  ./ui press "$(app)" "Keep Recording" 3 > /dev/null; sleep 10
  verdict "K20: Keep Recording keeps the recording" eval 'grep -qE "\"status\" *: *\"recording\"" "$m/meeting.json"'

  at $((18 * 60 - 20))
  wait_reminder 60 || { note "!! no reminder for Stop and join"; shot rem-none-stop; }
  ./ui press "$(app)" "Stop, Join and Record" 3 > /dev/null; sleep 8; shot rem-stopped-joined
  note "K20: the records of Stop and join: $(records_of "Stop and join" | tr '\n' '|')"
  kill $player 2>/dev/null; wait_status "$m" 400
  verdict "K20: the stopped meeting gets its transcript and summary" eval '[ "$(status_of "$m")" = done ] && [ -s "$m/segments.jsonl" ] && [ -s "$m/summary.md" ]'
  sleep 5; stop_recording; sleep 4; ./ui press "$(app)" "Keep Meeting" 2 > /dev/null; killall Safari 2>/dev/null

  at $((23 * 60 + 10))
  record_by_hand; sleep 4; say "Hello, can you hear me?"
  # The few-words card closes by itself after 20 s, so the recording ends 15 s before the reminder.
  at $((24 * 60 + 45)); stop_recording; sleep 5
  fewwords_card && shot rem-few-words || { note "!! no few-words card"; shot rem-no-few-words; }
  at $((25 * 60 - 20))
  wait_reminder 60 || { note "!! no reminder for After few words"; shot rem-none-few; }
  texts=$(./ui text "$(app)"); shot rem-over-few-words
  verdict "K18: the reminder takes the place of the few-words card" eval 'grep -q "After few words" <<< "$texts" && ! grep -q "Only a few words were recorded" <<< "$texts"'
  ./ui press "$(app)" "Not Now" 3 > /dev/null; sleep 3; texts=$(./ui text "$(app)"); shot rem-few-words-back
  verdict "K18: the few-words card comes back after the reminder" eval 'grep -q "Only a few words were recorded" <<< "$texts"'
  ./ui press "$(app)" "Keep Meeting" 3 > /dev/null

  at $((28 * 60 - 20))
  wait_reminder 60 && ./ui press "$(app)" "Not Now" 3 > /dev/null
  at $((30 * 60))
  ./us.zoom.xos call.wav call.wav call.wav > /dev/null 2>&1 & zoom=$!
  ./ui wait "$(app)" "Record " 25 && shot rem-call-offer || note "!! no card for the call"
  ./ui press "$(app)" Record 3 > /dev/null; question 8 && allow Allow OK
  at $((32 * 60 - 20))
  wait_reminder 60 || { note "!! no reminder for Call then"; shot rem-none-call-then; }
  kill $zoom 2>/dev/null; sleep 6; texts=$(./ui text "$(app)"); shot rem-call-ended-waits
  verdict "K18: the card of a call that ended waits while the reminder shows" eval 'grep -q "Call then" <<< "$texts" && ! grep -q "left the call\|No sound from" <<< "$texts"'
  ./ui press "$(app)" "Keep Recording" 3 > /dev/null; sleep 3; texts=$(./ui text "$(app)"); shot rem-call-ended-shows
  verdict "K18: the card of the ended call shows after the reminder" eval 'grep -q "left the call\|No sound from" <<< "$texts" && grep -q "Suniye is still recording." <<< "$texts"'
  ./ui press "$(app)" "Stop Recording" 3 > /dev/null || stop_recording; sleep 4; ./ui press "$(app)" "Keep Meeting" 2 > /dev/null

  at $((39 * 60 - 20))
  wait_reminder 60 || { note "!! no reminder for Call card"; shot rem-none-call-card; }
  shot rem-before-call; ./us.zoom.xos call.wav > /dev/null 2>&1 & zoom=$!
  ./ui wait "$(app)" "Record Call card?" 25; texts=$(./ui text "$(app)"); shot rem-call-card
  verdict "K22: the call card of the event takes the place of its reminder" eval 'grep -q "Record Call card?" <<< "$texts" && ! reminder_shows'
  ./ui press "$(app)" "Not Now" 3 > /dev/null; sleep 40; texts=$(./ui text "$(app)"); shot rem-after-call-card
  verdict "K22: the reminder does not come back" eval '! reminder_shows'
  kill $zoom 2>/dev/null

  at $((45 * 60 - 20))
  wait_reminder 60 || { note "!! no reminder for Record only"; shot rem-none-record-only; }
  killall Safari 2>/dev/null; before=$(meetings)
  MORE_TRIES=; open_more rem-record-only; ./ui press "$(app)" "Record Without Joining" 3 > /dev/null; question 8 && allow Allow OK
  sleep 8; shot rem-record-only
  verdict "K19: Record Without Joining records and opens no call link" eval '! pgrep -x Safari > /dev/null && [ "$(meetings)" != "$before" ]'
  stop_recording; sleep 4; ./ui press "$(app)" "Keep Meeting" 2 > /dev/null
}
