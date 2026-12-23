# disk.sh: the disk becomes full during a recording, and the user makes room again. fresh.sh reads this file.
# The meetings of this step are on a small disk image, so that the Mac keeps its own room.

room() { df -k "$SUPPORT/meetings" | awk 'END {print $4}'; }
files_in() { ls -l "$1" | awk 'NR > 1 {print $9, $5}' | tr '\n' ';'; }

disk() {
  local first second
  note "=== disk: the disk becomes full during a recording"
  mkdir -p "$OUT/disk"; quit_app
  mv "$SUPPORT/meetings" "$SUPPORT/meetings-before"; mkdir "$SUPPORT/meetings"
  hdiutil create -quiet -size 100m -fs APFS -volname Small small.dmg &&
    hdiutil attach -quiet -nobrowse -mountpoint "$SUPPORT/meetings" small.dmg || { note "!! no small disk"; return 1; }
  # The two tracks need 64 KB each second, so the room ends about a minute after Record.
  dd if=/dev/zero of="$SUPPORT/meetings/other.bin" bs=1024 count=$(($(room) - 4500)) 2> /dev/null
  note "the small disk has $(room) KB free"
  start_app
  call disk "by hand" 2 none 0 0
  first=$MEETING; [ -n "$first" ] || return 1
  note "$(room) KB free; the meeting has $(files_in "$first")"

  # Another recording while the disk is full.
  to_list; shot disk-list; second=$(meetings)
  ./ui press "$(app)" "Record Meeting" 5 || note "!! no Record Meeting button"
  sleep 6; shot disk-again
  note "new meetings with a full disk: $(comm -13 <(echo "$second") <(meetings) | tr '\n' ' ')"
  ./ui press "$(app)" OK 1
  [ -z "$(comm -13 <(echo "$second") <(meetings))" ] || { ./ui menu "$(app)" "Stop Recording" && sleep 5; }

  rm "$SUPPORT/meetings/other.bin"; sleep 5; note "room again: $(room) KB free"
  to_list; open_meeting "$first"; shot disk-room
  ./ui press "$(app)" "Finish Transcript" 2 || ./ui press "$(app)" "Try Again" 2 || note "no button to finish the transcript"
  sleep 3; keep disk "$first"; ./ui press "$(app)" Transcript 3; sleep 1; shot disk-finished
  quit_app; start_app; to_list; shot disk-restart-list; open_meeting "$first"; ./ui press "$(app)" Transcript 3; sleep 1; shot disk-restart
  note "after a new start: $(grep -oE '"(status|duration)" *: *"?[a-zA-Z0-9.]+' "$first/meeting.json" | tr '\n' ' '); $(lines_of "$first"); $(files_in "$first")"

  quit_app; hdiutil detach -quiet "$SUPPORT/meetings" && rmdir "$SUPPORT/meetings" && mv "$SUPPORT/meetings-before" "$SUPPORT/meetings"
  start_app
}
