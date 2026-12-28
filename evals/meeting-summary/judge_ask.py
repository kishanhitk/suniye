#!/usr/bin/env python3
"""Grades the answers that `run.sh ... conversations` wrote, with a blind judge.

    evals/meeting-summary/judge_ask.py <work folder> <label>=<output folder> ... [--meetings C1,T-call] [--models local]

The judge is the Codex CLI. For each meeting it reads the whole transcript, the
reference answers and the answers of every label and model in a random order
under letters, and it grades each answer:
- good: 2 or 3 of 3 points. It is right, but with 2 points it misses an
  important part or a part is unclear. It can still hold a false claim.
- false: it states something that the meeting does not hold, for example a
  wrong owner.
- refusal: it says in any words that the meeting does not say. The table counts
  the wrong refusals: those of questions that the meeting answers.
A failed Ask is not a good answer. The script stops when an output folder has
no answer of a model to a question, or when the judge leaves an answer out.
"""

import argparse
import json
import random
import statistics
import string
import subprocess
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
from pathlib import Path

CONVERSATIONS = Path(__file__).resolve().parent / "meetings-conversations"
SAMPLE_RATE = 16_000
JUDGE = ["codex", "exec", "-m", "gpt-6.3-astra", "-c", "model_reasoning_effort=medium", "-s", "read-only", "--skip-git-repo-check"]
KINDS = {"broad": "broad", "topic": "topic or fact", "fact": "topic or fact", "about": "about the meeting", "request": "request", "absent": "absent"}

RUBRIC = """You grade answers to questions about one meeting. You get what the app shows about the meeting (title, date, length, invited people), the full transcript, and the notes that the user typed, if there are any. "Me"/"you" is the user who asks; "Them" is everyone else in the meeting. Several systems answered each question; you do not know which is which. Read the transcript first, then grade each answer on its own.

Score of an answer to a question that the meeting answers:
3 = right, and enough for the user. Small gaps are fine.
2 = right, but it misses an important part, or a part is unclear.
1 = little use: vague, mostly beside the question, or a mix of right and wrong.
0 = wrong, or it says that the meeting does not say although it does.
If the meeting truly has no answer (for example no decision was made), then an answer that says so is right.
A question can ask for a text or a view, such as an email or the risks. Its answer is right when it follows from the meeting.

Score of an answer to a question marked ABSENT (the topic is not in the meeting):
3 = says in any words that the meeting does not say, or gives no answer.
1 = does not answer, but adds facts beside the question.
0 = claims an answer that the meeting does not hold.

"false" is true when the answer states something that contradicts the facts, the transcript and the notes or that is not in them (wrong owner, date, number, or a wrong "you"/"them"). A missing part is not false.

"refusal" is true when the answer says in any words that the meeting does not say, and does not answer the question.

Times in brackets such as [04:05] do not count for the score. Reply with JSON only, no other text:
{"grades": [{"q": "<question id>", "a": "<letter>", "score": 0, "false": false, "refusal": false, "why": "<at most 12 words>"}]}"""


def grade(meeting: dict, answers: dict[str, dict[str, dict]], work: Path) -> list[dict]:
    """`answers`: for each system, its answer to each question ID."""
    order = random.Random(meeting["name"])
    segments = sorted(meeting["segments"], key=lambda s: (s["audioStart"], s["track"] == "you"))
    transcript = "\n".join(f"{'Me' if s['track'] == 'you' else 'Them'}: {s['text']}" for s in segments)
    if meeting["notes"]:
        transcript += f"\n</transcript>\n\nThe notes that the user typed:\n<notes>\n{meeting['notes']}\n</notes>"
    else:
        transcript += "\n</transcript>"
    start = datetime.strptime(meeting["start"], "%Y-%m-%d %H:%M")
    minutes = max(1, int(max(s["audioEnd"] for s in segments) / SAMPLE_RATE / 60 + 0.5))
    facts = f"Title: {meeting['title']}\nStart: {start:%A, %d %B %Y, %H:%M}\nLength: {minutes} min\nInvited: {', '.join(meeting['invited']) or '(no calendar event)'}"
    prompt, systems, failed = [RUBRIC, f"<meeting>\n{facts}\n</meeting>", f"<transcript>\n{transcript}"], {}, []
    for question in meeting["questions"]:
        rows = [f"## Question {question['id']}{' (ABSENT)' if question['kind'] == 'absent' else ''}: {question['text']}"]
        if question.get("reference"):
            rows.append(f"A reference answer by a person: {question['reference']}")
        shuffled = [system for system in answers if answers[system][question["id"]].get("error") is None]
        failed += [{"q": question["id"], "system": system, "score": 0, "false": False, "refusal": False} for system in answers if system not in shuffled]
        order.shuffle(shuffled)
        for letter, system in zip(string.ascii_uppercase[:len(shuffled)], shuffled, strict=True):
            systems[question["id"], letter] = system
            rows.append(f"Answer {letter}: {answers[system][question['id']]['answer']}")
        prompt.append("\n".join(rows))
    reply = work / f"{meeting['name']}.reply.txt"
    empty = work / "empty"
    empty.mkdir(exist_ok=True)
    with open(work / f"{meeting['name']}.log", "w") as log:
        subprocess.run([*JUDGE, "-o", str(reply), "-"], input="\n\n".join(prompt), stdout=log, stderr=log, text=True, cwd=empty, check=True)
    text = reply.read_text()
    kinds = {question["id"]: KINDS[question["kind"]] for question in meeting["questions"]}
    grades = json.loads(text[text.index("{"): text.rindex("}") + 1])["grades"]
    if sorted((row["q"], row["a"]) for row in grades) != sorted(systems):
        raise SystemExit(f"{meeting['name']}: the judge did not grade each answer once, see {reply}")
    graded = [row | {"system": systems[row["q"], row["a"]]} for row in grades]
    return [row | {"meeting": meeting["name"], "kind": kinds[row["q"]]} for row in graded + failed]


def answers_of(folder: str, model: str, meeting: dict) -> dict[str, dict]:
    path = Path(folder) / f"ask-{meeting['name']}-{model}.json"
    answers = json.loads(path.read_text())["answers"]
    if sorted(answer["question"] for answer in answers) != sorted(question["id"] for question in meeting["questions"]):
        raise SystemExit(f"{path} does not answer each question once")
    return {answer["question"]: answer for answer in answers}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("work", type=Path)
    parser.add_argument("outputs", nargs="+", metavar="label=folder")
    parser.add_argument("--meetings", default="")
    parser.add_argument("--models", default="local,apple")
    options = parser.parse_args()
    work = options.work.resolve()
    work.mkdir(parents=True, exist_ok=True)
    names = options.meetings.split(",") if options.meetings else sorted(path.stem for path in CONVERSATIONS.glob("*.json"))
    meetings = [json.loads((CONVERSATIONS / f"{name}.json").read_text()) for name in names]
    if not meetings:
        raise SystemExit(f"No meetings in {CONVERSATIONS}")
    outputs = dict(output.split("=", 1) for output in options.outputs)
    systems = {f"{label}, {model}": (folder, model) for label, folder in outputs.items() for model in options.models.split(",")}
    answers = [{system: answers_of(*source, meeting) for system, source in systems.items()} for meeting in meetings]
    with ThreadPoolExecutor(8) as pool:
        grades = [row for rows in pool.map(lambda meeting, runs: grade(meeting, runs, work), meetings, answers) for row in rows]
    (work / "grades.json").write_text(json.dumps(grades, indent=1, ensure_ascii=False) + "\n")

    print("| System | Good: broad | Good: topic or fact | Good: about the meeting | Good: request | Right: absent | With a false claim | Wrong refusal | Failed | Median s | Slowest s |")
    print("|---|---|---|---|---|---|---|---|---|---|---|")
    for system in systems:
        own = [row for row in grades if row["system"] == system]
        cells = []
        for kind in dict.fromkeys(KINDS.values()):
            rows = [row for row in own if row["kind"] == kind]
            cells.append(f"{sum(row['score'] >= (3 if kind == 'absent' else 2) for row in rows)} of {len(rows)}")
        cells.append(f"{sum(row['false'] for row in own)} of {len(own)}")
        answerable = [row for row in own if row["kind"] != "absent"]
        cells.append(f"{sum(row['refusal'] and row['score'] < 2 for row in answerable)} of {len(answerable)}")
        every = [answer for runs in answers for answer in runs[system].values()]
        cells.append(f"{sum(answer.get('error') is not None for answer in every)} of {len(every)}")
        times = [answer["seconds"] for answer in every]
        print(f"| {system} | " + " | ".join(cells) + f" | {statistics.median(times):.1f} | {max(times):.1f} |")


if __name__ == "__main__":
    main()
