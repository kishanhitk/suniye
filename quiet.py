"""quiet.py <out> <noise|silence>: a voice with no speech for the test microphone and a silent call, 8 minutes each.

noise: white noise at -35 dBFS, a sound that is not speech. silence: zeros.
voice.f32 is 48 kHz float32 for testmic/build.sh; call.wav is 48 kHz 16-bit mono for mic go.
"""

import sys
import wave
from pathlib import Path

import numpy as np

RATE = 48_000
SECONDS = 480

out, kind = Path(sys.argv[1]), sys.argv[2]
out.mkdir(parents=True, exist_ok=True)
frames = RATE * SECONDS
if kind == "noise":
    voice = np.random.default_rng(7).standard_normal(frames) * 10 ** (-35 / 20)
elif kind == "silence":
    voice = np.zeros(frames)
else:
    sys.exit(f"quiet.py: unknown kind {kind}")
voice.astype("<f4").tofile(out / "voice.f32")
with wave.open(str(out / "call.wav"), "wb") as call:
    call.setnchannels(1)
    call.setsampwidth(2)
    call.setframerate(RATE)
    call.writeframes(np.zeros(frames, dtype="<i2").tobytes())
print(f"quiet.py: {kind}, {SECONDS} s, voice rms {20 * np.log10(np.sqrt(np.mean(voice**2)) + 1e-12):.1f} dBFS")
