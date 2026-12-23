"""table.py <folder>: for each step, the time until the page showed, and how long the window gave no answer."""
import sys
from pathlib import Path

out = Path(sys.argv[1])
stalls = [tuple(map(float, line.split())) for line in (out / "stalls.txt").read_text().splitlines()]
print("| Step | Shown after | Window blocked | Longest |\n|---|---|---|---|")
for line in (out / "steps.txt").read_text().splitlines():
    name, start, shown, end, ok = line.split("|")
    mine = [took for at, took in stalls if float(start) <= at < float(end)]
    print(f"| {name} | {float(shown) - float(start):.1f} s{'' if ok == 'shown' else ' ' + ok} | {sum(mine):.2f} s | {max(mine, default=0):.2f} s |")
print((out / "memory.txt").read_text().strip())
