# card_menus.sh: the ··· menu of the call offer card and of the reminder card, at the first real click while Calendar is
# in front. fresh.sh reads this file after calendar_rows.sh (menu_life, reminder_shows, wait_reminder, at, cal_import).

# macOS 26 prints "LSDisplayName"="Calendar", macOS 27 prints "Calendar" ASN:0x0-0x3f03f: (in front).
front_app() { lsappinfo info -only name "$(lsappinfo front)" | head -1 | sed -E 's/^"LSDisplayName"="(.*)"$/\1/; s/^"([^"]*)" ASN:.*/\1/'; }
# One real click on More with Calendar in front. FIRST_LIFE and FIRST_GAP come from menu_life; MENU_TEXT is read after.
first_menu() { # <label>
  local out
  open -a Calendar; sleep 2; FRONT_BEFORE=$(front_app)
  out=$(./ui click "$(app)" More 3 2>&1); menu_life "$1 first click"; FRONT_AFTER=$(front_app)
  FIRST_LIFE=$LIFE FIRST_GAP=$GAP
  MENU_TEXT=$(./ui text "$(app)"); shot "$1-menu"; CLICK_OUT=$out
  note "$1: front app before the click $FRONT_BEFORE, after $FRONT_AFTER; the click: $(tr '\n' '|' <<< "$out")"
}
menu_verdicts() { # <label> <item>...
  local label=$1 item; shift
  verdict "$label: the click goes to More of Suniye while Calendar is in front" eval '[ "$FRONT_BEFORE" = Calendar ] && grep -q "the element there: Suniye" <<< "$CLICK_OUT" && grep -q "clicked More" <<< "$CLICK_OUT"'
  verdict "$label: the first click on ··· shows a menu" eval '[ -n "$FIRST_LIFE" ]'
  verdict "$label: the first click on ··· opens a menu that stays 5 s" eval '[ -n "$FIRST_LIFE" ] && [ -z "$FIRST_GAP" ] && [ "${FIRST_LIFE##* }" -ge 5000 ]'
  verdict "$label: Suniye does not come to the front" eval '[ "$FRONT_AFTER" = "$FRONT_BEFORE" ]'
  for item in "$@"; do verdict "$label: the menu has $item" eval 'grep -qF "$item" <<< "$MENU_TEXT"'; done
}

close_reminder() { reminder_shows && { note "!! the reminder card is still up: Not Now"; ./ui press "$(app)" "Not Now" 2 > /dev/null; sleep 2; }; return 0; }

# Calendar's first run, then Suniye with no window.
card_setup() {
  local cal
  printf '0.0.0.0 us02web.zoom.us\n' | sudo tee -a /etc/hosts > /dev/null
  mkdir -p "$CAL"
  open -a Calendar; sleep 10; cal=$(pgrep -x Calendar | head -1)
  [ -z "$(questions)" ] || allow "Don’t Allow" "Not Now" OK
  ./ui press "$cal" Continue 1 > /dev/null; sleep 1
  open /Applications/Suniye.app; sleep 1; to_list; ./ui close "$(app)" > /dev/null
}

# The call offer card of a new fake call: no calendar yet, so the card names the call app.
offer_try() { # <label>
  local zoom
  ./us.zoom.xos call.wav call.wav call.wav > zoom.out 2>&1 & zoom=$!
  question 4 && allow Allow OK
  ./ui wait "$(app)" "is using the microphone." 25 || { note "!! $1: no card for the call"; kill $zoom 2>/dev/null; sleep 6; return; }
  shot "card-$1"
  first_menu "$1"
  menu_verdicts "$1" "Never Ask for Zoom" "Meeting Settings…"
  ./ui key 53; sleep 1; ./ui press "$(app)" "Not Now" 2 > /dev/null; sleep 2
  verdict "$1: Not Now closes the card" eval '! ./ui has "$(app)" "is using the microphone." 0'
  kill $zoom 2>/dev/null; sleep 6
}

# The offer card 5 times, each with a new call.
offer_repeat() {
  local i
  note "=== offer repeat: the first click on ··· of the offer card, 5 calls"
  card_setup
  for i in 1 2 3 4 5; do offer_try "offer-$i"; done
}

card_menus() {
  local before
  note "=== card menus: the first click on ··· of a card"
  card_setup
  offer_try offer

  # The reminder card.
  to_list; ./ui press "$(app)" "Connect Calendar" 5 > /dev/null || note "!! no Connect Calendar button"
  question 20 && allow "Allow Full Access" Allow OK
  set_reminders on
  cal_import cards
  killall Safari 2>/dev/null
  open /Applications/Suniye.app; sleep 2; ./ui close "$(app)" > /dev/null

  at $((2 * 60 - 20))
  wait_reminder 60 || note "!! no reminder for Menu check"
  shot card-reminder
  first_menu reminder
  menu_verdicts reminder "Record Without Joining" "Join Without Recording" "Don’t Remind for This Event" "Meeting Settings…"
  ./ui press "$(app)" "Don’t Remind for This Event" 3 > /dev/null; sleep 2
  verdict "reminder: Don’t Remind for This Event closes the card" eval '! reminder_shows'
  close_reminder

  at $((5 * 60 - 20))
  wait_reminder 60 || note "!! no reminder for Join only"
  first_menu reminder-join
  menu_verdicts reminder-join "Join Without Recording"
  before=$(meetings); ./ui press "$(app)" "Join Without Recording" 3 > /dev/null; sleep 8; shot card-joined
  verdict "reminder: Join Without Recording opens the call link and records nothing" eval 'pgrep -x Safari > /dev/null && [ "$(meetings)" = "$before" ]'
  killall Safari 2>/dev/null; close_reminder

  at $((8 * 60 - 20))
  wait_reminder 60 || note "!! no reminder for Record only"
  first_menu reminder-record
  menu_verdicts reminder-record "Record Without Joining"
  before=$(meetings); ./ui press "$(app)" "Record Without Joining" 3 > /dev/null; question 8 && allow Allow OK
  sleep 8; shot card-recording
  verdict "reminder: Record Without Joining records and opens no call link" eval '! pgrep -x Safari > /dev/null && [ "$(meetings)" != "$before" ]'
  close_reminder; stop_recording; sleep 4; ./ui press "$(app)" "Keep Meeting" 2 > /dev/null
}
