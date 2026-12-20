#!/usr/bin/env python3
"""Scores the summaries that run.sh wrote.

    evals/meeting-summary/score.py [--other] main=<output folder> branch=<output folder> ...

For each run (label, model, meeting) it prints:
- facts: planted facts in the summary, of 6 (see make_meetings.py for the match
  rule; a fact with "unless" does not count when one of those patterns matches)
- other: list items that hold no whole planted fact and share less than 60%
  of the words of each typed note line
- typed: typed note lines that are a summary line word for word, of 4
- placed: of those, the lines under the section where they belong
- heading: "yes" when the heading of the notes is a summary line
- seconds: the time of the summary
"""

import json
import re
import sys
from pathlib import Path

MEETINGS = Path(__file__).resolve().parent / "meetings"
LIST_MARKER = re.compile(r"^\s*(?:[-*+]|\d+[.)])\s+")
WORD = re.compile(r"[a-z0-9']+")
NOTE_OVERLAP = 0.6


def items(body: str) -> list[str]:
    return [LIST_MARKER.sub("", line).strip() for line in body.splitlines() if LIST_MARKER.match(line)]


def lines(body: str) -> list[str]:
    return [LIST_MARKER.sub("", line).strip() for line in body.splitlines() if line.strip() and not line.startswith("#")]


def section_lines(body: str, section: str) -> set[str]:
    inside = False
    found = set()
    for line in body.splitlines():
        if line.startswith("## "):
            inside = line[3:].strip() == section
        elif inside and line.strip():
            found.add(LIST_MARKER.sub("", line).strip())
    return found


def has_fact(text: str, fact: dict) -> bool:
    lower = text.lower()
    return all(any(re.search(pattern, lower) for pattern in group) for group in fact["match"]) and not any(
        re.search(pattern, lower) for pattern in fact.get("unless", [])
    )


def is_note(item: str, note_lines: list[str]) -> bool:
    words = set(WORD.findall(item.lower()))
    for note in note_lines:
        note_words = set(WORD.findall(note.lower()))
        if note_words and len(words & note_words) / len(note_words) >= NOTE_OVERLAP:
            return True
    return False


def score(run: dict, meeting: dict) -> dict:
    if run.get("error"):
        return {"error": run["error"]}
    body = run["summary"]
    facts = meeting["facts"]
    note_lines = meeting["noteLines"]
    summary_items = items(body)
    other = [
        item for item in summary_items
        if not any(has_fact(item, fact) for fact in facts) and not is_note(item, note_lines)
    ]
    summary_lines = set(lines(body))
    return {
        "facts": sum(has_fact(body, fact) for fact in facts),
        "missed": [fact["id"] for fact in facts if not has_fact(body, fact)],
        "other": len(other),
        "other_items": other,
        "typed": sum(note in summary_lines for note in note_lines),
        "placed": sum(note in section_lines(body, meeting["noteSection"]) for note in note_lines),
        "heading": meeting["noteHeading"] in summary_lines,
        "seconds": run["seconds"],
        "parts": run.get("parts"),
    }


def main() -> None:
    meetings = {path.stem: json.loads(path.read_text()) for path in sorted(MEETINGS.glob("*.json"))}
    rows = []
    for argument in (a for a in sys.argv[1:] if not a.startswith("--")):
        label, _, folder = argument.partition("=")
        for path in sorted(p for p in Path(folder).glob("*.json") if not p.name.startswith(("ask-", "library-"))):
            run = json.loads(path.read_text())
            rows.append((label, run["model"], run["meeting"], score(run, meetings[run["meeting"]])))
    print("| Run | Model | Meeting | Facts, of 6 | Missed | Other items | Typed lines word for word, of 4 | In their section | Heading as a line | Seconds |")
    print("|---|---|---|---|---|---|---|---|---|---|")
    for label, model, meeting, result in rows:
        if "error" in result:
            print(f"| {label} | {model} | {meeting} | error: {result['error']} | | | | | | |")
            continue
        print(
            f"| {label} | {model} | {meeting} | {result['facts']} | {' '.join(result['missed']) or '-'} | "
            f"{result['other']} | {result['typed']} | {result['placed']} | {'yes' if result['heading'] else 'no'} | {result['seconds']:.0f} |"
        )
    if "--other" in sys.argv:
        for label, model, meeting, result in rows:
            for item in result.get("other_items", []):
                print(f"{label} {model} {meeting}: {item}")


if __name__ == "__main__":
    main()
