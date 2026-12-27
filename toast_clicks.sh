# toast_clicks.sh: a real click on a button of the notice toast while Calendar is in front. Does the click bring Suniye to
# the front? Undo (Moved to Trash) and Restart Call Audio (Call audio stopped) must not; Open Meeting (No sound from the
# call) must. fresh.sh reads this file after card_menus.sh (front_app) and edit.sh, imports.sh, ask_calls.sh.

# Calendar in front, then one real click on the button of the toast: a status bar window (layer 25) that is not the
# 736 x 380 panel of the pill. TOAST_BUTTON, TOAST_OUT, FRONT_BEFORE and FRONT_AFTER come back.
toast_click() { # <label> <button>
  local _
  open -a Calendar
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ "$(front_app)" = Calendar ] && break; sleep 0.2; done
  FRONT_BEFORE=$(front_app)
  TOAST_BUTTON=$2; TOAST_OUT=$(./ui click "$(app)" "$2" 2 2>&1); sleep 1; FRONT_AFTER=$(front_app)
  shot "$1"
  note "$1: front app before the click $FRONT_BEFORE, after $FRONT_AFTER; the click: $(tr '\n' '|' <<< "$TOAST_OUT")"
  verdict "$1: the click goes to $2 of Suniye while Calendar is in front" eval '[ "$FRONT_BEFORE" = Calendar ] && grep -q "the element there: Suniye" <<< "$TOAST_OUT" && grep -q "clicked $TOAST_BUTTON" <<< "$TOAST_OUT" && grep -m1 "a window there" <<< "$TOAST_OUT" | grep -q "Suniye, layer 25," && ! grep -m1 "a window there" <<< "$TOAST_OUT" | grep -q "736 x 380"'
}
restarts() { grep -c 'meeting recorder restarts the call track' "$SUPPORT/logs/app.log"; }
# A call of the fake Zoom with its output on for the whole file; Record Automatically records it. MEETING is its meeting.
silent_call() { # <name> <wav>
  local before _; before=$(meetings)
  ./us.zoom.xos "$2" > zoom.out 2>&1 & ZOOM=$!
  question 8 && allow Allow OK
  MEETING=; for _ in $(seq 30); do MEETING=$(comm -13 <(echo "$before") <(meetings) | tail -1); [ -n "$MEETING" ] && break; sleep 1; done
  [ -n "$MEETING" ] || { note "!! $1: no recording started"; shot "$1-no-recording"; kill $ZOOM 2>/dev/null; return 1; }
  MEETING=$SUPPORT/meetings/$MEETING; note "$1: the recording $(basename "$MEETING") started"
  ./ui close "$(app)" > /dev/null; open -a Calendar
}
end_call() { kill $ZOOM 2>/dev/null; sleep 2; stop_recording; sleep 4; ./ui press "$(app)" "Keep Meeting" 2 > /dev/null; sleep 2; }

toast_clicks() {
  local a i n
  note "=== toast clicks: a real click on a button of the toast while Calendar is in front"
  mkdir -p "$ROWS" "$DESK" "$WAIT" "$CAL"; : > "$ROWS/results.tsv"
  card_setup

  # Undo of Moved to Trash, 3 times on one meeting.
  vtt t-quarry quarry
  open /Applications/Suniye.app; sleep 1; to_list
  import_row t-quarry.vtt panel; a=$(folder_of t-quarry.vtt)
  if [ -d "$a" ]; then
    for i in 1 2 3; do
      page "$a" Notes
      menu_trash > /dev/null || note "!! undo-$i: no Move to Trash"
      ./ui wait "$(app)" "Moved to Trash" 3 > /dev/null || note "!! undo-$i: no toast"
      toast_click "undo-$i" Undo
      verdict "undo-$i: Suniye does not come to the front" eval '[ "$FRONT_AFTER" = "$FRONT_BEFORE" ]'
      sleep 2
      verdict "undo-$i: Undo takes the meeting out of the Trash" eval '! in_trash "$a"'
      in_trash "$a" && restore "$a"
    done
  else
    note "!! FAIL: t-quarry.vtt made no meeting"
  fi

  # The sound of a call, then silence with the output on: the toast comes after each 120 s of silence. The line starts
  # at 20 s: the call track starts after the call (2 s) and after the System Audio question of the first call.
  say -o "$CAL/toast-line.wav" --file-format=WAVE --data-format=LEI16@22050 "We ship the Android release on Thursday."
  python3 -I -c 'import sys, wave
src = wave.open(sys.argv[1]); p = src.getparams(); frames = src.readframes(p.nframes); src.close()
pad = lambda s: b"\0" * (int(s * p.framerate) * p.sampwidth * p.nchannels)
out = wave.open(sys.argv[2], "wb"); out.setparams(p); out.writeframes(pad(20) + frames + pad(450)); out.close()
out = wave.open(sys.argv[3], "wb"); out.setparams(p); out.writeframes(pad(170)); out.close()' "$CAL/toast-line.wav" "$CAL/toast-stops.wav" "$CAL/toast-quiet.wav"
  note "toast-stops.wav: $(afinfo "$CAL/toast-stops.wav" | awk '/estimated duration/ {print $3}') s, toast-quiet.wav: $(afinfo "$CAL/toast-quiet.wav" | awk '/estimated duration/ {print $3}') s"
  meeting_settings 's["callStartAction"] = "recordAutomatically"'

  # Restart Call Audio, 3 times in one call.
  if silent_call restart "$CAL/toast-stops.wav"; then
    for i in 1 2 3; do
      ./ui wait "$(app)" "Call audio stopped" 170 > /dev/null || { note "!! restart-$i: no Call audio stopped toast"; shot "restart-$i-no-toast"; break; }
      n=$(restarts)
      toast_click "restart-$i" "Restart Call Audio"
      verdict "restart-$i: Suniye does not come to the front" eval '[ "$FRONT_AFTER" = "$FRONT_BEFORE" ]'
      verdict "restart-$i: the call track restarts" eval '[ "$(restarts)" -gt "$n" ]'
      # With no restart the silence is not reported again: restart from the banner of the page, then close the page.
      if [ "$(restarts)" -le "$n" ]; then
        ./ui menu "$(app)" "Open Meeting Notes" > /dev/null; sleep 1
        ./ui press "$(app)" "Restart Call Audio" 3 > /dev/null || note "!! restart-$i: no Restart Call Audio on the page"
        ./ui close "$(app)" > /dev/null; open -a Calendar
      fi
    done
    end_call
  fi

  # Open Meeting of No sound from the call must bring Suniye to the front with the meeting.
  if silent_call quiet "$CAL/toast-quiet.wav"; then
    if ./ui wait "$(app)" "No sound from the call" 170 > /dev/null; then
      toast_click open-meeting "Open Meeting"
      verdict "open-meeting: Suniye comes to the front" eval '[ "$FRONT_AFTER" = Suniye ]'
      verdict "open-meeting: the page of the meeting shows" eval './ui has "$(app)" "No sound from the call for" 0'
    else
      note "!! open-meeting: no No sound from the call toast"; shot open-meeting-no-toast
    fi
    end_call
  fi
  meeting_settings 's["callStartAction"] = "ask"'
  cp "$SUPPORT/logs/app.log" "$OUT/app.log" 2>/dev/null
}
