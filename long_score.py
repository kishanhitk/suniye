"""long_score.py <prepared folder> <result folder> <audio folder>: the long call against its script, part by part.

The prepared folder is the output of long.py, the result folder holds live.txt, final.txt and segments.jsonl, and the
audio folder holds the app's you.wav and them.wav. The tracks are read in slices, so hours of audio fit in the memory of
a small machine. Each part gets its own place in the tracks, so audio that the app loses or moves does not move the
lines of later parts. Prints the length of the tracks, the place of each part, the sources in the tracks for each hour,
the end of the recording against the script, and, for each transcript, the scores of score.py for each part, each
hour and the whole session, over the script up to the end of the recording."""
import json
import sys
import wave
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).parent))
import score as s  # noqa: E402

RATE = s.RATE
prepared, result, audio = map(Path, sys.argv[1:4])
session = json.load(open(prepared / "session.json", encoding="utf-8"))
parts = session["parts"]


class Track:
    def __init__(self, path):
        self.file = wave.open(str(path))
        assert self.file.getframerate() == RATE and self.file.getnchannels() == 1 and self.file.getsampwidth() == 2, path
        self.seconds = self.file.getnframes() / RATE

    def get(self, lo, hi):
        lo, hi = max(0, int(lo * RATE)), min(self.file.getnframes(), int(hi * RATE))
        if hi <= lo:
            return np.zeros(0)
        self.file.setpos(lo)
        return np.frombuffer(self.file.readframes(hi - lo), dtype=np.int16).astype(np.float64) / 32768


tracks = {t: Track(audio / f"{t}.wav") for t in ("you", "them")}
sources = {"voice": Track(prepared / "you16.wav"), "call": Track(prepared / "call16.wav")}
print(f"tracks: you {tracks['you'].seconds:.2f} s, them {tracks['them'].seconds:.2f} s ({s.clock(tracks['you'].seconds)})")

# The place of each part in the tracks: the call track against the call, 60 s from the start of the part, searched
# 80 s before and after the place that the part before gives. A part with less than 60 s in the tracks keeps the
# place of the part before.
shift, offsets = 0.0, []
for p in parts:
    lo = max(0.0, p["start"] + shift - 80)
    wide, part = tracks["them"].get(lo, p["start"] + shift + 80 + 60), sources["call"].get(p["start"], p["start"] + 60)
    fits = len(part) and p["start"] + shift + 60 <= tracks["them"].seconds
    shift = lo + s.correlate(wide, part) / RATE - p["start"] if fits else shift
    offsets.append(shift)
cut = tracks["you"].seconds - offsets[-1]
print(f"the session starts {offsets[0]:.3f} s into the tracks; the place of the parts moves from {1000 * (min(offsets) - offsets[0]):+.0f} ms to {1000 * (max(offsets) - offsets[0]):+.0f} ms")
print("  " + ", ".join(f"{s.clock(p['start'])} {1000 * (o - offsets[0]):+.0f}" for p, o in zip(parts, offsets)))
recorded = [p for p in parts if p["start"] < cut]
print(f"the recording ends at {s.clock(cut)} of the session, in part {recorded[-1]['part']} ({recorded[-1]['call']})")

# The sources in each track, in 5 s windows at four places of each part.
fits = {}
for p, o in zip(recorded, offsets):
    for k in (0.2, 0.4, 0.6, 0.8):
        t = p["start"] + k * (min(p["end"], cut) - p["start"])
        for name, track in tracks.items():
            part = track.get(t + o, t + o + s.WINDOW)
            if len(part) < s.WINDOW * RATE or np.mean(part ** 2) < 1e-10:
                continue
            columns = []
            for src in sources.values():
                wide = src.get(t - 0.3, t + s.WINDOW + 0.3)
                begin = s.correlate(wide, part)
                columns.append(wide[begin:begin + len(part)])
            fits.setdefault((int(p["start"] // 3600), name), []).append(s.fit(part, columns))
for (hour, name), rows in sorted(fits.items()):
    gains = ", ".join(f"{src} {s.db(np.median([abs(r[0][i]) for r in rows]))}" for i, src in enumerate(sources))
    print(f"hour {hour + 1}, track {name:4}: {gains} (median of {len(rows)} windows); the rest {np.median([r[1] for r in rows]):6.1f} dB")

script = [l for l in session["lines"] if l["end"] <= cut]
print("\nthe last script lines before the end of the recording:")
for l in script[-3:]:
    print(f"  {s.clock(l['start'])} {l['side']:4} {l['text'][:100]}")


def by_part(lines):
    """The lines of each recorded part, on the time of the session."""
    out = {p["part"]: [] for p in recorded}
    for line in lines:
        k = max((i for i, (p, o) in enumerate(zip(recorded, offsets)) if p["start"] + o - 3 <= line["at"]), default=0)
        out[recorded[k]["part"]].append(dict(line, at=line["at"] - offsets[k]))
    return out


def add(total, r):
    for key in ("lines", "pairs", "above", "replies"):
        total[key] = total.get(key, 0) + r[key]
    total["wrong_side"] = total.get("wrong_side", 0) + len(r["wrong_side"])
    for side, e in r["errors"].items():
        mine = total.setdefault(side, {"lost": 0, "extra": 0, "changed": 0, "words": 0})
        for key in mine:
            mine[key] += e[key]


def row(label, t):
    sides = "  ".join(f"{side} {t[side]['lost'] + t[side]['extra'] + t[side]['changed']}/{t[side]['words']} ({t[side]['lost']}/{t[side]['extra']}/{t[side]['changed']})" for side in ("you", "them"))
    return f"  {label:28} {t['lines']:5} {t['wrong_side']:5} {t['pairs']:5} {t['above']:3}/{t['replies']:<4} {sides}"


for name, lines in (("live transcript (page at the end of the recording)", s.page_lines(result / "live.txt")),
                    ("final transcript (segments.jsonl)", s.segment_lines(result / "segments.jsonl")),
                    ("final transcript (page)", s.page_lines(result / "final.txt"))):
    print(f"\n{name}: {len(lines)} lines")
    if not lines:
        continue
    print(f"  {'part':28} lines wrong pairs above    words wrong of all (lost/extra/changed)")
    hours, whole, last = {}, {}, None
    for p, part_lines in by_part(lines).items():
        mine = [l for l in script if l["part"] == p]
        r = s.score(part_lines, mine, s.script_words(mine))
        add(hours.setdefault(int(parts[p]["start"] // 3600), {}), r)
        add(whole, r)
        print(row(f"{s.clock(parts[p]['start'])} {parts[p]['call']}", {**r, "wrong_side": len(r["wrong_side"]), **r["errors"]}))
        for l in r["wrong_side"]:
            print(f"      wrong side: {l['side']} at {s.clock(l['at'])}, words of {l['matched_side']}: {l['text'][:80]}")
        last = part_lines[-3:] if part_lines else last
    for hour, t in sorted(hours.items()):
        print(row(f"hour {hour + 1}", t))
    print(row("whole session", whole))
    print("  the last lines:")
    for l in last or []:
        print(f"    {s.clock(l['at'])} {l['side']:4} {l['text'][:100]}")
