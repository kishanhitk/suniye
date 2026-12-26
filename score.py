"""score.py <call folder> <prepared folder> <result folder>: the lines of a recorded call against its script.

The result folder holds the meeting files (meeting.json, segments.jsonl, you.wav, them.wav), live.txt (the page text at
the end of the call) and final.txt (the page text after the transcript). Prints the sources in each track, then for the
live and the final transcript: lines on the wrong side, pairs of lines in the wrong order, replies above their question,
lost words and extra words."""
import difflib
import json
import re
import sys
import wave
from pathlib import Path

import numpy as np

call, prepared, result = map(Path, sys.argv[1:4])
script = json.load(open(call / "script.json", encoding="utf-8"))["lines"]
RATE = 16_000
LINE = re.compile(r"^\s*(\d+(?::\d\d)+)\t(You|Them)\t(.+)$")
FIELD = re.compile(r"^\[field [^\]]*\] ")


def norm(text):
    return [w for w in re.sub(r"[^\w'’ ]", " ", text.lower().replace("’", "'")).split() if w]


def read(path):
    with wave.open(str(path)) as f:
        assert f.getframerate() == RATE, path
        return np.frombuffer(f.readframes(f.getnframes()), dtype=np.int16).astype(np.float64) / 32768


def offset(recorded, source):
    """Seconds of the recorded track at which the source starts."""
    n = 1 << int(np.ceil(np.log2(len(recorded) + len(source))))
    corr = np.fft.irfft(np.fft.rfft(recorded, n) * np.conj(np.fft.rfft(source, n)), n)
    return int(np.argmax(corr[: len(recorded)])) / RATE


sources = {"voice": read(prepared / "you16.wav"), "call": read(prepared / "call16.wav")}
tracks = {t: read(result / f"{t}.wav") for t in ("you", "them") if (result / f"{t}.wav").exists()}
start = offset(tracks["them"], sources["call"]) if "them" in tracks else 0.0
print(f"the script starts {start:.2f} s into the recorded audio (from the call track)")


def placed(source, lag, length):
    """The source as it sits in a track: shifted by lag seconds, cut or padded to length."""
    at = int(round(lag * RATE))
    shifted = source[-at:] if at < 0 else np.concatenate([np.zeros(at), source])
    return np.pad(shifted, (0, max(0, length - len(shifted))))[:length]


def db(gain):
    return f"{20 * np.log10(abs(gain)):6.1f} dB" if abs(gain) > 1e-6 else "  none"


for name, data in tracks.items():
    lags = {s: offset(data, src) for s, src in sources.items()}
    columns = np.stack([placed(src, lags[s], len(data)) for s, src in sources.items()], axis=1)
    gains, *_ = np.linalg.lstsq(columns, data, rcond=None)
    rest = data - columns @ gains
    parts = ", ".join(f"{s} {db(g)} at {lags[s]:.3f} s" for s, g in zip(sources, gains))
    print(f"track {name:4}: {parts}; the rest {10 * np.log10(np.mean(rest ** 2) / max(np.mean(data ** 2), 1e-12)):6.1f} dB of the track")

words = []
for index, line in enumerate(script):
    said = norm(line["text"])
    step = (line["end"] - line["start"]) / max(1, len(said))
    words += [dict(side=line["side"], at=line["start"] + (i + 0.5) * step, word=w, line=index) for i, w in enumerate(said)]


def seconds(stamp):
    value = 0
    for part in stamp.split(":"):
        value = value * 60 + int(part)
    return value


def page_lines(path):
    if not path.exists():
        return []
    return [dict(side=m[2].lower(), at=seconds(m[1]) - start, text=m[3]) for m in (LINE.match(FIELD.sub("", l)) for l in path.read_text(encoding="utf-8").splitlines()) if m]


def segment_lines():
    rows = [s for r in map(json.loads, filter(str.strip, open(result / "segments.jsonl", encoding="utf-8"))) for s in (r if isinstance(r, list) else [r])]
    rows.sort(key=lambda r: r["audioStart"])
    return [dict(side=r["track"], at=r["audioStart"] / RATE - start, text=r["text"]) for r in rows if r.get("text")]


def score(name, lines):
    if not lines:
        print(f"\n{name}: no lines")
        return
    wrong_side = []
    for line in lines:
        near = [w for w in words if abs(w["at"] - line["at"]) < 20]
        said = norm(line["text"])
        hits = {s: sum(b.size for b in difflib.SequenceMatcher(None, said, [w["word"] for w in near if w["side"] == s], autojunk=False).get_matching_blocks()) for s in ("you", "them")}
        line["matched_side"] = line["side"] if hits["you"] == hits["them"] else max(hits, key=hits.get)
        if line["matched_side"] != line["side"]:
            wrong_side.append(line)
    lost = extra = 0
    for side in ("you", "them"):
        mine = [(i, w) for i, l in enumerate(lines) if l["matched_side"] == side for w in norm(l["text"])]
        theirs = [w for w in words if w["side"] == side]
        matcher = difflib.SequenceMatcher(None, [w for _, w in mine], [w["word"] for w in theirs], autojunk=False)
        for tag, a0, a1, b0, b1 in matcher.get_opcodes():
            if tag == "equal":
                for k in range(a1 - a0):
                    line = lines[mine[a0 + k][0]]
                    line.setdefault("said", theirs[b0 + k]["at"])
                    line.setdefault("turns", set()).add(theirs[b0 + k]["line"])
            else:
                extra += a1 - a0
                lost += b1 - b0
    placed = [l for l in lines if "said" in l]
    shown = {id(l): i for i, l in enumerate(lines)}
    pairs = sum(1 for a in placed for b in placed if a["matched_side"] != b["matched_side"] and a["said"] < b["said"] and shown[id(a)] > shown[id(b)])
    place = {}
    for l in placed:
        for t in sorted(l["turns"]):
            place.setdefault(t, shown[id(l)])
    total = bad = 0
    for i in range(1, len(script)):
        if script[i]["side"] != script[i - 1]["side"] and i in place and i - 1 in place:
            total += 1
            bad += place[i] < place[i - 1]
    print(f"\n{name}: {len(lines)} lines ({sum(l['side'] == 'you' for l in lines)} You, {sum(l['side'] == 'them' for l in lines)} Them) for {len(script)} script lines")
    print(f"  lines on the wrong side: {len(wrong_side)}")
    for l in wrong_side:
        print(f"    {l['side']:4} at {l['at']:6.1f} s, words of {l['matched_side']}: {l['text'][:90]}")
    print(f"  pairs of lines in the wrong order: {pairs}; replies above their question: {bad} of {total}")
    print(f"  lost words: {lost} of {len(words)}; extra words: {extra}")


score("live transcript (page at the end of the call)", page_lines(result / "live.txt"))
score("final transcript (segments.jsonl)", segment_lines())
score("final transcript (page)", page_lines(result / "final.txt"))
