# silence.sh: the call track can go silent for good while the call still plays. fresh.sh reads this file.

# "silent" when the microphone heard the call in the last 6 seconds, and the call track has only zeros in them or is
# 6 seconds behind the microphone.
now_silent() { # <meeting folder>
  python3 -I -c 'import array, math, os, sys
def last(track, seconds=6):
    path = os.path.join(sys.argv[1], track + ".wav")
    size = (os.path.getsize(path) - 44) // 2
    with open(path, "rb") as f:
        f.seek(44 + 2 * max(0, size - 16000 * seconds))
        return size, array.array("h", f.read(32000 * seconds))
(you_size, you), (them_size, them) = last("you"), last("them")
power = sum(s * s for s in you) / max(1, len(you)) / 32768 ** 2
quiet = len(them) >= 90000 and not any(them) or you_size - them_size >= 96000
print("silent" if quiet and power > 1e-5 else "sound")' "$1" 2>/dev/null
}

# Runs beside a recording. At each silence of the call track it keeps the log of the audio service and waits for the
# message of the app, which only a recording of a call app shows. It presses its button. A recording by hand gets a
# pause and a resume in its place: they also make a new call track.
watch_silence() { # <name> <the meetings before the recording> <seconds until the call track has sound>
  local began folder from; mkdir -p "$OUT/$1"
  until [ -n "$(comm -13 <(echo "$2") <(meetings) | tail -1)" ]; do sleep 1; done
  folder=$SUPPORT/meetings/$(comm -13 <(echo "$2") <(meetings) | tail -1); began=$(date +%s)
  # The question of macOS is still open, or its answer was just given.
  until grep -q '"them"' "$folder/segments.jsonl" 2>/dev/null || [ $(($(date +%s) - began)) -gt "$3" ]; do sleep 1; done
  note "$1: $(($(date +%s) - began)) s after the start the call track has $(grep -c '"them"' "$folder/segments.jsonl" 2>/dev/null) lines"
  while sleep 2; do
    [ "$(now_silent "$folder")" = silent ] || continue
    from=$(date +%s); note "!! $1: no sound on the call track for 6 s, the microphone hears the call. $(./device)"
    sudo log show --last 75s --info --debug --style compact \
      --predicate 'process == "coreaudiod" OR process == "tccd" OR (process == "Suniye" AND subsystem == "com.apple.coreaudio")' > "$OUT/$1/audio-service-$from.txt" 2>&1
    sudo sample coreaudiod 1 -file "$OUT/$1/coreaudiod-$from.txt" > /dev/null 2>&1
    until ./ui wait "$(app)" "Restart Call Audio" 5 > /dev/null 2>&1; do
      [ "$(now_silent "$folder")" = silent ] || { note "$1: the sound is back after $(($(date +%s) - from)) s, with no press"; continue 2; }
      [ $(($(date +%s) - from)) -lt 170 ] || break
    done
    if ./ui has "$(app)" "Restart Call Audio"; then
      note "$1: the app shows its message $(($(date +%s) - from)) s after that"; screencapture -x "$OUT/$1/silent-$from.png"
      ./ui press "$(app)" "Restart Call Audio" 2 || note "!! $1: the button does not react"
    else
      note "$1: no message after $(($(date +%s) - from)) s; pause and resume"; screencapture -x "$OUT/$1/silent-$from.png"
      ./ui menu "$(app)" "Pause Recording"; sleep 2; ./ui menu "$(app)" "Resume Recording"
    fi
    sleep 9; note "$1: 9 s after the new start the call track has $(now_silent "$folder")"; screencapture -x "$OUT/$1/restarted-$from.png"
    until [ "$(now_silent "$folder")" = sound ]; do sleep 2; done
  done
}

# A call of 20 minutes with that watch.
watched_call() { # <name> <by hand|call> <answer> <seconds before the answer>
  local watch before; before=$(meetings)
  sudo log config --mode "level:debug,persist:debug" --subsystem com.apple.coreaudio
  sudo log config --mode "level:debug,persist:debug" --subsystem com.apple.TCC
  watch_silence "$1" "$before" $(($4 + 40)) & watch=$!
  call "$1" "$2" 12 "$3" "$4" 0
  kill $watch 2>/dev/null
}
