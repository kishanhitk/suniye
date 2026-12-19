#!/usr/bin/env python3
"""Scores the Ask your meetings runs that `run.sh ... library` wrote.

    evals/meeting-summary/score_library.py [--answers] <output folder> ...

For each model it prints, over the questions of the indexed Ask meetings and
of meetings-library/dates.json (a question whose Ask failed counts as wrong):
- right: answers to a fact question that hold the question's `match`.
- right meeting and time: right answers whose sentences that cite the
  fact's own line in the fact's own meeting hold the whole `match`, as
  score_ask.py counts "with its time".
- other meeting: kept sentences that cite a meeting other than the
  question's, to read by hand (a later meeting can repeat a topic).
- no answer: "do not say" for the questions with no answer.
- dates: the date questions whose answer cites the line of the meeting in
  the named month and holds its `match`, with no kept sentence that matches
  a `mustNot` pattern.
"""

import json
import re
import statistics
import sys
from collections import Counter
from pathlib import Path

EVAL_DIR = Path(__file__).resolve().parent
KEPT = {"cited", "moved", "by_words", "from_notes"}


def has_match(text: str, match: list[list[str]]) -> bool:
    lower = text.lower()
    return all(any(re.search(pattern, lower) for pattern in group) for group in match)


def main() -> None:
    meetings = {path.stem: json.loads(path.read_text()) for path in sorted((EVAL_DIR / "meetings-ask").glob("*.json"))}
    dates = json.loads((EVAL_DIR / "meetings-library" / "dates.json").read_text())
    date_questions = {q["id"]: q for q in dates["questions"]}
    show = "--answers" in sys.argv
    print("| Model | Right | Right meeting and time | Other meeting | No answer | Dates | Errors | Median s | Slowest s |")
    print("|---|---|---|---|---|---|---|---|---|")
    rows = []
    for folder in (a for a in sys.argv[1:] if not a.startswith("--")):
        for path in sorted(Path(folder).glob("library-*.json")):
            run = json.loads(path.read_text())
            count = Counter()
            times = []
            for answer in run["answers"]:
                if answer.get("error"):
                    count["errors"] += 1
                    if answer["question"] in date_questions:
                        count["date_total"] += 1
                    else:
                        name, question_id = answer["question"].split("/", 1)
                        kind = next(q["kind"] for q in meetings[name]["questions"] if q["id"] == question_id)
                        count["none_total" if kind in ("none", "near") else "facts"] += 1
                    rows.append((run["model"], answer["question"], "error", answer["error"]))
                    continue
                times.append(answer["seconds"])
                kept = [s for s in answer["sentences"] if s["outcome"] in KEPT]
                plain = " ".join(s["text"] for s in kept)
                if answer["question"] in date_questions:
                    question = date_questions[answer["question"]]
                    count["date_total"] += 1
                    lines = [s for s in kept if s.get("meeting") == question["meeting"] and s.get("citeStart") == question["line"]]
                    right = has_match(" ".join(s["text"] for s in lines), question["match"]) and not any(
                        re.search(pattern, s["text"].lower()) for s in kept for pattern in question.get("mustNot", [])
                    )
                    count["dates"] += right
                    rows.append((run["model"], answer["question"], "right" if right else "WRONG", answer.get("answer")))
                    continue
                name, question_id = answer["question"].split("/", 1)
                meeting = meetings[name]
                question = next(q for q in meeting["questions"] if q["id"] == question_id)
                other = [s for s in kept if s.get("meeting") and s["meeting"] != name]
                count["other"] += len(other)
                if question["kind"] in ("none", "near"):
                    count["none_total"] += 1
                    count["none"] += not kept
                    rows.append((run["model"], answer["question"], "right" if not kept else "WRONG", answer.get("answer")))
                    continue
                count["facts"] += 1
                right = bool(kept) and has_match(plain, question["match"])
                count["right"] += right
                fact = next(f for f in meeting["facts"] if f["id"] == question["fact"])
                start = next(s["audioStart"] for s in meeting["segments"] if s["text"] == fact["text"])
                cited = right and has_match(
                    " ".join(s["text"] for s in kept if s.get("meeting") == name and s.get("citeStart") == start), question["match"]
                )
                count["cited"] += cited
                verdict = ("right" + (", cited" if cited else ", no cite")) if right else "WRONG"
                rows.append((run["model"], answer["question"], verdict + (f", {len(other)} other" if other else ""), answer.get("answer")))
            times = times or [0]
            print(
                f"| {run['model']} | {count['right']}/{count['facts']} | {count['cited']}/{count['facts']} | {count['other']} | "
                f"{count['none']}/{count['none_total']} | {count['dates']}/{count['date_total']} | {count['errors']} | "
                f"{statistics.median(times):.1f} | {max(times):.1f} |"
            )
    if show:
        for model, question, verdict, text in rows:
            print(f"- {model} {question}: {verdict}: {' '.join((text or '').split())[:300]}")


if __name__ == "__main__":
    main()
