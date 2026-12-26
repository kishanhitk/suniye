"""same.py <eval result> <eval result>: compares the texts and the times of two runs of the Magic Format cases."""
import json
import sys


def read(path):
    data = json.load(open(path))
    rows = data if isinstance(data, list) else data.get("results") or [row for run in data["runs"] for row in run["results"]]
    return rows


first, second = map(read, sys.argv[1:3])
assert [r["id"] for r in first] == [r["id"] for r in second]
different = [(a, b) for a, b in zip(first, second) if a["actual"] != b["actual"]]
print(f"{len(first)} texts, {len(different)} different, passed {sum(r['passed'] for r in first)} and {sum(r['passed'] for r in second)}, errors {sum(bool(r['error']) for r in first)} and {sum(bool(r['error']) for r in second)}")
for a, b in different[:20]:
    print(a["id"], "|", repr(a["actual"]), "|", repr(b["actual"]))
for name, rows in zip(sys.argv[1:3], (first, second)):
    times = sorted(r["latency_ms"] for r in rows if r["latency_ms"])
    print(name, "median", times[len(times) // 2], "ms, 90%", times[int(len(times) * 0.9)], "ms")
