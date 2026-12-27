"""cal_events.py <scenario> <start, seconds since 1970>: prints a calendar file for one calendar step.
The times of the events count from the start. The scenarios: plans, series, reminders, cards."""
import sys
from datetime import datetime, timedelta, timezone

scenario, base = sys.argv[1], datetime.fromtimestamp(int(sys.argv[2]), timezone.utc)
now = datetime.now(timezone.utc).replace(microsecond=0)
PEOPLE = {"Priya Shah": "priya@example.com", "Daniel Cole": "daniel@example.com", "Meera Nair": "meera@example.com",
          "Tom Okafor": "tom@example.com"}
ZOOM = "LOCATION:https://us02web.zoom.us/j/82345678901"


def stamp(time):
    return time.strftime("%Y%m%dT%H%M%SZ")


def event(uid, title, minutes_from_base, minutes, people=(), *more):
    start = base + timedelta(minutes=minutes_from_base)
    lines = ["BEGIN:VEVENT", f"UID:{uid}-{int(base.timestamp())}@example.com", f"DTSTAMP:{stamp(now)}",
             f"SUMMARY:{title}", f"DTSTART:{stamp(start)}", f"DTEND:{stamp(start + timedelta(minutes=minutes))}"]
    lines += [f"ORGANIZER;CN={people[0]}:mailto:{PEOPLE[people[0]]}"] if people else []
    lines += [f"ATTENDEE;CN={name};CUTYPE=INDIVIDUAL;PARTSTAT=ACCEPTED:mailto:{PEOPLE[name]}" for name in people]
    return [*lines, *more, "END:VEVENT"]


rows = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Suniye check//EN", "CALSCALE:GREGORIAN", "METHOD:PUBLISH"]
if scenario == "plans":
    rows += event("planreview", "Plan review", 3, 2, ("Priya Shah",))
    # No organizer: an EventKit save did not move this event while another person was its organizer.
    rows += event("vendor", "Vendor call", 40, 30)
    rows += event("retro", "Retro", 7, 2, ("Daniel Cole",))
    rows += event("partner", "Partner sync", 7, 2, ("Meera Nair",))
    rows += event("recordme", "Record me", 10, 10, ("Priya Shah",))
elif scenario == "series":
    # Eight weeks back, then each week; the meeting of today starts 25 minutes after the start.
    rows += event("weekly", "Weekly product sync", 25 - 8 * 7 * 24 * 60, 30, ("Priya Shah", "Daniel Cole"),
                  "RRULE:FREQ=WEEKLY;COUNT=12")
elif scenario == "reminders":
    # A recording that a user starts links to the nearest start, so each one gets an event of its own with no people
    # and no call link, which has no reminder. The call before "Call then" links to "Standup", which runs then.
    MEET = "LOCATION:https://meet.google.com/abc-defg-hij"
    rows += event("menu", "Menu check", 5, 5, ("Priya Shah",), ZOOM)
    rows += event("joinonly", "Join only", 9, 5, ("Daniel Cole",), ZOOM)
    rows += event("solo1", "Solo one", 11, 10)
    rows += event("keepgoing", "Keep going", 14, 5, ("Meera Nair",), ZOOM)
    rows += event("stopjoin", "Stop and join", 19, 5, ("Tom Okafor",), ZOOM)
    rows += event("solo2", "Solo two", 23, 2)
    rows += event("fewwords", "After few words", 26, 2, ("Priya Shah",), ZOOM)
    rows += event("standup", "Standup", 29, 6, ("Daniel Cole", "Meera Nair"), ZOOM)
    rows += event("callthen", "Call then", 33, 5, ("Tom Okafor",), MEET)
    rows += event("callcard", "Call card", 40, 3, ("Meera Nair",), ZOOM)
    rows += event("recordonly", "Record only", 46, 5, ("Priya Shah",), ZOOM)
elif scenario == "cards":
    rows += event("menu", "Menu check", 3, 5, ("Priya Shah",), ZOOM)
    rows += event("joinonly", "Join only", 6, 5, ("Daniel Cole",), ZOOM)
    rows += event("recordonly", "Record only", 9, 5, ("Priya Shah",), ZOOM)
else:
    sys.exit(f"no scenario {scenario}")
rows += ["END:VCALENDAR"]
print("\r\n".join(rows))
