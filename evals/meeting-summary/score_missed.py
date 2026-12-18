#!/usr/bin/env python3
"""Scores the "What did I miss?" answers that `run.sh ... missed` wrote.

    evals/meeting-summary/score_missed.py [--answers] <output folder> ...

For each run (model, meeting) it prints:
- last fact: a kept item holds the `match` of the meeting's last fact, the
  fact in the window.
- cited: that item cites the fact's own line.
- small talk: kept items that cite a line that is no planted fact. The other
  lines of the eval meetings are small talk.
- pass: the last fact, cited, and no small talk.

The gate is the 4 meetings of GATE on both models; a missing run is a
failure. Read each kept item from --answers by hand too: a fact's `match`
does not check what the item says about it (a decision turned around).
"""

import json
import re
import sys
from pathlib import Path

MEETINGS = Path(__file__).resolve().parent / "meetings-ask"
KEPT = {"cited", "moved", "by_words"}
GATE = [(model, meeting) for model in ("apple", "local") for meeting in ("A-45", "A-120", "B-45", "B-120")]


def has_match(text: str, match: list[list[str]]) -> bool:
    lower = text.lower()
    return all(any(re.search(pattern, lower) for pattern in group) for group in match)


def score(run: dict, meeting: dict) -> dict:
    fact_starts = {s["audioStart"] for s in meeting["segments"] if s["text"] in {f["text"] for f in meeting["facts"]}}
    last = meeting["facts"][-1]
    last_start = next(s["audioStart"] for s in meeting["segments"] if s["text"] == last["text"])
    answer = run["answers"][0]
    if answer.get("error"):
        return {"error": answer["error"], "found": False, "cited": False, "small_talk": 0, "items": 0, "seconds": answer["seconds"], "answer": answer}
    kept = [s for s in answer["sentences"] if s["outcome"] in KEPT]
    holding = [s for s in kept if has_match(s["text"], last["match"])]
    return {
        "error": None,
        "found": bool(holding),
        "cited": any(s["citeStart"] == last_start for s in holding),
        "small_talk": sum(1 for s in kept if s["citeStart"] not in fact_starts),
        "items": len(kept),
        "seconds": answer["seconds"],
        "answer": answer,
    }


def main() -> None:
    meetings = {path.stem: json.loads(path.read_text()) for path in sorted(MEETINGS.glob("*.json"))}
    folders = [a for a in sys.argv[1:] if not a.startswith("--")]
    for folder in folders:
        if not Path(folder).is_dir():
            sys.exit(f"No folder: {folder}")
    results = []
    for folder in folders:
        for path in sorted(Path(folder).glob("missed-*.json")):
            run = json.loads(path.read_text())
            if (run["model"], run["meeting"]) in GATE:
                results.append((folder, run["model"], run["meeting"], score(run, meetings[run["meeting"]])))
    results.sort(key=lambda item: item[:3])
    print("| Folder | Model | Meeting | Last fact | Cited | Small talk | Items | Seconds | Pass |")
    print("|---|---|---|---|---|---|---|---|---|")
    for folder, model, meeting, result in results:
        ok = result["found"] and result["cited"] and result["small_talk"] == 0
        if result["error"]:
            print(f"| {folder} | {model} | {meeting} | error | - | - | - | {result['seconds']:.1f} | no |")
            continue
        print(
            f"| {folder} | {model} | {meeting} | {'yes' if result['found'] else 'no'} | {'yes' if result['cited'] else 'no'} | "
            f"{result['small_talk']} | {result['items']} | {result['seconds']:.1f} | {'yes' if ok else 'no'} |"
        )
    for folder in folders:
        runs = {(model, meeting): result for f, model, meeting, result in results if f == folder}
        missing = [pair for pair in GATE if pair not in runs]
        passed = sum(1 for pair in GATE if pair in runs and runs[pair]["found"] and runs[pair]["cited"] and runs[pair]["small_talk"] == 0)
        print(f"\n{folder}: pass {passed} of {len(GATE)}" + (f"; missing: {', '.join(' '.join(pair) for pair in missing)}" if missing else ""))
    if "--answers" in sys.argv:
        for folder, model, meeting, result in results:
            answer = result["answer"]
            print(f"\n## {folder} {model} {meeting}\n\nReply:\n{answer.get('raw') or answer.get('error')}\n\nSentences:")
            for sentence in answer["sentences"]:
                print(f"- {sentence['outcome']} [{sentence.get('cite') or '-'}] {sentence['text']}")


if __name__ == "__main__":
    main()
