"""Usage: data.py <home> <count>. The meetings of listsearch/data.py with people, companies, series, folders, action items and a Trash."""
import json
import os
import random
import subprocess
import sys
import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path

home, count = Path(sys.argv[1]), int(sys.argv[2])
subprocess.run([sys.executable, "-I", str(Path(__file__).resolve().parent.parent / "listsearch/data.py"), str(home), str(count)], check=True)
root = home / "Library/Application Support/Suniye/meetings"
assert os.environ.get("GITHUB_ACTIONS") == "true", "only for a GitHub machine"
pick = random.Random(7)
FIRST = "Aditi Ben Carla Dev Elif Farid Greta Hana Ivan Jaya Karim Lena Marco Nadia Omar Pia Quentin Rosa Samir Tara Uma Viktor Wendy Yusuf Zoe".split()
LAST = "Shah Costa Meyer Okoro Lind Rao".split()
COMPANIES = [f"{name}.example" for name in "northwind acme globex initech umbra stark wayne tyrell cyberdyne hooli vandelay wonka soylent massive aperture".split()]
people = [(f"{f} {l}", f"{f}.{l}@{COMPANIES[(i * 6 + j) % len(COMPANIES)]}".lower()) for i, f in enumerate(FIRST) for j, l in enumerate(LAST)]
priya = ("Priya Shah", "priya.shah@northwind.example")
SERIES = ["weekly-sync", "standup", "design-review", "hiring", "budget", "one-on-one"]
stamp = lambda t: t.strftime("%Y-%m-%dT%H:%M:%S.000Z")
folders = [{"id": str(uuid.uuid5(uuid.NAMESPACE_URL, f"suniye-folder-{n}")).upper(), "name": n, "meetingIDs": [], "addsSeries": [], "declinedSeries": []} for n in ("Product", "Hiring", "Customers", "Finance")]
paths = sorted(root.glob("*-5a11-*/meeting.json"), key=lambda p: json.loads(p.read_text())["startedAt"], reverse=True)
for n, path in enumerate(paths):
    record = json.loads(path.read_text())
    others = pick.sample(people, pick.randint(1, 6)) + ([priya] if n % 3 == 0 else [])
    attendees = [{"name": "Kai Test", "email": "you@example.com", "isMe": True}] + [{"name": a, "email": b, "isMe": False} for a, b in others]
    record["event"] = {"attendees": attendees, "calendarID": "e2e", "end": record["endedAt"], "id": {"identifier": f"pages-{n}", "start": record["startedAt"]}, "isAllDay": False, "isDeclined": False, "title": record["title"]}
    if n % 5 < 2:
        record["event"]["seriesID"] = SERIES[n % 6]
    if n % 40 == 39:
        record["trashedAt"] = stamp(datetime.now(timezone.utc) - timedelta(days=n % 20))
    path.write_text(json.dumps(record))
    folders[0 if n % 2 else 1 + n % 3]["meetingIDs"].append(record["id"])
    items = "".join(f"- [{'x' if (n + k) % 3 else ' '}] {others[k % len(others)][0]} sends the {w} for meeting {n}\n" for k, w in enumerate(("notes", "numbers", "contract")))
    summary = path.parent / "summary.md"
    summary.write_text(summary.read_text().split("\n## Action items")[0] + "\n## Action items\n" + items)
(root / "folders.json").write_text(json.dumps({"folders": folders}))
print(f"{len(paths)} meetings, {len(people) + 1} people, {len(COMPANIES)} companies, {[len(f['meetingIDs']) for f in folders]} in folders")
