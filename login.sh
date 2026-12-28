# login.sh: the switch "Launch at login" in Settings, General, and what macOS knows about it. fresh.sh reads this file.

general_page() { ./ui press "$(app)" main-window-section-settings 5; sleep 1; ./ui press "$(app)" settings-pane-general 3; sleep 1; }
login_state() { # <name>: the switch with the text below it, and the entry of the app in the list of macOS
  note "$1, the app: $(./ui text "$(app)" | grep -A1 'CheckBox Launch at login' | tr '\n' ' ')"
  sudo sfltool dumpbtm > "$OUT/login-$1.txt" 2>&1
  note "$1, macOS: $(grep -i -B8 -A8 "Identifier:.*$ID" "$OUT/login-$1.txt" | grep -E 'Type:|Disposition:|Identifier:' | sort -u | tr -s ' \t\n' ' ')"
}
login_switch() { ./ui press "$(app)" "Launch at login" 5 || note "!! the switch does not react"; sleep 3; }

login() {
  note "=== login: the switch Launch at login"
  general_page; shot login-before; login_state before
  login_switch; question 5 && shot login-question
  shot login-on; login_state on
  quit_app; start_app; general_page; shot login-on-later; login_state on-later
  open "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"; sleep 8; look login-items "System Settings"; close_others
  open /Applications/Suniye.app; sleep 1; general_page
  login_switch; shot login-off; login_state off
  quit_app; start_app; general_page; shot login-off-later; login_state off-later
  note "log: $(grep -i 'launch at login' "$SUPPORT/logs/app.log" | tail -3 | tr '\n' '|')"
}
