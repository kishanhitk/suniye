"""levels.py <meeting folder>: the level of each second of both audio files of a recording, and the holes in them.

The files are 16 kHz, 16 bit, mono. The header is not final while the app records, so the length comes from the size."""
import array
import math
import sys
from pathlib import Path

RATE = 16_000


def seconds(path):
    """dB of each full second; None for a second of zeros."""
    data = path.read_bytes()[44:]
    samples = array.array("h", data[: len(data) // 2 * 2])
    levels = []
    for i in range(0, len(samples) - RATE + 1, RATE):
        power = sum(s * s for s in samples[i:i + RATE]) / RATE
        levels.append(round(10 * math.log10(power / 32768**2)) if power else None)
    return levels


def silences(path, shortest=0.6):
    """The parts with zeros alone."""
    data = path.read_bytes()[44:]
    samples = array.array("h", data[: len(data) // 2 * 2])
    parts, start = [], None
    for i, sample in enumerate([*samples, 1]):
        if sample == 0 and start is None:
            start = i
        elif sample != 0 and start is not None:
            if i - start >= shortest * RATE:
                parts.append((start / RATE, i / RATE))
            start = None
    return parts


tracks = {t: seconds(Path(sys.argv[1]) / f"{t}.wav") for t in ("you", "them") if (Path(sys.argv[1]) / f"{t}.wav").exists()}
for i in range(max(map(len, tracks.values()), default=0)):
    print(f"{i:4d} s  " + "  ".join(f"{t} {'zeros' if i < len(v) and v[i] is None else v[i] if i < len(v) else '-':>5}" for t, v in tracks.items()))
for t, v in tracks.items():
    holes, start = [], None
    for i, level in enumerate([*v, 0]):
        if level is None and start is None:
            start = i
        elif level is not None and start is not None:
            holes.append(f"{start} to {i} s")
            start = None
    print(f"{t}: {len(v)} s of audio, seconds of zeros: {', '.join(holes) or 'none'}")
    # The voices of the call pause for less than half a second.
    print(f"{t}: no sound at all in {', '.join(f'{a:.2f} to {b:.2f} s' for a, b in silences(Path(sys.argv[1]) / f'{t}.wav')) or 'no part'} (parts of 0.6 s and more)")
