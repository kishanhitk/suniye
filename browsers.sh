# Calls in real browsers, read by fresh.sh. The page meet.html is the call. Each browser keeps its own microphone question.

page_said() { grep -m1 " $1" page.log | cut -d' ' -f1; } # the time of the first report that starts with this text
since() { python3 -I -c 'import sys, time; print(round((float(sys.argv[2]) if len(sys.argv) > 2 else time.time()) - float(sys.argv[1]), 1))' "$@"; }
browser_pid() { pgrep -x "$1" | head -1; }

open_browser() { # <browser> <address>
  local flags="--no-first-run --no-default-browser-check --use-mock-keychain --use-fake-ui-for-media-stream --autoplay-policy=no-user-gesture-required"
  case $1 in
    "Google Chrome" | "Microsoft Edge") open -na "$1" --args --user-data-dir="$PWD/profile-${1##* }" $flags "$2" & ;;
    firefox)
      mkdir -p profile-firefox
      cat > profile-firefox/user.js <<'JS'
user_pref("media.navigator.permission.disabled", true);
user_pref("media.autoplay.default", 0);
user_pref("browser.aboutwelcome.enabled", false);
user_pref("browser.preonboarding.enabled", false);
user_pref("browser.shell.checkDefaultBrowser", false);
user_pref("datareporting.policy.dataSubmissionEnabled", false);
user_pref("toolkit.telemetry.reportingpolicy.firstRun", false);
user_pref("app.update.enabled", false);
JS
      open -na Firefox --args -no-remote -profile "$PWD/profile-firefox" "$2" & ;;
    Safari) open -a Safari "$2" & ;;
  esac
}
close_browser() { # <browser>
  local p _; p=$(browser_pid "$1"); [ -n "$p" ] || return 0
  kill "$p"; for _ in $(seq 20); do kill -0 "$p" 2>/dev/null || return 0; sleep 0.5; done
  kill -9 "$p"
}

# Safari takes the microphone only from a page with a certificate that the Mac trusts.
trust_page() {
  cat > page.cnf <<'CNF'
[req]
distinguished_name = name
x509_extensions = page
prompt = no
[name]
CN = localhost
[page]
subjectAltName = DNS:localhost
basicConstraints = critical, CA:TRUE
extendedKeyUsage = serverAuth
CNF
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 30 -config page.cnf -keyout page.key -out page.pem 2> /dev/null
  sudo security authorizationdb write com.apple.trust-settings.admin allow 2> /dev/null
  sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain page.pem
  note "the certificate of the page: status $?"
  python3 page.py 8443 page.log page.pem page.key & servers="$servers $!"
}

# macOS has no dialog for this permission, only System Settings. The row of bash shows the form that this macOS wants.
allow_accessibility() {
  local db="/Library/Application Support/com.apple.TCC/TCC.db" columns
  columns=$(sudo sqlite3 "$db" "SELECT group_concat(CASE name WHEN 'client' THEN '''$ID''' WHEN 'client_type' THEN '0' WHEN 'csreq' THEN 'NULL' ELSE name END, ', ') FROM pragma_table_info('access');")
  sudo sqlite3 "$db" "INSERT OR REPLACE INTO access SELECT $columns FROM access WHERE service = 'kTCCServiceAccessibility' AND client = '/bin/bash' LIMIT 1;"
  sudo killall tccd; sleep 1; quit_app; start_app
  note "Accessibility of Suniye: $(sudo sqlite3 "$db" "SELECT auth_value FROM access WHERE service = 'kTCCServiceAccessibility' AND client = '$ID';") (2 is yes)"
}

# One call in a browser, recorded from its card. It waits for the card about the microphone when a second is given.
browser() { # <name> <browser> <parameters of the page> [<seconds of the call in which that card can come>]
  local name=$1 which=$2 address="http://localhost:8000/meet.html?$3" cards=${4:-} before joined recorded end at seen=
  note "=== $name: a call in $which, the page gets \"$3\""
  mkdir -p "$OUT/$name"; before=$(meetings); : > page.log
  open /Applications/Suniye.app; sleep 1; ./ui press "$(app)" main-window-section-meetings 5; sleep 1; ./ui close "$(app)"
  open_browser "$which" "$address"
  # macOS asks for the microphone of the browser, and Safari asks for the site too.
  end=$(($(date +%s) + 60))
  until [ -n "$(page_said joined)" ] || [ "$(date +%s)" -ge $end ]; do
    if [ -n "$(questions)" ]; then note "macOS asks: $(questions | grep -v -- '--- window' | tr '\n' '|')"; shot "$name-question"; answer Allow; fi
    [ "$which" = Safari ] && ./ui press "$(browser_pid Safari)" Allow 0 && note "Safari asked for the site"
    if [ "$which" = Safari ] && [ -n "$(page_said failed)" ] && [ "${address%%:*}" = http ]; then
      note "!! $(tail -1 page.log)"; address="https://localhost:8443/meet.html?$3"; [ -f page.pem ] || trust_page
      : > page.log; open_browser "$which" "$address"; end=$(($(date +%s) + 60))
    fi
    sleep 0.5
  done
  note "the page: $(cut -d' ' -f2- page.log | tr '\n' '|')"
  joined=$(page_said joined)
  [ -n "$joined" ] || { note "!! no call in $which"; shot "$name-no-call"; cp page.log "$OUT/$name/"; close_browser "$which"; return 1; }
  note "windows of $which: $(./ui titles "$(browser_pid "$which")" | tr '\n' '|')"
  if ./ui wait "$(app)" "Record this" 40; then
    note "the card came $(since "$joined") s after the page had the microphone"; shot "$name-card"
  else
    note "!! no card in 40 s"; shot "$name-no-card"
  fi
  ./ui press "$(app)" Record 3 || { ./ui menu "$(app)" "Record Meeting"; note "recorded from the menu bar"; }
  recorded=$(date +%s)
  # At the first recording macOS asks for the system audio, and it can still ask something for the browser.
  while question 5; do shot "$name-asks"; answer Allow; done
  ./ui menu "$(app)" "Open Meeting Notes"; sleep 1; ./ui press "$(app)" Transcript 3; shot "$name-recording"
  end=$(($(date +%s) + 420))
  until [ -n "$(page_said left)" ] || [ "$(date +%s)" -ge $end ]; do
    at=$(($(date +%s) - recorded)); ./ui text "$(app)" > "$OUT/$name/live-$(printf '%03d' $at).txt"
    if [ -n "$cards" ] && [ -z "$seen" ]; then
      if ./ui has "$(app)" "Switched to"; then
        seen=switched; note "$at s after Record: a card says that the microphone changed"; shot "$name-switched"
      elif ./ui has "$(app)" "No sound from BlackHole"; then
        seen=offered; note "$at s after Record: a card offers the other microphone"; shot "$name-offer"
        ./ui press "$(app)" Switch 3 || note "!! no Switch button"
        sleep 2; shot "$name-after-switch"
      fi
    fi
    sleep 2
  done
  [ -n "$cards" ] && [ -z "$seen" ] && note "!! no card about the microphone"
  note "the page: $(cut -d' ' -f2- page.log | tr '\n' '|')"
  if ./ui wait "$(app)" "left the call" 20; then
    note "the end of the call showed $(since "$(page_said left)") s after the page left"; shot "$name-left"
  else
    note "!! no card at the end of the call"; shot "$name-no-end"
  fi
  MEETING=$(comm -13 <(echo "$before") <(meetings) | tail -1)
  [ -n "$MEETING" ] || { note "!! no new meeting"; close_browser "$which"; return 1; }
  MEETING=$SUPPORT/meetings/$MEETING
  python3 -I levels.py "$MEETING" > "$OUT/$name/levels.txt" 2>&1; note "$(tail -2 "$OUT/$name/levels.txt" | tr '\n' ';')"
  ./ui press "$(app)" "Stop Recording" 3 || stop_recording
  sleep 2; keep "$name" "$MEETING"; cp page.log "$OUT/$name/"
  shot "$name-page"
  close_browser "$which"; sleep 2
}

browsers() {
  local servers noise
  note "browsers: $(for a in "Google Chrome" "Microsoft Edge" Firefox Safari; do echo "$a $(defaults read "/Applications/$a.app/Contents/Info" CFBundleShortVersionString 2>&1 | tail -1)"; done | tr '\n' ';')"
  # The user has opened each browser before. Else macOS asks if the download may open, and the browser waits.
  local a; for a in "Google Chrome" "Microsoft Edge" Firefox; do
    xattr -p com.apple.quarantine "/Applications/$a.app" > /dev/null 2>&1 && { sudo xattr -dr com.apple.quarantine "/Applications/$a.app"; note "$a had the mark of a download"; }
  done
  python3 page.py 8000 page.log & servers=$!
  # A new user has not given the Accessibility permission, so Suniye cannot read the title of the window.
  browser chrome-new "Google Chrome" ""
  allow_accessibility
  browser edge "Microsoft Edge" ""
  browser firefox firefox ""
  browser safari Safari ""
  # Suniye records the default microphone, and the call uses another one.
  SwitchAudioSource -t input -s "BlackHole 16ch"; note "$(./device)"
  ./noise "BlackHole 16ch" & noise=$!
  browser chrome-other-microphone "Google Chrome" "mic=BlackHole%202ch&times=3" yes
  kill $noise
  browser edge-switch "Microsoft Edge" "switch=BlackHole%202ch&at=30&times=3" yes
  SwitchAudioSource -t input -s "BlackHole 2ch"
  kill $servers
}
