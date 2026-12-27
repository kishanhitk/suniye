"""ping.py <ping.txt> <press time>: the longest time between two answers of the app's main thread after the press.

Each line of ping.txt is "<time the ask was sent> <output of ui ping>", for example "1798329653.013 answers in 4 ms".
"""

import itertools
import re
import sys

answers = []
with open(sys.argv[1], encoding="utf-8") as lines:
    for line in lines:
        sent, _, result = line.partition(" ")
        found = re.match(r"answers in (\d+) ms", result)
        if found:
            answers.append(float(sent) + int(found.group(1)) / 1000)

press = float(sys.argv[2])
before = [t for t in answers if t <= press]
after = [t for t in answers if t > press]
if not before or not after:
    print(f"no answer {'before' if not before else 'after'} the press ({len(answers)} answers)")
    sys.exit()
times = [before[-1]] + after
gap, start = max((b - a, a) for a, b in itertools.pairwise(times))
print(f"{gap:.1f} s, from {start - press:+.1f} s after the press ({len(after)} answers after it)")
