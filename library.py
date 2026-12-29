"""library.py <library.json> <folder "meetings" of the app>: written and public calls as finished meetings of the app, on two tracks as
the app records them. All starts move by the same number of weeks, so the last meeting is less than a week old. The action items of the
newer half get checkboxes, as the app writes them since v0.0.100; the older half has plain list items, as older versions wrote them."""
import datetime
import hashlib
import json
import math
import re
import sys
import uuid
from pathlib import Path

RATE = 16_000


def stamp(time: datetime.datetime) -> str:
    return time.astimezone(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")


def with_checkboxes(markdown: str) -> str:
    in_actions, lines = False, []
    for line in markdown.split("\n"):
        if line.startswith("#"):
            in_actions = line.lstrip("# ").strip().lower() in ("action items", "next steps", "next")
        lines.append(re.sub(r"^(\s*[-*+] )(?!\[)", r"\1[ ] ", line) if in_actions else line)
    return "\n".join(lines)


meetings = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
root = Path(sys.argv[2])
starts = [datetime.datetime.fromisoformat(m["startedAt"]) for m in meetings]
weeks = math.floor((datetime.datetime.now(datetime.timezone.utc) - max(starts)) / datetime.timedelta(weeks=1))
middle = sorted(starts)[len(starts) // 2]
lines = 0
for meeting, start in zip(meetings, starts):
    began = start + datetime.timedelta(weeks=weeks)
    ended = stamp(began + datetime.timedelta(seconds=math.ceil(meeting["seconds"])))
    key = uuid.uuid5(uuid.NAMESPACE_URL, "suniye-check-" + meeting["name"])
    record = {
        "audioStart": 0, "callPlayedOnSpeakers": False, "endedAt": ended, "id": str(key).upper(), "microphoneSilences": [], "namedSpeakers": False,
        "pauses": [], "recordingStart": 0, "startedAt": stamp(began), "status": "done", "summaryEngine": "local_model", "summaryOnThisMac": False,
        "templateID": "automatic", "title": meeting["title"], "titleSource": "user", "transcriptWrittenAt": ended,
    }
    if meeting["attendees"]:
        record["event"] = {
            "attendees": meeting["attendees"], "calendarID": "check", "end": ended, "id": {"identifier": meeting["name"], "start": stamp(began)},
            "isAllDay": False, "isDeclined": False, "title": meeting["title"],
        }
    record["tracks"] = ["you", "them"] if any(s["track"] == "them" for s in meeting["segments"]) else ["you"]
    rows = [
        {"audioEnd": s.get("audioEnd", s["audioStart"] + RATE), "audioStart": s["audioStart"], "id": str(uuid.uuid5(key, str(i))).upper(), "text": s["text"], "track": s["track"]}
        for i, s in enumerate(sorted(meeting["segments"], key=lambda s: s["audioStart"]))
    ]
    folder = root / str(key)
    folder.mkdir(parents=True)
    (folder / "meeting.json").write_text(json.dumps(record, ensure_ascii=False), encoding="utf-8")
    (folder / "segments.jsonl").write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows), encoding="utf-8")
    summary = meeting["summaries"]["local"]
    (folder / "summary.md").write_text(with_checkboxes(summary) if start >= middle else summary, encoding="utf-8")
    (folder / "summary-source.json").write_text(json.dumps({"notesDigest": hashlib.sha256(b"").hexdigest(), "transcriptDigest": "", "written": []}))
    lines += len(rows)
print(len(meetings), "meetings with", lines, "lines, the last one of", stamp(max(starts) + datetime.timedelta(weeks=weeks)))
