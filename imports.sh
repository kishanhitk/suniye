# imports.sh: the Import rows of the after-call matrix, through the Import panel with real files. fresh.sh reads this file.
# imports_files: the transcript files of rows.py, one at a time, each with its meeting or its toast.
# imports_audio: audio files that say speaks (rows 51, 52, 55, 56); the summary model downloads for row 55.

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

# Export as Markdown with the folder that the short Save panel shows; the new .md file is found by its time.
export_md() { # <meeting folder> <file>
  local after_md
  to_list; open_meeting "$1"; touch "$ROWS/export-from"
  ./ui click "$(app)" More 3; sleep 1; ./ui press "$(app)" "Export as Markdown…" 3 || { note "!! no Export as Markdown"; shot "no-export-$2"; ./ui key 53; return 1; }
  sleep 3; shot "save-panel-$2"
  ./ui press "$(app)" Save 3 || { note "!! no Save button"; panel_cancel; return 1; }
  sleep 2; ./ui press "$(app)" Replace 1
  after_md=$(find "$DESK" "$HOME/Documents" "$HOME" -maxdepth 1 -name '*.md' -newer "$ROWS/export-from" 2>/dev/null | head -1)
  [ -n "$after_md" ] || { note "!! Export wrote no file"; shot "save-nothing-$2"; panel_cancel; return 1; }
  cp "$after_md" "$ROWS/$2"; rm "$after_md"; note "Export of $(basename "$1"): $after_md, $(wc -m < "$ROWS/$2" | tr -d ' ') characters"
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


# imports_audio: rows 51, 52, 55 and 56 with audio files that say writes. Each row writes "pass" or "!!" lines.
MEMO="This is the review of the beta. We ship the beta on Friday, after the store review. Priya checks the crash reports every morning, and Rohan writes the release notes by Thursday. The price stays at thirteen dollars for the first year."

audio_file() { # <name> <seconds of the creation date in the past>: a file in $WAIT that say speaks, with that creation date
  local name=$1 ago=$2
  say -o "$ROWS/made/${name%%.*}.aiff" "$MEMO" || { note "!! say failed"; return 1; }
  case $name in
    *.m4a) afconvert -f m4af -d aac -c 2 "$ROWS/made/${name%%.*}.aiff" "$WAIT/$name" ;;
    *.mp3) afconvert -f WAVE -d LEI16@44100 "$ROWS/made/${name%%.*}.aiff" "$ROWS/made/${name%%.*}.wav" && lame --quiet "$ROWS/made/${name%%.*}.wav" "$WAIT/$name" ;;
    *.aiff) cp "$ROWS/made/${name%%.*}.aiff" "$WAIT/$name" ;;
    *.wav) afconvert -f WAVE -d LEI16@6000 "$ROWS/made/${name%%.*}.aiff" "$WAIT/$name" ;;
  esac || { note "!! no $name"; return 1; }
  SetFile -d "$(date -r $(($(date +%s) - ago)) '+%m/%d/%Y %H:%M:%S')" "$WAIT/$name" || note "!! SetFile did not change the date of $name"
  note "$name: $(afinfo "$WAIT/$name" | grep -E 'Data format|estimated duration' | tr -s ' ' | tr '\n' ' ')created $(stat -f '%SB' "$WAIT/$name")"
}

heard() { # <meeting folder>: how many of the said words the transcript holds
  python3 -I -c 'import json, re, sys
said = re.findall(r"[a-z]+", sys.argv[2].lower())
heard = set(re.findall(r"[a-z]+", " ".join(json.loads(l)["text"] for l in open(sys.argv[1] + "/segments.jsonl") if l.strip()).lower()))
print("%d of %d said words in the transcript" % (sum(w in heard for w in said), len(said)))' "$1" "$MEMO"
}

verdict() { # <row text> <test command...>: "pass" or "!!" for one check
  local what=$1; shift
  if "$@"; then note "pass $what"; else note "!! FAIL $what"; fi
}

toast_says() { grep -F "$1" <<< "$(folder_of "$2")" > /dev/null; } # <cause> <file>: its results.tsv line is a toast with the cause

imports_audio() {
  local m old file sum_before sum_after end title copies list_during list_after day=86400 temp cache
  note "=== imports: audio files"
  mkdir -p "$ROWS/made" "$DESK" "$WAIT"; : > "$ROWS/results.tsv"
  brew install lame > /dev/null 2>&1 || note "!! no lame"
  meeting_settings 's["audioRetention"] = "sevenDays"'
  audio_file r52-memo.m4a $((2 * day)); audio_file r56-old.m4a $((30 * day))
  audio_file r51-mp3.mp3 3600; audio_file r51-aiff.aiff 3600; audio_file r51-low.wav 3600
  # Silence of 4 hours and 1 minute at 8 kHz: refused before it is read.
  python3 -I -c 'import wave, sys
w = wave.open(sys.argv[1], "wb"); w.setnchannels(1); w.setsampwidth(2); w.setframerate(8000)
block = b"\0\0" * 8000 * 60
for _ in range(241): w.writeframes(block)
w.close()' "$WAIT/r51-long.wav" && note "r51-long.wav: $(afinfo "$WAIT/r51-long.wav" | grep 'estimated duration' | tr -s ' ')"

  # Row 52: the source file, the one track, and no copy of the source.
  sum_before=$(shasum -a 256 "$WAIT/r52-memo.m4a" | cut -c1-64)
  import_row r52-memo.m4a panel 300
  m=$(folder_of r52-memo.m4a)
  if [ -d "$m" ]; then
    sum_after=$(shasum -a 256 "$DESK/r52-memo.m4a" | cut -c1-64)
    verdict "52: the source file is unchanged ($sum_before, $sum_after)" [ "$sum_before" = "$sum_after" ]
    note "52: $(grep -oE '"tracks" *: *\[[^]]*\]' "$m/meeting.json"); you.wav: $(afinfo "$m/you.wav" 2>&1 | grep -E 'Data format|estimated duration' | tr -s ' ' | tr '\n' ' ')"
    verdict "52: one track, you.wav at 16000 Hz mono" eval 'afinfo "$m/you.wav" | grep -qE "1 ch, +16000 Hz" && [ "$(ls "$m" | grep -c "\.wav$")" = 1 ]'
    temp=$(getconf DARWIN_USER_TEMP_DIR); cache=$(getconf DARWIN_USER_CACHE_DIR)
    copies=$(find "$SUPPORT" "$HOME/Library/Caches/$ID" "$cache/$ID" "$temp" -type f -size "$(stat -f %z "$DESK/r52-memo.m4a")c" 2> "$ROWS/find-errors.txt")
    verdict "52: no file of the source size in the app folders (${copies:-none})" [ -z "$copies" ]
    grep -vE 'Operation not permitted|Permission denied|No such file or directory' "$ROWS/find-errors.txt" > /dev/null &&
      note "!! 52: the search for copies had other errors: $(head -3 "$ROWS/find-errors.txt" | tr '\n' ' ')"
    note "52: $(heard "$m")"
    # Row 55: the date and the title while the summary runs.
    note "55: startedAt $(grep -oE '"startedAt" *: *"[^"]*"' "$m/meeting.json"), file created $(TZ=UTC stat -f '%SB' -t '%Y-%m-%dT%H:%M:%SZ' "$DESK/r52-memo.m4a")"
    verdict "55: the date is the creation date of the file" python3 -I -c 'import json, os, sys, datetime
m = json.load(open(sys.argv[1] + "/meeting.json"))
started = datetime.datetime.fromisoformat(m["startedAt"].replace("Z", "+00:00")).timestamp()
sys.exit(abs(started - os.stat(sys.argv[2]).st_birthtime) > 2)' "$m" "$DESK/r52-memo.m4a"
    to_list; sleep 1; ./ui text "$(app)" > "$ROWS/r55-list-summarizing.txt"; shot r55-list-summarizing
    list_during=$(grep -cF ', r52-memo, ' "$ROWS/r55-list-summarizing.txt")
    verdict "55: while the summary waits ($(status_of "$m")), the list row has the file name r52-memo ($list_during)" [ "$list_during" -ge 1 ]
    open_meeting "$m"; ./ui press "$(app)" Summary 3
    if ./ui press "$(app)" "Download*" 5; then
      end=$(($(date +%s) + 1500))
      until case $(status_of "$m") in done | summaryFailed | noSpeech) true ;; *) false ;; esac; do
        [ "$(date +%s)" -lt $end ] && [ $SECONDS -lt $LIMIT ] || { note "!! 55: no summary in 25 min: $(status_of "$m")"; break; }
        sleep 5
      done
      title=$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1] + "/meeting.json"))["title"])' "$m")
      to_list; sleep 1; ./ui text "$(app)" > "$ROWS/r55-list-done.txt"; shot r55-list-done
      list_after=$(grep -cF ", $title, " "$ROWS/r55-list-done.txt")
      verdict "55: after the summary ($(status_of "$m")), the title is \"$title\", not the file name, and the list shows it ($list_after)" eval '[ "$(status_of "$m")" = done ] && [ "$title" != r52-memo ] && [ "$list_after" -ge 1 ]'
    else
      note "!! 55: no Download button"; shot r55-no-download
    fi
  fi

  # Row 56: Keep meeting audio 7 Days. The file of 30 days ago keeps no audio, the one of 2 days ago keeps it.
  import_row r56-old.m4a panel 300
  old=$(folder_of r56-old.m4a)
  if [ -d "$old" ]; then
    end=$(($(date +%s) + 60))
    while [ -f "$old/you.wav" ] && [ "$(date +%s)" -lt $end ]; do sleep 2; done
    note "56: 30 days old: $(ls "$old" | tr '\n' ' '); 2 days old: $(ls "$m" 2>/dev/null | tr '\n' ' ')"
    verdict "56: the meeting of 30 days ago has no audio after 60 s" [ ! -f "$old/you.wav" ]
    verdict "56: the meeting of 2 days ago keeps its audio" [ -f "$m/you.wav" ]
  fi

  # Row 51: MP3 and AIFF become meetings; under 8 kHz and over 4 hours are refused.
  for file in r51-mp3.mp3 r51-aiff.aiff; do
    import_row $file panel 300; m=$(folder_of $file)
    verdict "51: $file is a meeting with a transcript" eval '[ -d "$m" ] && [ -s "$m/segments.jsonl" ]'
    [ -d "$m" ] && note "51 $file: $(lines_of "$m"); $(heard "$m")"
  done
  import_row r51-low.wav panel
  verdict "51: the 6000 Hz file is refused as unreadable" toast_says "Suniye can’t read audio from this file." r51-low.wav
  import_row r51-long.wav panel
  verdict "51: the file of 4 h 1 min is refused as too long" toast_says "The file is longer than 4 hours." r51-long.wav
  cp -R "$SUPPORT/meetings" "$ROWS/meetings-audio" 2>/dev/null
}
