"""events.py <start of the call, seconds since 1970> [added]: prints a calendar file with the events of a user around this
call, or, with "added", only one event that the organizer adds later."""
import sys
from datetime import datetime, timedelta, timezone

now = datetime.now(timezone.utc).replace(second=0, microsecond=0)
call = datetime.fromtimestamp(int(sys.argv[1]), timezone.utc)
PEOPLE = {"Priya Shah": "priya@example.com", "Daniel Cole": "daniel@example.com", "Meera Nair": "meera@example.com",
          "Tom Okafor": "tom@example.com", "Dana Brooks": "dana@example.com"}


def stamp(time):
    return time.strftime("%Y%m%dT%H%M%SZ")


def event(uid, title, start, minutes, people=(), *more):
    lines = ["BEGIN:VEVENT", f"UID:{uid}@example.com", f"DTSTAMP:{stamp(now)}", f"SUMMARY:{title}",
             f"DTSTART:{stamp(start)}", f"DTEND:{stamp(start + timedelta(minutes=minutes))}"]
    lines += [f"ORGANIZER;CN={people[0]}:mailto:{PEOPLE[people[0]]}"] if people else []
    lines += [f"ATTENDEE;CN={name};CUTYPE=INDIVIDUAL;PARTSTAT=ACCEPTED:mailto:{PEOPLE[name]}" for name in people]
    return [*lines, *more, "END:VEVENT"]


day = now.replace(hour=0, minute=0)
rows = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Suniye check//EN", "CALSCALE:GREGORIAN", "METHOD:PUBLISH"]
if "added" in sys.argv:
    rows += event("added", "Budget check", call + timedelta(minutes=45), 15, ("Tom Okafor",))
else:
    rows += event("sync", "Weekly product sync", call - timedelta(days=7), 30, ("Priya Shah", "Daniel Cole"),
                  "RRULE:FREQ=WEEKLY;COUNT=8", "LOCATION:https://us02web.zoom.us/j/82345678901")
    rows += event("one", "1:1 with Meera", call + timedelta(hours=2), 30, ("Meera Nair",),
                  "DESCRIPTION:Join with Google Meet: https://meet.google.com/abc-defg-hij")
    rows += event("focus", "Focus block", now - timedelta(minutes=30), 90)
    rows += event("review", "Design review", day + timedelta(days=1, hours=10), 60, tuple(PEOPLE), "LOCATION:Room 4\\, second floor")
    rows += event("canceled", "Canceled call", call + timedelta(hours=1), 30, ("Priya Shah",), "STATUS:CANCELLED")
    rows += ["BEGIN:VEVENT", "UID:holiday@example.com", f"DTSTAMP:{stamp(now)}", "SUMMARY:Company holiday",
             f"DTSTART;VALUE=DATE:{day:%Y%m%d}", f"DTEND;VALUE=DATE:{day + timedelta(days=1):%Y%m%d}", "END:VEVENT"]
rows += ["END:VCALENDAR"]
print("\r\n".join(rows))
