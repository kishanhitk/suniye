"""Speaks call.txt with `say` into call.wav (48 kHz, mono) and writes call.json: the start and the end of each line in seconds."""
import json
import subprocess
import wave

VOICES = {"Priya": "Samantha", "Daniel": "Daniel"}
RATE, GAP = 48_000, 20_000

rows, at = [], 0
with wave.open("call.wav", "wb") as call:
    call.setnchannels(1)
    call.setsampwidth(2)
    call.setframerate(RATE)
    for line in open("call.txt", encoding="utf-8").read().splitlines():
        name, text = line.split(": ", 1)
        speak = ["say", "-o", "part.wav", f"--data-format=LEI16@{RATE}"]
        if subprocess.run([*speak, "-v", VOICES[name], text]).returncode:
            subprocess.run([*speak, text], check=True)
        with wave.open("part.wav", "rb") as part:
            count, samples = part.getnframes(), part.readframes(part.getnframes())
        rows.append({"name": name, "text": text, "start": round(at / RATE, 2), "end": round((at + count) / RATE, 2)})
        call.writeframes(samples + bytes(2 * GAP))
        at += count + GAP
with open("call.json", "w", encoding="utf-8") as out:
    json.dump(rows, out, indent=1)
print(f"the call takes {at / RATE:.0f} s and has {len(rows)} lines")
