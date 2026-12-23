"""call.py <name>: speaks <name>.txt with `say` into <name>.wav (48 kHz, mono) and writes <name>.json: the start and the end of each line in seconds."""
import json
import subprocess
import sys
import wave

VOICES = {"Priya": "Samantha", "Daniel": "Daniel", "Rohan": "Rishi", "Marcus": "Moira"}
RATE, GAP = 48_000, 20_000
NAME = sys.argv[1]

rows, at = [], 0
with wave.open(f"{NAME}.wav", "wb") as call:
    call.setnchannels(1)
    call.setsampwidth(2)
    call.setframerate(RATE)
    for line in open(f"{NAME}.txt", encoding="utf-8").read().splitlines():
        name, text = line.split(": ", 1)
        speak = ["say", "-o", "part.wav", f"--data-format=LEI16@{RATE}"]
        if subprocess.run([*speak, "-v", VOICES[name], text]).returncode:
            subprocess.run([*speak, text], check=True)
        with wave.open("part.wav", "rb") as part:
            count, samples = part.getnframes(), part.readframes(part.getnframes())
        rows.append({"name": name, "text": text, "start": round(at / RATE, 2), "end": round((at + count) / RATE, 2)})
        call.writeframes(samples + bytes(2 * GAP))
        at += count + GAP
with open(f"{NAME}.json", "w", encoding="utf-8") as out:
    json.dump(rows, out, indent=1)
print(f"the call takes {at / RATE:.0f} s and has {len(rows)} lines")
