"""long.py <calls folder> <out folder> <seconds> <first call> <second of the second call> <second call>: one long call.

The first call comes once at the start and the second call once from the given second on; C2, C5 and C6 fill the
rest, in turn, until the session has the given seconds. So each of the two calls holds decisions that no other part
of the session has. Writes voice.f32 and call.wav as prepare.py does, you16.wav and call16.wav, and session.json:
the parts with their place in the session, and the script lines of all parts on the time of the session."""
import json
import subprocess
import sys
import wave
from pathlib import Path

import numpy as np

RATE = 48_000
LOW = 16_000
GAP = 2
FILL = ["c2-standup", "c5-coolair-pilot", "c6-job-card-review"]
calls, out = Path(sys.argv[1]), Path(sys.argv[2])
seconds, first, second_at, second = int(sys.argv[3]), sys.argv[4], int(sys.argv[5]), sys.argv[6]
out.mkdir(parents=True, exist_ok=True)
cache = out / "cache"
cache.mkdir(exist_ok=True)


def track(call, side, rate):
    wav = cache / f"{call}-{side}-{rate}.wav"
    if not wav.exists():
        subprocess.run(["afconvert", "-f", "WAVE", "-d", f"LEI16@{rate}", "-c", "1", str(calls / call / f"{side}.m4a"), str(wav)], check=True)
    with wave.open(str(wav)) as f:
        assert f.getframerate() == rate and f.getnchannels() == 1 and f.getsampwidth() == 2
        return np.frombuffer(f.readframes(f.getnframes()), dtype=np.int16)


def length(call):
    """Whole seconds of a part: the longer side and the gap after it."""
    return int(np.ceil(max(len(track(call, "you", RATE)), len(track(call, "them", RATE))) / RATE)) + GAP


plan, at, fill = [], 0, 0
plan.append((first, at))
at += length(first)
second_part = None
while at < seconds:
    if second_part is None and at + length(FILL[fill % len(FILL)]) > second_at:
        second_part = len(plan)
        plan.append((second, at))
        at += length(second)
        continue
    plan.append((FILL[fill % len(FILL)], at))
    at += length(FILL[fill % len(FILL)])
    fill += 1
if second_part is None:
    sys.exit("long.py: the second call does not fit before the end")


def writer(path, rate):
    f = wave.open(str(path), "wb")
    f.setnchannels(1)
    f.setsampwidth(2)
    f.setframerate(rate)
    return f


parts, lines = [], []
call48, you16, call16 = writer(out / "call.wav", RATE), writer(out / "you16.wav", LOW), writer(out / "call16.wav", LOW)
with open(out / "voice.f32", "wb") as voice:
    for index, (call, start) in enumerate(plan):
        span = length(call)
        for rate, sinks in ((RATE, {"you": None, "them": call48}), (LOW, {"you": you16, "them": call16})):
            for side, sink in sinks.items():
                data = track(call, side, rate)
                data = np.pad(data, (0, span * rate - len(data)))
                if sink is None:
                    (data.astype(np.float32) / 32768).astype("<f4").tofile(voice)
                else:
                    sink.writeframes(data.astype("<i2").tobytes())
        script = json.load(open(calls / call / "script.json", encoding="utf-8"))["lines"]
        parts.append(dict(part=index, call=call, start=start, end=start + span - GAP))
        lines += [dict(line, start=line["start"] + start, end=line["end"] + start, part=index) for line in script]
for f in (call48, you16, call16):
    f.close()
for wav in cache.iterdir():
    wav.unlink()
cache.rmdir()
json.dump(dict(seconds=at, second_part=second_part, parts=parts, lines=lines), open(out / "session.json", "w", encoding="utf-8"), indent=1)
print(f"long.py: {len(parts)} parts, {at} s ({at / 3600:.2f} h); {first} at 0 s, {second} at {parts[second_part]['start']} s to {parts[second_part]['end']} s")
