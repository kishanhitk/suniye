# What event stores see after the question about the Calendar, read by fresh.sh. The probe is an app of its own.

probe_app() {
  local app=StoreProbe.app/Contents
  mkdir -p $app/MacOS
  swiftc -O -swift-version 5 -target arm64-apple-macos14.0 stores.swift -o $app/MacOS/StoreProbe
  cat > $app/Info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.suniye.storeprobe</string>
<key>CFBundleName</key><string>StoreProbe</string>
<key>CFBundleExecutable</key><string>StoreProbe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
<key>NSCalendarsFullAccessUsageDescription</key><string>The probe reads the events.</string>
</dict></plist>
PLIST
  codesign -s - --force StoreProbe.app 2>&1 | tail -1
}

# Turns on the Calendar of an app in System Settings, as a user does it.
allow_in_settings() { # <name of the app> <picture> [the answer about a new start of the app]
  local s b start=${3:-Quit & Reopen}
  open "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Calendars"
  sleep 8; s=$(pgrep -x "System Settings" | head -1); look "$2-before" "System Settings"
  ./ui press "$s" "$1_Toggle" 5 || note "!! no switch for $1"
  sleep 3; look "$2-switched" "System Settings"
  # macOS 27 asks for the new start of the app after Done, the others before it.
  for b in "Full Access" "Full Calendar Access" "$start" Done OK "$start"; do ./ui press "$s" "$b" 0 && note "pressed $b in System Settings" && sleep 2; done
  look "$2-after" "System Settings"
}

stores() {
  note "=== stores: what an event store sees after the answer"
  probe_app; mkdir -p "$OUT/stores"
  open -a Calendar; sleep 10; ./ui press "$(pgrep -x Calendar | head -1)" Continue 1
  if ! events_held | grep -q "Weekly product sync"; then
    python3 -I events.py $((($(date +%s) / 60 + 40) * 60)) > events.ics; import_events events.ics
  fi
  open -n StoreProbe.app --args "$OUT/stores/allow.txt"
  question 20 && { shot stores-question; allow "Allow Full Access" Allow OK; }
  sleep 75; pkill -x StoreProbe
  note "allow: $(grep -c . "$OUT/stores/allow.txt") lines"; tee -a "$OUT/log.txt" < "$OUT/stores/allow.txt"
  tccutil reset Calendar dev.suniye.storeprobe; sleep 1
  open -n StoreProbe.app --args "$OUT/stores/deny.txt"
  question 20 && allow "Don’t Allow"
  sleep 75; allow_in_settings StoreProbe stores-settings; sleep 40
  pgrep -x StoreProbe > /dev/null && note "the probe still runs" || note "macOS ended the probe"
  pkill -x StoreProbe; killall "System Settings"
  note "deny:"; tee -a "$OUT/log.txt" < "$OUT/stores/deny.txt"
  close_others
}
