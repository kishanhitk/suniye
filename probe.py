"""probe.py ask <command>... | search <file for the list> <process of WindowServer>: talks with probe.dylib. "search" hides the layers of the
app part by part and measures WindowServer, until it knows the layers that make macOS draw without end."""
import os
import subprocess
import sys
import time
from pathlib import Path

FOLDER = Path("/tmp/probe")
LIMIT_SECONDS = 540
started = time.monotonic()
FOLDER.mkdir(exist_ok=True)


def ask(command: str) -> str:
    answer = FOLDER / "answer"
    answer.unlink(missing_ok=True)
    (FOLDER / "new").write_text(command)
    os.replace(FOLDER / "new", FOLDER / "command")
    end = time.monotonic() + 15
    while time.monotonic() < end:
        if answer.exists():
            return answer.read_text()
        time.sleep(0.05)
    return "!! no answer"


def used(process: str) -> float:
    minutes, seconds = subprocess.run(["ps", "-o", "time=", "-p", process], capture_output=True, text=True, check=True).stdout.strip().rsplit(":", 1)
    return sum(int(part) * 60 ** (i + 1) for i, part in enumerate(reversed(minutes.split(":")))) + float(seconds)


def load(seconds: float = 2.5) -> float:
    if "PROBE_FAKE" in os.environ:
        return fake()
    time.sleep(0.8)
    before, at = used(sys.argv[3]), time.monotonic()
    time.sleep(seconds)
    return 100 * (used(sys.argv[3]) - before) / (time.monotonic() - at)


def read(file: str) -> dict[int, dict]:
    rows = {}
    for line in Path(file).read_text().splitlines():
        parts = line.split(" ", 3)
        if len(parts) == 4 and parts[0].isdigit():
            rows[int(parts[0])] = {"parent": int(parts[1]), "text": parts[3], "kids": []}
    for number, row in rows.items():
        if row["parent"] in rows:
            rows[row["parent"]]["kids"].append(number)
    return rows


def fake() -> float:
    """For a test of the search: a shown layer with an animation, and only shown layers above it, make the load."""
    ask("list /tmp/probe/fake.txt")
    rows = read("/tmp/probe/fake.txt")
    for number, row in rows.items():
        if "ANIMATION" in row["text"]:
            while number in rows and "hidden=0" in rows[number]["text"]:
                number = rows[number]["parent"]
            if number not in rows:
                return 100
    return 0


def search(file: str) -> None:
    print(ask(f"list {file}"), flush=True)
    rows = read(file)
    base = load(4)
    print(f"the load at the start: {base:.0f}%", flush=True)
    if base < 30:
        print("too low for a search")
        return
    limit = base / 2

    def chain(number: int) -> None:
        while number in rows:
            print(f"      {number} {rows[number]['text'][:420]}")
            number = rows[number]["parent"]

    def found(number: int, why: str) -> None:
        print(f"FOUND {number}: {why}")
        chain(number)
        sys.stdout.flush()

    def look(number: int) -> None:
        if time.monotonic() - started > LIMIT_SECONDS:
            print(f"!! no time left at {number}")
            return
        kids = [k for k in rows[number]["kids"] if "hidden=0" in rows[k]["text"]]
        if not kids:
            found(number, "a layer with no shown parts")
            return
        names = " ".join(map(str, kids))
        ask(f"hide {names}")
        rest = load()
        if rest > limit:
            found(number, f"{rest:.0f}% with all its parts hidden")
            ask(f"show {names}")
            return
        if len(kids) == 1:
            ask(f"show {names}")
            look(kids[0])
            return
        hits = 0
        for kid in kids:
            ask(f"show {kid}")
            alone = load()
            print(f"   {number} -> {kid} alone: {alone:.0f}%  {rows[kid]['text'][:110]}", flush=True)
            if alone > limit:
                hits += 1
                look(kid)
            ask(f"hide {kid}")
        ask(f"show {names}")
        if not hits:
            found(number, "only its parts together make the load")

    roots = [number for number, row in rows.items() if row["parent"] < 0]
    names = " ".join(map(str, roots))
    ask(f"hide {names}")
    print(f"with all windows of the app hidden: {load():.0f}%", flush=True)
    for root in roots:
        ask(f"show {root}")
        alone = load()
        print(f"window {root} alone: {alone:.0f}%  {rows[root]['text'][:110]}", flush=True)
        if alone > limit:
            look(root)
        ask(f"hide {root}")
    ask(f"show {names}")
    print(f"the load with all shown again: {load(4):.0f}%, {time.monotonic() - started:.0f} s")


if sys.argv[1] == "ask":
    print(ask(" ".join(sys.argv[2:])))
else:
    search(sys.argv[2])
