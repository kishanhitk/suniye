"""finish.py <meeting folder> [--people]: gives a recorded meeting the summary that a model would write. The app must not run.
--people also links the meeting to a calendar event with two attendees, so the app has their person pages."""
import json
import sys
from pathlib import Path

folder = Path(sys.argv[1])
(folder / "summary.md").write_text("""## Overview
The team goes through the numbers of the test group and decides the price and the launch of the booking app.

## Decisions
- The price is nine euros a month, and the first month is free.
- The app launches in Germany and Spain on 17 March. Portugal follows in April.

## Action items
- [ ] Daniel updates the price page tomorrow.
- [ ] Maria sends the help page on Monday.
- [ ] Daniel moves the payment button to the top of the page by Thursday.

## Open questions
- When is the translation for Portugal ready?
""", encoding="utf-8")
path = folder / "meeting.json"
meeting = json.loads(path.read_text(encoding="utf-8"))
meeting["status"] = "done"
meeting.pop("summaryFailure", None)
if "--people" in sys.argv[2:]:
    meeting["event"] = {
        "id": {"identifier": "lab-openwork", "start": meeting["startedAt"]},
        "calendarID": "lab",
        "title": meeting["title"],
        "end": meeting["endedAt"],
        "isAllDay": False,
        "isDeclined": False,
        "attendees": [
            {"name": "Daniel Weber", "email": "daniel@northwind.dev", "isMe": False},
            {"name": "Maria Lopez", "email": "maria@northwind.dev", "isMe": False},
        ],
    }
path.write_text(json.dumps(meeting, ensure_ascii=False), encoding="utf-8")
print("the meeting", meeting["title"], "has a summary")
