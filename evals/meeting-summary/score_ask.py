#!/usr/bin/env python3
"""Scores the answers that `run.sh ... ask` wrote.

    evals/meeting-summary/score_ask.py [--answers] <output folder> ...

For each run (model, meeting) it prints, of the questions of make_meetings.py:
- plain, reworded: right answers to the questions with the fact's words, and
  to the questions in other words. An answer is right when it is not the
  "does not say" line and its kept sentences, without their times, hold the
  question's `match`.
- with its time: right answers whose sentences that cite the fact's own line
  hold the whole `match`.
- notes: right answers to questions that only the notes answer, with a
  sentence from the notes that holds the first group of the `match`.
- fact in the request: questions whose fact line was in the request; fewer
  than the right answers means that the search left the fact out.
- no answer: "does not say" for the questions with no answer.
- false no answer: "does not say" for a question with an answer.
- sentences: what the reply check did with the sentences of the replies.
- seconds: median and slowest answer.
Wrong claims with a time are counted by hand from --answers.
"""

import json
import re
import statistics
import sys
from collections import Counter
from pathlib import Path

MEETINGS = Path(__file__).resolve().parent / "meetings-ask"
KEPT = {"cited", "moved", "by_words", "from_notes"}
OUTCOMES = ["cited", "moved", "by_words", "from_notes", "refusal", "irrelevant", "no_line"]


def has_match(text: str, match: list[list[str]]) -> bool:
    lower = text.lower()
    return all(any(re.search(pattern, lower) for pattern in group) for group in match)


def score(run: dict, meeting: dict) -> dict:
    fact_segments = {
        fact["id"]: next(s for s in meeting["segments"] if s["text"] == fact["text"])
        for fact in meeting["facts"]
    }
    questions = {q["id"]: q for q in meeting["questions"]}
    kinds = Counter(q["kind"] for q in meeting["questions"])
    result = {"kinds": kinds, "right": Counter(), "cited": 0, "in_request": 0, "no_answer": 0, "false_no_answer": 0,
              "errors": 0, "times": [], "outcomes": Counter(), "unreadable": 0, "rows": []}
    for answer in run["answers"]:
        question = questions[answer["question"]]
        text = answer.get("answer") or ""
        if answer.get("error"):
            result["errors"] += 1
            result["rows"].append((question["id"], "error", answer["error"], []))
            continue
        result["times"].append(answer["seconds"])
        result["unreadable"] += answer["unreadableTimes"]
        result["outcomes"].update(s["outcome"] for s in answer["sentences"])
        sentences = answer["sentences"]
        kept = [x for x in sentences if x["outcome"] in KEPT]
        plain = " ".join(x["text"] for x in kept)
        if question["kind"] in ("none", "near"):
            right = not kept
            result["no_answer"] += right
            result["rows"].append((question["id"], "right" if right else "WRONG", text, sentences))
            continue
        if question["kind"] != "notes" and fact_segments[question["fact"]]["audioStart"] in set(answer["keptStarts"]):
            result["in_request"] += 1
        if not kept:
            result["false_no_answer"] += 1
            result["rows"].append((question["id"], "WRONG, no answer", text, sentences))
            continue
        first = question["match"][:1]
        if question["kind"] == "notes":
            right = has_match(plain, question["match"]) and any(x["outcome"] == "from_notes" and has_match(x["text"], first) for x in kept)
            result["right"]["notes"] += right
            result["rows"].append((question["id"], "right" if right else "WRONG", text, sentences))
            continue
        right = has_match(plain, question["match"])
        result["right"][question["kind"]] += right
        start = fact_segments[question["fact"]]["audioStart"]
        cited = right and has_match(" ".join(x["text"] for x in kept if x.get("citeStart") == start), question["match"])
        result["cited"] += cited
        result["rows"].append((question["id"], ("right" + (", cited" if cited else ", no cite")) if right else "WRONG", text, sentences))
    return result


def main() -> None:
    meetings = {path.stem: json.loads(path.read_text()) for path in sorted(MEETINGS.glob("*.json"))}
    runs = []
    for folder in (a for a in sys.argv[1:] if not a.startswith("--")):
        for path in sorted(Path(folder).glob("ask-*.json")):
            run = json.loads(path.read_text())
            runs.append((run, score(run, meetings[run["meeting"]])))
    runs.sort(key=lambda item: (item[0]["model"], item[0]["meeting"]))
    print("| Model | Meeting | Plain | Reworded | With its time | Notes | Fact in the request | No answer | False no answer | Errors | Median s | Slowest s |")
    print("|---|---|---|---|---|---|---|---|---|---|---|---|")
    for run, result in runs:
        kinds, right = result["kinds"], result["right"]
        facts = kinds["plain"] + kinds["reworded"]
        times = result["times"] or [0]
        print(
            f"| {run['model']} | {run['meeting']} | {right['plain']}/{kinds['plain']} | {right['reworded']}/{kinds['reworded']} | "
            f"{result['cited']}/{facts} | {right['notes']}/{kinds['notes']} | {result['in_request']}/{facts} | "
            f"{result['no_answer']}/{kinds['none'] + kinds['near']} | {result['false_no_answer']} | {result['errors']} | "
            f"{statistics.median(times):.1f} | {max(times):.1f} |"
        )
    print("\n| Model | Meeting | " + " | ".join(OUTCOMES) + " | Unreadable times |")
    print("|---|---|" + "---|" * (len(OUTCOMES) + 1))
    for run, result in runs:
        print(f"| {run['model']} | {run['meeting']} | " + " | ".join(str(result["outcomes"][o]) for o in OUTCOMES) + f" | {result['unreadable']} |")
    if "--answers" in sys.argv:
        for run, result in runs:
            print(f"\n### {run['model']} {run['meeting']}")
            for question, verdict, text, sentences in result["rows"]:
                print(f"- {question}: {verdict}: {' '.join(text.split())[:300]}")
                for sentence in sentences:
                    print(f"  - {sentence['outcome']} {sentence.get('cite') or '-'}: {' '.join(sentence['text'].split())[:200]}")


if __name__ == "__main__":
    main()
