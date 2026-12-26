"""check_rows.py <expect.json> <results.tsv>: each import against what rows.py expects; one result line for each file and
each page check, then each row.

results.tsv: the file name, a tab, then the meeting folder, or "toast:<texts>", or "none". The page checks read the files that
imports.sh writes next to it: copy-*.txt, export-*.md, r76-*.txt and app.log."""
import re
import datetime
import json
import sys
from pathlib import Path

expect = json.load(open(sys.argv[1]))
results = dict(line.rstrip("\n").split("\t", 1) for line in open(sys.argv[2]) if "\t" in line)
now = datetime.datetime.now(datetime.timezone.utc)
by_row = {}


def date(text):
    return datetime.datetime.fromisoformat(text.replace("Z", "+00:00"))


def check(item):
    want, got = item["expect"], results.get(item["file"], "none")
    if "refused" in want:
        if not got.startswith("toast:"):
            return ["no toast: %s" % got]
        toast = got[len("toast:"):]
        if "Couldn’t import" not in toast:
            return ["the toast has no title \"Couldn’t import\": %s" % toast]
        if want["refused"] != "any" and want["refused"] not in toast:
            return ["the toast does not say \"%s\": %s" % (want["refused"], toast)]
        return []
    if got.startswith("toast:") or got == "none":
        return ["no meeting: %s" % got]
    folder = Path(got)
    meeting = json.load(open(folder / "meeting.json"))
    lines_file = folder / "segments.jsonl"
    segments = [json.loads(line) for line in open(lines_file) if line.strip()] if lines_file.exists() else []
    starts = {}
    for s in segments:
        starts.setdefault(s["audioStart"] // 16000, []).append(s)
    faults = []
    for start, speaker, text in want.get("lines", []):
        found = starts.get(start)
        if not found:
            faults.append("no line at %d s" % start)
            continue
        joined = " ".join(s["text"] for s in found)
        if joined != text:
            faults.append("%d s: text %r, not %r" % (start, joined, text))
        if any(s.get("speaker") != speaker for s in found):
            faults.append("%d s: speaker %r, not %r" % (start, found[0].get("speaker"), speaker))
    for start, end in want.get("ends", []):
        found = starts.get(start)
        if not found or found[-1]["audioEnd"] / 16000 != end:
            faults.append("%d s: ends at %s, not %d" % (start, found and found[-1]["audioEnd"] / 16000, end))
    for start, counts in want.get("pieces", {}).items():
        found = starts.get(int(start), [])
        if [len(s["text"].split()) for s in found] != counts:
            faults.append("%s s: stored lines of %s words, not %s" % (start, [len(s["text"].split()) for s in found], counts))
    expected = {line[0] for line in want.get("lines", [])} | {e[0] for e in want.get("ends", [])} | {int(k) for k in want.get("pieces", {})}
    if set(starts) != expected:
        faults.append("lines at %s s, not %s" % (sorted(starts), sorted(expected)))
    for word in want.get("absent", []):
        if any(word in s["text"] for s in segments):
            faults.append("a line holds %r" % word)
    if "title" in want and meeting.get("title") != want["title"]:
        faults.append("title %r, not %r" % (meeting.get("title"), want["title"]))
    if meeting.get("tracks"):
        faults.append("tracks %s: a transcript import has no audio" % meeting["tracks"])
    if "createdDaysAgo" in want:
        days = (now - date(meeting["startedAt"])).days
        if abs(days - want["createdDaysAgo"]) > 1:
            faults.append("the meeting date is %d days ago, not %d" % (days, want["createdDaysAgo"]))
        written = meeting.get("transcriptWrittenAt")
        if not written or (now - date(written)).days > 0:
            faults.append("transcriptWrittenAt %s is not today" % written)
        if meeting.get("transcriptDeletedAt"):
            faults.append("the transcript was deleted at %s" % meeting["transcriptDeletedAt"])
    return faults


def report(name, rows, faults):
    print("%s %s%s" % ("pass" if not faults else "FAIL", name, "" if not faults else ": " + "; ".join(faults)))
    for row in rows:
        by_row.setdefault(row, []).append(not faults)


def safely(check, *args):
    try:
        return check(*args)
    except Exception as error:  # noqa: BLE001
        return ["the check failed: %r" % error]


for item in expect:
    report(item["file"], item["rows"], safely(check, item))

here = Path(sys.argv[2]).parent


def text(name):
    path = here / name
    return " ".join(path.read_text().split()) if path.exists() else None


def joined(kind):
    faults, got = [], text(kind % "r73-ends")
    if got is None or "Sentence one has" not in got:
        return ["no %s with the text of the meeting" % (kind % "r73-ends")]
    sentences = " ".join("Sentence %s has exactly nine words in it today." % w for w in
                         ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"])
    if sentences not in got:
        faults.append("the 90 words are not one turn")
    if " ".join(["word"] * 69) + " end." not in got:
        faults.append("the long sentence is not one turn")
    return faults


def names(kind):
    faults = []
    named, unnamed = text(kind % "r65-cues"), text(kind % "r71-unnamed")
    if named is None or "Ship it on Friday" not in named:
        faults.append("no %s with the text of r65-cues" % (kind % "r65-cues"))
    else:
        faults += ["%s does not show %s" % (kind % "r65-cues", n) for n in ("Priya", "Rohan", "Marta", "Speaker") if n not in named]
    if unnamed is None or "We have three options" not in unnamed:
        faults.append("no %s with the text of r71-unnamed" % (kind % "r71-unnamed"))
    else:
        faults += ["%s shows %r" % (kind % "r71-unnamed", n) for n in ("Speaker", "Them") if n in unnamed]
    return faults


def page():
    faults = []
    transcript, more = text("r76-transcript.txt"), text("r76-more.txt")
    if transcript is None or "Nobody names this cue" not in transcript:
        faults.append("no Transcript tab of r65-cues")
    elif re.search(r"\[Button (Play|Pause)", transcript):
        faults.append("the Transcript tab has a play button")
    if more is None or "Export as Markdown" not in more:
        faults.append("the More menu did not open")
    elif "Transcribe Again" in more:
        faults.append("the More menu has Transcribe Again")
    folder = results.get("r65-cues.vtt", "")
    log = here / "app.log"
    if not folder.startswith("/") or not log.exists():
        return faults + ["no meeting or no app.log"]
    meeting_id = json.load(open(Path(folder) / "meeting.json"))["id"]
    lines = log.read_text()
    if "meeting imported id=%s audio=false" % meeting_id not in lines:
        faults.append("app.log has no transcript import of %s" % meeting_id)
    if "meeting transcript finished id=%s" % meeting_id in lines:
        faults.append("the transcript model ran for %s" % meeting_id)
    return faults


report("Copy Transcript joins the stored lines of a line", [73], safely(joined, "copy-%s.txt"))
report("Export joins the stored lines of a line", [73], safely(joined, "export-%s.md"))
report("Copy Transcript shows the names of the file", [75], safely(names, "copy-%s.txt"))
report("Export shows the names of the file", [75], safely(names, "export-%s.md"))
report("No play, no Transcribe Again, no transcript model", [76], safely(page))
print("rows: " + ", ".join("%d %s" % (row, "pass" if all(v) else "FAIL") for row, v in sorted(by_row.items())))
