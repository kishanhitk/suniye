"""prepare.py <call folder> <out folder> [echo]: the voice of the test microphone and the sound of the call.

Writes voice.f32 (the You side, mono float32 at 48 kHz) and call.wav (the Them side), and you16.wav and call16.wav at
16 kHz, the rate of the app's audio files, for the check of the tracks. With "echo" the microphone also
hears the call from the speakers: 40 ms later, 14 dB lower, with less treble."""
import subprocess
import sys
import wave
from pathlib import Path

import numpy as np

RATE = 48_000
call, out = Path(sys.argv[1]), Path(sys.argv[2])
echo = sys.argv[3:] == ["echo"]
out.mkdir(parents=True, exist_ok=True)


def track(side):
    wav = out / f"{side}.wav"
    subprocess.run(["afconvert", "-f", "WAVE", "-d", f"LEI16@{RATE}", "-c", "1", str(call / f"{side}.m4a"), str(wav)], check=True)
    with wave.open(str(wav)) as f:
        assert f.getframerate() == RATE and f.getnchannels() == 1 and f.getsampwidth() == 2
        return np.frombuffer(f.readframes(f.getnframes()), dtype=np.int16).astype(np.float32) / 32768


you, them = track("you"), track("them")
voice = you
if echo:
    late = np.concatenate([np.zeros(RATE * 40 // 1000, dtype=np.float32), them])[: len(them)]
    soft = np.convolve(late, np.ones(15, dtype=np.float32) / 15, mode="same") * 0.2
    length = max(len(you), len(soft))
    voice = np.pad(you, (0, length - len(you))) + np.pad(soft, (0, length - len(soft)))
np.clip(voice, -1, 1).astype("<f4").tofile(out / "voice.f32")
(out / "them.wav").rename(out / "call.wav")
for source, reference in (("you.wav", "you16.wav"), ("call.wav", "call16.wav")):
    subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", str(out / source), str(out / reference)], check=True)
print(f"prepare.py: {call.name}: voice {len(voice) / RATE:.1f} s{' with the echo of the call' if echo else ''}, call {len(them) / RATE:.1f} s")
