#!/usr/bin/env python3
"""Scores the recipe runs of run.sh (task recipe) against the planted facts.

For "List action items" the expected facts are the action facts of the
meeting; for "Decisions", its decision facts. A fact is found when a kept
item matches every group of its patterns; its time is right when the item
cites the fact's line. Items that match no fact are listed for a reading by
hand, with their time or, with no time, their outcome (such as a frame
line): they can be right (a task that the filler talk holds) or wrong. The
follow-up emails are printed whole for a reading by hand.

    evals/meeting-summary/score_recipe.py --answers <output folder>
"""
import argparse
import json
import re
from pathlib import Path

EVAL_DIR = Path(__file__).resolve().parent
EXPECTED_KIND = {"action-items": "action", "decisions": "decision"}


def matches(text, groups):
    return all(any(re.search(pattern, text, re.IGNORECASE) for pattern in group) for group in groups)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--answers", required=True)
    args = parser.parse_args()
    meetings = {m["name"]: m for m in (json.loads(p.read_text()) for p in (EVAL_DIR / "meetings").glob("*.json"))}
    print("| Meeting | Model | Recipe | Facts found | Right times | Other items | Seconds |")
    print("|---|---|---|---|---|---|---|")
    others = []
    emails = []
    for path in sorted(Path(args.answers).glob("recipe-*.json")):
        run = json.loads(path.read_text())
        meeting = meetings[run["meeting"]]
        starts = {segment["text"]: segment["audioStart"] for segment in meeting["segments"]}
        for answer in run["answers"]:
            if answer["recipe"] == "follow-up-email":
                emails.append((run["meeting"], run["model"], answer.get("answer") or answer.get("error")))
                continue
            kind = EXPECTED_KIND.get(answer["recipe"])
            if kind is None:
                continue
            facts = [fact for fact in meeting["facts"] if fact["kind"] == kind]
            kept = [s for s in answer["sentences"] if s["outcome"] not in ("refusal", "irrelevant", "no_line")]
            found = 0
            right = 0
            used = set()
            for fact in facts:
                hits = [i for i, s in enumerate(kept) if matches(s["text"], fact["match"])]
                if not hits:
                    continue
                found += 1
                used.update(hits)
                if any(kept[i].get("citeStart") == starts.get(fact["text"]) for i in hits):
                    right += 1
            rest = [s for i, s in enumerate(kept) if i not in used]
            others += [(run["meeting"], run["model"], answer["recipe"], s["text"], s.get("cite") or s["outcome"]) for s in rest]
            error = f" ({answer['error']})" if answer.get("error") else ""
            ids = ", ".join(fact["id"] for fact in facts)
            print(f"| {run['meeting']} | {run['model']} | {answer['recipe']} | {found} of {len(facts)} ({ids}){error} | {right} | {len(rest)} | {answer['seconds']:.0f} |")
    print("\n## Other items\n")
    for meeting, model, recipe, text, cite in others:
        print(f"- {meeting} {model} {recipe}: {text} [{cite}]")
    print("\n## Follow-up emails\n")
    for meeting, model, text in emails:
        print(f"### {meeting} {model}\n\n{text}\n")


if __name__ == "__main__":
    main()
