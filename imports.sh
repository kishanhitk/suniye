# imports.sh: the Import rows of the after-call matrix, through the Import panel with real files. fresh.sh reads this file.
# imports_files: the transcript files of rows.py, one at a time, each with its meeting or its toast.

ROWS=$OUT/rows
WAIT=$HOME/import-wait
ON_DESK=

# Changes the meeting settings while the app is not running: <python statement on the dict s>.
meeting_settings() {
  quit_app
  defaults export $ID - > settings.plist || { note "!! no settings to export"; return 1; }
  python3 -I -c 'import json, plistlib, sys
p = plistlib.load(open(sys.argv[1], "rb"))
s = json.loads(p.get("dev.suniye.meeting.settings", b"{}"))
exec(sys.argv[2])
p["dev.suniye.meeting.settings"] = json.dumps(s).encode()
plistlib.dump(p, open(sys.argv[1], "wb"))
print(json.dumps(s, sort_keys=True))' settings.plist "$1" > settings.json || { note "!! the settings did not change"; return 1; }
  defaults import $ID settings.plist && note "meeting settings: $(cat settings.json)"
  start_app
}

# The Import panel with the one file on the Desktop, up to the click on Open. A toast shows for 5 s, so the caller reads
# at once. A file waits in $WAIT until its import: with many files on the Desktop, the panel shows only some of them.
# The file of the import before leaves the Desktop now, because a meeting can still read its audio file after it shows.
panel_open() { # <file name in $WAIT>
  mkdir -p "$WAIT/done"
  [ -z "$ON_DESK" ] || mv "$DESK/$ON_DESK" "$WAIT/done/" || note "!! $ON_DESK did not leave the Desktop"
  mv "$WAIT/$1" "$DESK/" || { note "!! $1 is not in $WAIT"; return 1; }
  ON_DESK=$1
  to_list; ./ui press "$(app)" "Import…" 3 || { note "!! no Import button"; return 1; }
  sleep 3; ./ui left "$(app)" Desktop 5 > /dev/null || { note "!! no Desktop in the panel"; shot "panel-no-desktop"; panel_cancel; return 1; }
  sleep 2; ./ui click "$(app)" "${1%%.*}*" 5 || { note "!! no $1 in the panel"; shot "panel-no-$1"; panel_cancel; return 1; }
  sleep 1; ./ui click "$(app)" Open 3 || { note "!! no Open button for $1"; shot "panel-no-open-$1"; panel_cancel; return 1; }
}

# An open panel blocks every later step, so a failed step closes it.
panel_cancel() {
  ./ui click "$(app)" Cancel 3 > /dev/null || ./ui key 53
  sleep 1; ./ui has "$(app)" "New Folder" 1 && note "!! the panel is still open after Cancel"
}

# A drop of a file from a Finder window on the Meetings page.
drop_file() { # <file name in the folder drop>
  close_others; to_list; open drop; sleep 3
  local finder; finder=$(pgrep -x Finder)
  ./ui window "$finder" 0 30 380 300 > /dev/null; ./ui window "$(app)" 390 40 780 620 > /dev/null
  note "$(./ui drag "$finder" "${1%%.*}" "$(app)" 2>&1 | tail -1)"
}

# The meeting or the toast of one import, as a line of results.tsv.
import_row() { # <file name> <panel|drop> [seconds to wait for the meeting]
  local file=$1 from end new texts toast= shown=
  before=$(meetings)
  if [ "$2" = drop ]; then drop_file "$file"; else panel_open "$file" || { printf '%s\tnone\n' "$file" >> "$ROWS/results.tsv"; return 1; }; fi
  from=$(date +%s); end=$((from + ${3:-60}))
  while [ "$(date +%s)" -lt $end ]; do
    new=$(new_meeting)
    [ -n "$new" ] && break
    texts=$(./ui text "$(app)" 2>/dev/null)
    toast=$(echo "$texts" | grep -A2 "Couldn’t import “${file}”" | tr '\n' ' ')
    [ -n "$toast" ] && break
    if [ -z "$shown" ] && [ $(($(date +%s) - from)) -ge 1 ]; then
      shown=yes; echo "$texts" | grep -q 'New Folder' && note "!! the panel is still open after Open"
    fi
    sleep 0.3
  done
  if [ -n "$new" ]; then
    # The import is done when the record has its lines.
    sleep 2; printf '%s\t%s\n' "$file" "$SUPPORT/meetings/$new" >> "$ROWS/results.tsv"
    note "$file: meeting $new, $(lines_of "$SUPPORT/meetings/$new")"
  elif [ -n "$toast" ]; then
    shot "toast-$file"; printf '%s\ttoast:%s\n' "$file" "$toast" >> "$ROWS/results.tsv"; note "$file: toast: $toast"
  else
    shot "nothing-$file"; printf '%s\tnone\n' "$file" >> "$ROWS/results.tsv"; note "!! $file: no meeting and no toast in ${3:-60} s"
  fi
}

copy_tab() { # <meeting folder> <file>: the text of Copy Transcript
  to_list; open_meeting "$1"; ./ui press "$(app)" Transcript 3; sleep 1
  printf 'nothing' | pbcopy; ./ui press "$(app)" "Copy Transcript" 3 || note "!! no Copy Transcript"; sleep 1; pbpaste > "$ROWS/$2"
  note "Copy Transcript of $(basename "$1"): $(wc -m < "$ROWS/$2" | tr -d ' ') characters"
}

export_md() { # <meeting folder> <file>: Export as Markdown to the Desktop
  local before_md after_md
  to_list; open_meeting "$1"; before_md=$(ls "$DESK"/*.md 2>/dev/null)
  ./ui click "$(app)" More 3; sleep 1; ./ui press "$(app)" "Export as Markdown…" 3 || { note "!! no Export as Markdown"; shot "no-export-$2"; ./ui key 53; return 1; }
  sleep 3; shot "save-panel-$2"; ./ui left "$(app)" Desktop 5 > /dev/null || note "!! no Desktop in the save panel"
  sleep 2; ./ui click "$(app)" Save 3 || { note "!! no Save button"; shot "save-no-button-$2"; return 1; }
  sleep 2; ./ui press "$(app)" Replace 1
  after_md=$(comm -13 <(echo "$before_md") <(ls "$DESK"/*.md 2>/dev/null) | head -1)
  [ -n "$after_md" ] || { note "!! Export wrote no file on the Desktop"; shot "save-nothing-$2"; return 1; }
  cp "$after_md" "$ROWS/$2"; note "Export of $(basename "$1"): $(basename "$after_md"), $(wc -m < "$ROWS/$2" | tr -d ' ') characters"
}

folder_of() { awk -F'\t' -v f="$1" '$1 == f {print $2}' "$ROWS/results.tsv"; }

imports_files() {
  local file how m
  note "=== imports: transcript files"
  mkdir -p "$ROWS" "$DESK" "$WAIT" drop; : > "$ROWS/results.tsv"
  python3 -I rows.py "$ROWS/made" > /dev/null || { note "!! rows.py failed"; return 1; }
  cp "$ROWS/made/expect.json" "$ROWS/"
  for file in $(python3 -I -c 'import json, sys; print(" ".join(f["file"] for f in json.load(open(sys.argv[1]))))' "$ROWS/expect.json"); do
    case $(python3 -I -c 'import json, sys; print(next(f["how"] for f in json.load(open(sys.argv[1])) if f["file"] == sys.argv[2]))' "$ROWS/expect.json" "$file") in
      drop) cp "$ROWS/made/$file" drop/ ;;
      *) cp "$ROWS/made/$file" "$WAIT/" ;;
    esac
  done
  SetFile -d "$(date -v-400d '+%m/%d/%Y 10:00:00')" "$WAIT/r57-old.txt" || note "!! SetFile did not change the creation date"
  note "r57-old.txt: created $(stat -f '%SB' "$WAIT/r57-old.txt")"
  meeting_settings 's["transcriptRetention"] = "sevenDays"'

  # A toast first: can the texts of the app show it?
  import_row r78-latin1.txt panel
  for file in $(python3 -I -c 'import json, sys; print(" ".join(f["file"] + ":" + f["how"] for f in json.load(open(sys.argv[1])) if f["file"] != "r78-latin1.txt"))' "$ROWS/expect.json"); do
    how=${file##*:}; file=${file%:*}
    import_row "$file" "$how"
  done

  # Row 57: the old file keeps its transcript after a new start.
  quit_app; start_app; sleep 5
  m=$(folder_of r57-old.txt)
  [ -d "$m" ] && note "57 after a new start: $(lines_of "$m"); $(grep -oE '"transcript(WrittenAt|DeletedAt)" *: *"[^"]*"' "$m/meeting.json" | tr '\n' ' ')"

  # Row 76: no player, no Transcribe Again, no transcript model.
  m=$(folder_of r65-cues.vtt)
  if [ -d "$m" ]; then
    to_list; open_meeting "$m"; ./ui press "$(app)" Transcript 3; sleep 1; shot r76-transcript; ./ui text "$(app)" > "$ROWS/r76-transcript.txt"
    ./ui click "$(app)" More 3; sleep 1; shot r76-more; ./ui text "$(app)" > "$ROWS/r76-more.txt"; ./ui key 53; sleep 1
  fi

  # Rows 73 and 75: Copy and Export.
  for file in r73-ends.vtt r65-cues.vtt r71-unnamed.txt; do
    m=$(folder_of $file); [ -d "$m" ] || continue
    copy_tab "$m" "copy-${file%%.*}.txt"; export_md "$m" "export-${file%%.*}.md"
  done

  cp "$SUPPORT/logs/app.log" "$ROWS/app.log"
  python3 -I check_rows.py "$ROWS/expect.json" "$ROWS/results.tsv" > "$ROWS/check.txt" 2>&1
  while IFS= read -r line; do note "$line"; done < "$ROWS/check.txt"
  for file in "$ROWS"/copy-*.txt "$ROWS"/export-*.md; do
    [ -f "$file" ] && note "$(basename "$file"): Priya $(grep -c Priya "$file"), Rohan $(grep -c Rohan "$file"), Marta $(grep -c Marta "$file"), Speaker $(grep -c Speaker "$file"), Them $(grep -c Them "$file")"
  done
  cp -R "$SUPPORT/meetings" "$ROWS/meetings" 2>/dev/null
}
