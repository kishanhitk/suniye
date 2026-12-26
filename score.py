"""score.py <call folder> <prepared folder> <result folder>: the lines of a recorded call against its script.

The result folder holds the meeting files (meeting.json, segments.jsonl, you.wav, them.wav), live.txt (the page text at
the end of the call) and final.txt (the page text after the transcript). Prints the sources in each track, then for the
live and the final transcript: lines on the wrong side, pairs of lines in the wrong order, replies above their question,
and the word errors of each side as lost, extra and changed words. The words are normalized as in
evals/asr-compare/score.py (the Whisper English normalizer, a repeated word counts once), so the counts compare with the
word errors of the segmenter in e2e/order."""
import difflib
import json
import re
import sys
import wave
from pathlib import Path

import numpy as np
from huggingface_hub import hf_hub_download
from rapidfuzz.distance import Levenshtein
from transformers.models.whisper.english_normalizer import EnglishTextNormalizer

RATE = 16_000
WINDOW = 5
LINE = re.compile(r"^\s*(\d+(?::\d\d)+)\t(You|Them)\t(.+)$")
SPELLING = json.loads(Path(hf_hub_download("openai/whisper-large-v3", "normalizer.json", revision="06f233fe06e710322aca913c1bc4249a0d71fce1")).read_text())
english = EnglishTextNormalizer(SPELLING)


def norm(text):
    words = english(text).split()
    return [w for i, w in enumerate(words) if i == 0 or w != words[i - 1]]


def read(path):
    with wave.open(str(path)) as f:
        assert f.getframerate() == RATE, path
        return np.frombuffer(f.readframes(f.getnframes()), dtype=np.int16).astype(np.float64) / 32768


def correlate(wide, part):
    """The place in wide where part fits best, by the absolute cross-correlation."""
    n = 1 << int(np.ceil(np.log2(len(wide) + len(part))))
    corr = np.fft.irfft(np.fft.rfft(wide, n) * np.conj(np.fft.rfft(part, n)), n)[: len(wide) - len(part) + 1]
    return int(np.argmax(np.abs(corr)))


def offset(recorded, source):
    """Seconds of the recorded track at which the source starts."""
    n = 1 << int(np.ceil(np.log2(len(recorded) + len(source))))
    corr = np.fft.irfft(np.fft.rfft(recorded, n) * np.conj(np.fft.rfft(source, n)), n)
    return int(np.argmax(corr[: len(recorded)])) / RATE


def placed(source, lag, length):
    """The source as it sits in a track: shifted by lag seconds, cut or padded to length."""
    at = int(round(lag * RATE))
    shifted = source[-at:] if at < 0 else np.concatenate([np.zeros(at), source])
    return np.pad(shifted, (0, max(0, length - len(shifted))))[:length]


def db(gain):
    return f"{20 * np.log10(abs(gain)):6.1f} dB" if abs(gain) > 1e-6 else "  none"


def fit(part, columns):
    """The gain of each source column in the part, and the part that no source explains, in dB of the part."""
    columns = np.stack(columns, axis=1)
    gains, *_ = np.linalg.lstsq(columns, part, rcond=None)
    rest = part - columns @ gains
    return gains, 10 * np.log10(max(np.mean(rest ** 2), 1e-30) / np.mean(part ** 2))


def window_fit(data, sources, start, lags):
    """In each 5 s of the script: the gain of each source at its own lag there, which the app can move when it
    loses audio, and the part of the track that neither source explains."""
    rows = []
    for at in range(0, int(len(sources["call"]) / RATE) - WINDOW + 1, WINDOW):
        lo, hi = int((at + start) * RATE), int((at + start + WINDOW) * RATE)
        part = data[lo:hi]
        if len(part) < (hi - lo) or np.mean(part ** 2) < 1e-10:
            continue
        columns = []
        for s, src in sources.items():
            near = placed(src, lags[s], len(data))
            wide = near[max(0, lo - 1600):hi + 1600]
            begin = max(0, lo - 1600) + correlate(wide, part)
            columns.append(near[begin:begin + len(part)])
        rows.append(fit(part, columns))
    return rows


def script_words(script):
    words = []
    for index, line in enumerate(script):
        said = norm(line["text"])
        step = (line["end"] - line["start"]) / max(1, len(said))
        words += [dict(side=line["side"], at=line["start"] + (i + 0.5) * step, word=w, line=index) for i, w in enumerate(said)]
    return words


def seconds(stamp):
    value = 0
    for part in stamp.split(":"):
        value = value * 60 + int(part)
    return value


def clock(t):
    t = int(round(t))
    return f"{t // 3600}:{t // 60 % 60:02}:{t % 60:02}"


def page_text(path):
    """The page text with each text area once: ui.swift prints a text area with no label as "[field <value>] <value>",
    so the label of a transcript is its whole text again."""
    out, label = [], False
    for line in path.read_text(encoding="utf-8").splitlines():
        if line.startswith("[field "):
            rest = line[len("[field "):]
            label = "] " not in rest and not rest.endswith("]")
            if not label:
                out.append(rest.split("] ", 1)[1] if "] " in rest else "")
        elif label:
            if line.startswith("] "):
                label = False
                out.append(line[2:])
        else:
            out.append(line)
    return out


def page_lines(path, start=0.0):
    """The transcript lines of a page text, with their time in seconds of the script."""
    if not path.exists():
        return []
    return [dict(side=m[2].lower(), at=seconds(m[1]) - start, text=m[3]) for m in map(LINE.match, page_text(path)) if m]


def segment_lines(path, start=0.0):
    if not path.exists():
        return []
    rows = [s for r in map(json.loads, filter(str.strip, open(path, encoding="utf-8"))) for s in (r if isinstance(r, list) else [r])]
    rows.sort(key=lambda r: r["audioStart"])
    return [dict(side=r["track"], at=r["audioStart"] / RATE - start, text=r["text"]) for r in rows if r.get("text")]


def score(lines, script, words):
    """Lines on the wrong side, pairs of lines in the wrong order, replies above their question, and the word errors
    of each side, for transcript lines against the script lines and their words."""
    wrong_side = []
    for line in lines:
        near = [w for w in words if abs(w["at"] - line["at"]) < 20]
        said = norm(line["text"])
        hits = {s: sum(b.size for b in difflib.SequenceMatcher(None, said, [w["word"] for w in near if w["side"] == s], autojunk=False).get_matching_blocks()) for s in ("you", "them")}
        line["matched_side"] = line["side"] if hits["you"] == hits["them"] else max(hits, key=hits.get)
        if line["matched_side"] != line["side"]:
            wrong_side.append(line)
    errors = {}
    for side in ("you", "them"):
        mine = [(i, w) for i, l in enumerate(lines) if l["matched_side"] == side for w in norm(l["text"])]
        theirs = [w for w in words if w["side"] == side]
        kinds = {"lost": 0, "extra": 0, "changed": 0}
        reference = norm(" ".join(l["text"] for l in script if l["side"] == side))
        heard = norm(" ".join(l["text"] for l in lines if l["matched_side"] == side))
        for op in Levenshtein.editops(reference, heard):
            kinds[{"delete": "lost", "insert": "extra", "replace": "changed"}[op.tag]] += 1
        errors[side] = dict(kinds, words=len(reference))
        matcher = difflib.SequenceMatcher(None, [w for _, w in mine], [w["word"] for w in theirs], autojunk=False)
        for tag, a0, a1, b0, b1 in matcher.get_opcodes():
            if tag == "equal":
                for k in range(a1 - a0):
                    line = lines[mine[a0 + k][0]]
                    line.setdefault("said", theirs[b0 + k]["at"])
                    line.setdefault("turns", set()).add(theirs[b0 + k]["line"])
    said = [l for l in lines if "said" in l]
    shown = {id(l): i for i, l in enumerate(lines)}
    pairs = sum(1 for a in said for b in said if a["matched_side"] != b["matched_side"] and a["said"] < b["said"] and shown[id(a)] > shown[id(b)])
    place = {}
    for l in said:
        for t in sorted(l["turns"]):
            place.setdefault(t, shown[id(l)])
    replies = above = 0
    for i in range(1, len(script)):
        if script[i]["side"] != script[i - 1]["side"] and i in place and i - 1 in place:
            replies += 1
            above += place[i] < place[i - 1]
    return dict(lines=len(lines), you_lines=sum(l["side"] == "you" for l in lines), them_lines=sum(l["side"] == "them" for l in lines),
                wrong_side=wrong_side, pairs=pairs, above=above, replies=replies, errors=errors)


def report(name, result, script_lines):
    if not result["lines"]:
        print(f"\n{name}: no lines")
        return
    print(f"\n{name}: {result['lines']} lines ({result['you_lines']} You, {result['them_lines']} Them) for {script_lines} script lines")
    print(f"  lines on the wrong side: {len(result['wrong_side'])}")
    for l in result["wrong_side"]:
        print(f"    {l['side']:4} at {l['at']:6.1f} s, words of {l['matched_side']}: {l['text'][:90]}")
    print(f"  pairs of lines in the wrong order: {result['pairs']}; replies above their question: {result['above']} of {result['replies']}")
    for side, e in result["errors"].items():
        wrong = e["lost"] + e["extra"] + e["changed"]
        print(f"  {side:4} words: {wrong} of {e['words']} wrong ({100 * wrong / max(e['words'], 1):.1f}%): {e['lost']} lost, {e['extra']} extra, {e['changed']} changed")


def main():
    call, prepared, result = map(Path, sys.argv[1:4])
    script = json.load(open(call / "script.json", encoding="utf-8"))["lines"]
    sources = {"voice": read(prepared / "you16.wav"), "call": read(prepared / "call16.wav")}
    tracks = {t: read(result / f"{t}.wav") for t in ("you", "them") if (result / f"{t}.wav").exists()}
    start = offset(tracks["them"], sources["call"]) if "them" in tracks else 0.0
    print(f"the script starts {start:.2f} s into the recorded audio (from the call track)")
    for name, data in tracks.items():
        lags = {s: offset(data, src) for s, src in sources.items()}
        rows = window_fit(data, sources, start, lags)
        if not rows:
            print(f"track {name:4}: no sound")
            continue
        parts = ", ".join(f"{s} {db(np.median([abs(r[0][i]) for r in rows]))}" for i, s in enumerate(sources))
        print(f"track {name:4}: {parts} (median of {len(rows)} windows of {WINDOW} s); the rest {np.median([r[1] for r in rows]):6.1f} dB of the track")
    words = script_words(script)
    for name, lines in (("live transcript (page at the end of the call)", page_lines(result / "live.txt", start)),
                        ("final transcript (segments.jsonl)", segment_lines(result / "segments.jsonl", start)),
                        ("final transcript (page)", page_lines(result / "final.txt", start))):
        report(name, score(lines, script, words), len(script))


if __name__ == "__main__":
    main()
