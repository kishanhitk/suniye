"""monitor.py <result folder>: how the app keeps up during a long recording.

Reads monitor.tsv (a sample every 30 s from two.sh) and the page texts page-<seconds>.txt. Prints, every 15 minutes:
the memory of the app (its resident memory, and its footprint from top, which also counts compressed memory), its CPU (the CPU over the 15 minutes before), the size of the meeting folder and of its two
audio files, the lines in segments.jsonl and how far the newest of them ends behind the recorded time, and the free
memory and the swap of the machine. Then for each page text: the timer of the page, the lines on it, and how far the
newest line starts behind the timer."""
import csv
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import score as s  # noqa: E402

result = Path(sys.argv[1])
TIMER = re.compile(r"^\d+(?::\d\d)+$")


def megabytes(text):
    """top memory: a number and a unit, B, K, M or G."""
    if not text:
        return ""
    unit = {"B": 2**-20, "K": 2**-10, "M": 1, "G": 2**10}.get(text[-1], 2**-20)
    return f"{float(text.rstrip('BKMG')) * unit:.0f}"


def cpu_seconds(text):
    """ps time: [days-][hours:]minutes:seconds[.fraction]."""
    days, _, rest = text.strip().rpartition("-")
    value = 0.0
    for part in rest.split(":"):
        value = value * 60 + float(part)
    return value + (int(days) * 86400 if days else 0)


rows = list(csv.DictReader(open(result / "monitor.tsv", encoding="utf-8"), delimiter="\t"))
print(f"{'recorded':>9} {'status':10} {'app MB':>7} {'foot MB':>7} {'CPU %':>6} {'folder MB':>9} {'you MB':>7} {'them MB':>7} {'lines':>6} {'behind s':>8} {'free MB':>8} {'swap MB':>8}")
last = None
for r in rows:
    at = float(r["recorded"])
    if last is not None and at - float(last["recorded"]) < 900 and r is not rows[-1]:
        continue
    cpu = ""
    if last is not None and r["cpu"] and last["cpu"]:
        cpu = f"{100 * (cpu_seconds(r['cpu']) - cpu_seconds(last['cpu'])) / max(1.0, float(r['epoch']) - float(last['epoch'])):6.0f}"
    behind = f"{at - int(r['newest_end']) / s.RATE:8.1f}" if r["newest_end"] else ""
    mb = lambda key: f"{int(r[key]) / 1024:.0f}" if r[key] else ""
    print(f"{s.clock(at):>9} {r['status']:10} {mb('rss_kb'):>7} {megabytes(r['footprint']):>7} {cpu:>6} {mb('folder_kb'):>9} {int(r['you_bytes'] or 0) / 2**20:7.0f} {int(r['them_bytes'] or 0) / 2**20:7.0f} "
          f"{r['segments']:>6} {behind:>8} {r['free_mb']:>8} {r['swap_mb']:>8}")
    last = r

print(f"\n{'page':>9} {'timer':>9} {'lines':>6} {'newest':>9} {'behind s':>8}")
for path in sorted(result.glob("page-*.txt")):
    text = s.page_text(path)
    timer = next((line for line in text if TIMER.match(line.strip())), "")
    lines = [m for m in map(s.LINE.match, text) if m]
    newest = max((s.seconds(m[1]) for m in lines), default=None)
    behind = f"{s.seconds(timer.strip()) - newest:8d}" if timer and newest is not None else ""
    print(f"{s.clock(int(path.stem.split('-')[1])):>9} {timer.strip():>9} {len(lines):6} {s.clock(newest) if newest is not None else '':>9} {behind:>8}")
