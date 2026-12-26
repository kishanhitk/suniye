# imports.sh: the Import rows of the after-call matrix, through the Import panel with real files. fresh.sh reads this file.
# imports_files: the transcript files of rows.py, one at a time, each with its meeting or its toast.
# imports_audio: audio files that say speaks (rows 51, 52, 55, 56); the summary model downloads for row 55.
# imports_card: the import cards, Cancel and the toasts (rows 53, 54, 58). imports_mdcopy: the Markdown copy (row 75).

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
  sleep 1; shot "panel-$1"
  ./ui click "$(app)" Open 3 || { note "!! no Open button for $1"; shot "panel-no-open-$1"; panel_cancel; return 1; }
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
heard = set(re.findall(r"[a-z]+", " ".join(seg["text"] for r in map(json.loads, filter(str.strip, open(sys.argv[1] + "/segments.jsonl", encoding="utf-8"))) for seg in (r if isinstance(r, list) else [r])).lower()))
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
  silence "$WAIT/r51-long.wav" 241 && note "r51-long.wav: $(afinfo "$WAIT/r51-long.wav" | grep 'estimated duration' | tr -s ' ')"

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

  wait_summary "$old"
  audio_row51
  cp -R "$SUPPORT/meetings" "$ROWS/meetings-audio" 2>/dev/null
}

wait_summary() { # <meeting folder>: up to 10 min, until its summary ends, so that no model runs during the next panel clicks
  local end=$(($(date +%s) + 600))
  [ -d "$1" ] && [ -z "${NO_SUMMARY_MODEL:-}" ] || return 0
  until case $(status_of "$1") in done | summaryFailed | noSpeech) true ;; *) false ;; esac; do
    [ "$(date +%s)" -lt $end ] && [ $SECONDS -lt $LIMIT ] || { note "!! the summary of $(basename "$1") did not end in 10 min: $(status_of "$1")"; return 1; }
    sleep 5
  done
}

# imports_audio51: row 51 alone, with no summary model on the Mac, so that no model runs during the panel clicks.
imports_audio51() {
  note "=== imports: row 51 alone"
  case " $STEPS " in *" imports-audio "* | *" imports-mdcopy "*) note "!! an earlier step of this run downloads the summary model, so a summary can run during row 51" ;; esac
  mkdir -p "$ROWS/made" "$DESK" "$WAIT"; : > "$ROWS/results.tsv"
  brew install lame > /dev/null 2>&1 || note "!! no lame"
  audio_file r51-mp3.mp3 3600; audio_file r51-aiff.aiff 3600; audio_file r51-low.wav 3600
  silence "$WAIT/r51-long.wav" 241 && note "r51-long.wav: $(afinfo "$WAIT/r51-long.wav" | grep 'estimated duration' | tr -s ' ')"
  NO_SUMMARY_MODEL=1 audio_row51
}

# Row 51: MP3 and AIFF become meetings; under 8 kHz and over 4 hours are refused.
audio_row51() {
  local file m
  for file in r51-mp3.mp3 r51-aiff.aiff; do
    import_row $file panel 300; m=$(folder_of $file)
    verdict "51: $file is a meeting with a transcript" eval '[ -d "$m" ] && [ -s "$m/segments.jsonl" ]'
    [ -d "$m" ] && note "51 $file: $(lines_of "$m"); $(heard "$m")"
    wait_summary "$m"
  done
  import_row r51-low.wav panel
  verdict "51: the 6000 Hz file is refused as unreadable" toast_says "Suniye can’t read audio from this file." r51-low.wav
  import_row r51-long.wav panel
  verdict "51: the file of 4 h 1 min is refused as too long" toast_says "The file is longer than 4 hours." r51-long.wav
}

# imports_card: rows 53, 54 and 58. The card texts at each step, Cancel at each step, and the toasts of the files that fail.
card_log() { # until the file stop-cards exists: the card texts of the app, one read every 0.3 s, into rows/card.log
  while [ ! -f "$ROWS/stop-cards" ]; do
    ./ui text "$(app)" 2>/dev/null | grep -E 'Preparing|waiting for another transcript|Transcribing|of [0-9]+ min' | sed "s/^/$(date +%s) /" >> "$ROWS/card.log"
    sleep 0.3
  done
}
wait_text() { # <text> <seconds>: until the app shows it
  local end=$(($(date +%s) + $2))
  until ./ui text "$(app)" 2>/dev/null | grep -qF "$1"; do [ "$(date +%s)" -lt $end ] || return 1; sleep 0.3; done
}
wait_text_re() { # <extended regex> <seconds>: until the app shows a match
  local end=$(($(date +%s) + $2))
  until ./ui text "$(app)" 2>/dev/null | grep -qE "$1"; do [ "$(date +%s)" -lt $end ] || return 1; sleep 1; done
}
gone_text() { # <text> <seconds>: until the app no longer shows it
  local end=$(($(date +%s) + $2))
  while ./ui text "$(app)" 2>/dev/null | grep -qF "$1"; do [ "$(date +%s)" -lt $end ] || return 1; sleep 0.3; done
}
staged() { ls -A "$SUPPORT/meetings/.imports" 2>/dev/null | tr '\n' ' '; }
cancel_card() { # <file> <card text at the press> <nth Cancel, from the top>: the card goes and nothing joins the meetings
  verdict "54 $1: the card says “$2” just before Cancel" ./ui has "$(app)" "$2" 1
  ./ui press "$(app)" Cancel 3 "$3" || { note "!! FAIL 54 $1: no Cancel button $3"; return 1; }
  verdict "54 $1: the card goes after Cancel" gone_text "$1" 10
  shot "r54-after-cancel-$1"
  verdict "54 $1: no new meeting after Cancel ($(new_meeting))" [ -z "$(new_meeting)" ]
}
stop_cards() { touch "$ROWS/stop-cards"; wait "$poller"; }
silence() { # <file> <minutes>: 8 kHz silence of that length
  python3 -I -c 'import wave, sys
w = wave.open(sys.argv[1], "wb"); w.setnchannels(1); w.setsampwidth(2); w.setframerate(8000)
block = b"\0\0" * 8000 * 60
for _ in range(int(sys.argv[2])): w.writeframes(block)
w.close()' "$1" "$2"
}

imports_card() {
  local poller small cause
  note "=== imports: cards, Cancel and toasts"
  mkdir -p "$ROWS/made" "$DESK" "$WAIT"; : > "$ROWS/results.tsv"; rm -f "$ROWS/stop-cards"
  say -o "$ROWS/made/memo.aiff" "$MEMO" && afconvert -f WAVE -d LEI16@16000 -c 1 "$ROWS/made/memo.aiff" "$ROWS/made/memo.wav" || { note "!! no memo"; return 1; }
  # About 3 hours of speech: its transcript takes more than 10 minutes on a GitHub machine, so a second import waits behind it.
  python3 -I -c 'import wave, sys
r = wave.open(sys.argv[1]); frames = r.readframes(r.getnframes())
w = wave.open(sys.argv[2], "wb"); w.setparams(r.getparams())
for _ in range(int(10800 / (r.getnframes() / r.getframerate())) + 1): w.writeframes(frames)
w.close()' "$ROWS/made/memo.wav" "$WAIT/long.wav" && afconvert -f m4af -d aac "$WAIT/long.wav" "$WAIT/r53-long.m4a" && rm "$WAIT/long.wav"
  afconvert -f m4af -d aac "$ROWS/made/memo.wav" "$WAIT/r53-second.m4a"
  silence "$WAIT/r54-prep.wav" 230
  silence "$WAIT/r58-empty.wav" 0
  printf 'This is text in a file with the extension of audio.\n' > "$WAIT/r58-text.m4a"
  for f in r53-long.m4a r53-second.m4a r54-prep.wav r58-empty.wav; do note "$f: $(afinfo "$WAIT/$f" 2>&1 | grep -E 'estimated duration|audio packets|Data format' | tr -s ' ' | tr '\n' ' ')"; done
  card_log & poller=$!

  # Rows 53, 54: the Preparing card, and Cancel while it prepares.
  before=$(meetings)
  panel_open r54-prep.wav || { stop_cards; return 1; }
  verdict "53: the card says “Preparing r54-prep.wav…”" wait_text "Preparing r54-prep.wav" 30
  shot r53-preparing
  cancel_card r54-prep.wav "Preparing r54-prep.wav" 1

  # Rows 53, 54: transcribing with the minutes, a second import that waits, and a Cancel of each.
  before=$(meetings)
  panel_open r53-long.m4a || { stop_cards; return 1; }
  verdict "53: the card says “Transcribing r53-long.m4a…”" wait_text "Transcribing r53-long.m4a" 300
  panel_open r53-second.m4a || { cancel_card r53-long.m4a "Transcribing r53-long.m4a" 1; stop_cards; return 1; }
  verdict "53: the second card says “r53-second.m4a: waiting for another transcript…”" wait_text "r53-second.m4a: waiting for another transcript" 30
  verdict "53: the card shows minutes done that grow past 0 within 60 s" eval 'wait_text_re "[1-9][0-9]* of 1[89][0-9] min" 60'
  shot r53-waiting; note "53: minutes: $(./ui text "$(app)" | grep -oE '[0-9]+ of [0-9]+ min' | head -1)"
  verdict "54: no meeting joins the list while it transcribes" [ -z "$(new_meeting)" ]
  cancel_card r53-second.m4a "r53-second.m4a: waiting for another transcript" 2
  cancel_card r53-long.m4a "Transcribing r53-long.m4a" 1
  sleep 2; verdict "54: the staging folder is empty after the Cancels ($(staged))" [ -z "$(staged)" ]
  stop_cards
  note "53: card texts seen: $(cut -d' ' -f2- "$ROWS/card.log" | sort -u | tr '\n' '|')"

  # Row 58: the toasts.
  import_row r58-empty.wav panel
  verdict "58: a WAV with no frames: “The file has no audio.”" toast_says "The file has no audio." r58-empty.wav
  import_row r58-text.m4a panel
  verdict "58: text named .m4a: “Suniye can’t read audio from this file.”" toast_says "Suniye can’t read audio from this file." r58-text.m4a

  # Row 58: the meetings transcript model is one that is not downloaded: the toast gives the error of the transcript model.
  meeting_settings 's["transcriptModel"] = "moonshineBase"'
  mv "$WAIT/done/r53-second.m4a" "$WAIT/"; import_row r53-second.m4a panel 180
  cause=$(folder_of r53-second.m4a)
  verdict "58: a transcript model that is not downloaded: a toast with its error ($cause)" eval 'case $cause in toast:*"Couldn’t import “r53-second.m4a”"*"is not downloaded"*) true ;; *) false ;; esac'
  meeting_settings 's.pop("transcriptModel", None)'

  # Row 58: the disk is full while the file converts. The check before it reads the free space of the home volume, which stays free.
  quit_app; mv "$SUPPORT/meetings" "$SUPPORT/meetings-before"; mkdir "$SUPPORT/meetings"
  hdiutil create -quiet -size 100m -fs APFS -volname Small "$WAIT/small.dmg" &&
    hdiutil attach -quiet -nobrowse -mountpoint "$SUPPORT/meetings" "$WAIT/small.dmg" || { note "!! no small disk"; rmdir "$SUPPORT/meetings"; mv "$SUPPORT/meetings-before" "$SUPPORT/meetings"; start_app; return 1; }
  small=$(df -k "$SUPPORT/meetings" | awk 'END {print $4}')
  dd if=/dev/zero of="$SUPPORT/meetings/other.bin" bs=1024 count=$((small - 20000)) 2> /dev/null
  note "58: the meetings disk has $(df -k "$SUPPORT/meetings" | awk 'END {print $4}') KB free; the 3 h track needs about 346000 KB; the home volume has $(df -k "$HOME" | awk 'END {print $4}') KB free"
  start_app
  mv "$WAIT/done/r53-long.m4a" "$WAIT/"; import_row r53-long.m4a panel 300
  verdict "58: the disk fills while it converts: “Your Mac doesn’t have enough free space.”" toast_says "Your Mac doesn’t have enough free space." r53-long.m4a
  quit_app
  if hdiutil detach -quiet "$SUPPORT/meetings" || hdiutil detach -force -quiet "$SUPPORT/meetings"; then
    rmdir "$SUPPORT/meetings" 2> /dev/null; mv "$SUPPORT/meetings-before" "$SUPPORT/meetings" || note "!! the meetings folder did not come back"
  else
    note "!! the small disk did not detach: the meetings stay in meetings-before"
  fi
  start_app
}

# imports_mdcopy: row 75, the Markdown copy of a transcript file with names; the summary model downloads first.
imports_mdcopy() {
  local m copy id end
  note "=== imports: Markdown copy"
  mkdir -p "$ROWS" "$DESK" "$WAIT" "$HOME/md-copy"; : > "$ROWS/results.tsv"
  cat > "$WAIT/r75-copy.vtt" <<'VTT'
WEBVTT

00:00:01.000 --> 00:00:05.000
Priya: We start with the budget for the next quarter and the plan for the beta release.

00:00:05.000 --> 00:00:09.000
<v Rohan>The budget holds, and the release notes are ready for the store review on Thursday.

00:00:09.000 --> 00:00:13.000
<v Marta>Ship it on Friday, after the crash reports are clean for two days in a row.

00:00:13.000 --> 00:00:17.000
Nobody names this cue, and it says that the price stays the same for the first year.
VTT
  meeting_settings "s['markdownCopy'] = True; s['markdownCopyFolder'] = '$HOME/md-copy'"
  import_row r75-copy.vtt panel
  m=$(folder_of r75-copy.vtt); [ -d "$m" ] || { note "!! FAIL 75: r75-copy.vtt made no meeting"; return 1; }
  to_list; open_meeting "$m"; ./ui press "$(app)" Summary 3
  ./ui press "$(app)" "Download*" 5 || note "the Download button is not there (the model may be on the Mac already)"
  end=$(($(date +%s) + 1500))
  until case $(status_of "$m") in done | summaryFailed | noSpeech) true ;; *) false ;; esac; do
    [ "$(date +%s)" -lt $end ] && [ $SECONDS -lt $LIMIT ] || { note "!! 75: no summary in 25 min: $(status_of "$m")"; break; }
    sleep 5
  done
  id=$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1] + "/meeting.json"))["id"])' "$m")
  end=$(($(date +%s) + 30)); copy=
  while [ -z "$copy" ] && [ "$(date +%s)" -lt $end ]; do copy=$(grep -l "^suniye: $id" "$HOME/md-copy"/*.md 2>/dev/null | head -1); sleep 1; done
  verdict "75: a Markdown copy of the summarized meeting ($(status_of "$m"), ${copy:-no file})" eval '[ "$(status_of "$m")" = done ] && [ -n "$copy" ]'
  [ -n "$copy" ] || return 1
  cp "$copy" "$ROWS/mdcopy-r75.md"
  verdict "75: the copy's second line is “suniye: ${id}”" eval '[ "$(sed -n 2p "$copy")" = "suniye: $id" ]'
  verdict "75: the copy's transcript shows Priya, Rohan, Marta and Speaker" eval 'sed -n "/^## Transcript/,\$p" "$copy" | grep -q "Priya: We start" && sed -n "/^## Transcript/,\$p" "$copy" | grep -q "Rohan: The budget" && sed -n "/^## Transcript/,\$p" "$copy" | grep -q "Marta: Ship it" && sed -n "/^## Transcript/,\$p" "$copy" | grep -q "Speaker: Nobody names"'
}
