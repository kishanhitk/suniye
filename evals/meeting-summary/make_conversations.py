#!/usr/bin/env python3
"""Writes meetings-conversations/: what a user really asks, about real talk.

- 4 public meetings of QMSum (MIT license, pinned commit), 19 to 64 minutes.
  The user is one person of the meeting; everyone else is the call.
- The calls and talks of conversations/, which we wrote: 24 seconds to 20
  minutes, English, Hindi and Hinglish, one with typed notes. A call with no
  questions of its own, F1, is only for the sets of meetings-library/.

Each meeting has the facts that the app shows about it (title, start, invited
people), broad questions ("What did we decide?"), questions about its
topics or facts with a reference answer, and questions that it does not answer.
The written ones also have questions about the meeting itself ("Who was in this
meeting?") and requests for a text or a view ("Write a follow-up email.").
"""

import hashlib
import json
import re
import shutil
import urllib.request
from collections import Counter
from collections.abc import Iterator
from pathlib import Path

ROOT = Path(__file__).resolve().parent
SOURCE = "https://raw.githubusercontent.com/Yale-LILY/QMSum/83d7768c1f2b4dfeb091385d3dc7e239b8e5bb7e/data"
FILES = {
    "Product/jsonl/val.jsonl": "6cb3e5acb654b46b677c5881605bbbe9e6ff6ed28c807ce6600172515d883639",
    "Product/jsonl/test.jsonl": "682d74d4ebe12a456303349f0004b43d3151c720500d22354a9f04b03e739222",
    "Academic/jsonl/val.jsonl": "9483bb9826b7076d58276fdedd6e11e60c15568285694fb25a5e87b40e862ece",
    "Committee/jsonl/val.jsonl": "1c2e091fb8a327bcebf3ea89950d7453e044444010f80a71c0088438326d12a0",
}
SAMPLE_RATE = 16_000
WORDS_PER_SECOND = 2.6
WORDS_PER_LINE = 55
NOT_SAID = "This meeting does not say."

BROAD = {
    "u-about": "What was this meeting about?",
    "u-decide": "What did we decide?",
    "u-actions": "What are the action items?",
    "u-next": "What are my next steps?",
    "u-open": "What questions are still open?",
    "u-them": "What did the other person say?",
}
# file, row, the numbers of its questions, the questions that it does not answer
PUBLIC = {
    "Productval5": ("Product/jsonl/val.jsonl", 5, [0, 1, 3], [
        "What did we decide about the office lease?", "Who is on vacation next week?",
        "What did the lawyers say about the contract?", "When does the remote control launch in Japan?",
    ]),
    "Producttest2": ("Product/jsonl/test.jsonl", 2, [0, 1, 2], [
        "What did we decide about the office lease?", "Who will hire the new accountant?",
        "What did the lawyers say about the contract?", "Which shop will sell the remote control first?",
    ]),
    "Academicval4": ("Academic/jsonl/val.jsonl", 4, [0, 3], [
        "What did we decide about the office lease?", "How much is the marketing budget?",
        "What did the customer complain about?", "Who books the flights to the conference?",
    ]),
    "Committeeval1": ("Committee/jsonl/val.jsonl", 1, [0, 1, 2], [
        "What did we decide about the logo redesign?", "When does the mobile app launch?",
        "What did they say about parking on the campus?", "Who broke the coffee machine?",
    ]),
}


def download(name: str, digest: str) -> Path:
    path = ROOT / "conversations-data" / name.replace("/", "-")
    if not path.exists():
        path.parent.mkdir(exist_ok=True)
        with urllib.request.urlopen(f"{SOURCE}/{name}", timeout=60) as reply:
            data = reply.read()
        if hashlib.sha256(data).hexdigest() != digest:
            raise SystemExit(f"{name} is not the file of the pinned commit")
        path.write_bytes(data)
    return path


def clean(text: str) -> str:
    """The words without the marks of the transcript, such as {disfmarker}."""
    text = re.sub(r"\{[^}]*\}", " ", text)
    text = re.sub(r"\s+([,.?!;:])", r"\1", text)
    text = re.sub(r"\s+('(?:s|re|ve|ll|d|m|t)\b)", r"\1", text)
    return re.sub(r"\s+", " ", text).strip(" ,")


def lines(text: str) -> Iterator[str]:
    """Whole sentences, at most WORDS_PER_LINE words a line."""
    held: list[str] = []
    for sentence in re.split(r"(?<=[.?!])\s+", text):
        words = sentence.split()
        if held and len(held) + len(words) > WORDS_PER_LINE:
            yield " ".join(held)
            held = []
        while len(words) > WORDS_PER_LINE:
            yield " ".join(words[:WORDS_PER_LINE])
            words = words[WORDS_PER_LINE:]
        held += words
    if held:
        yield " ".join(held)


def segments(turns: list[tuple[str, str]], user: str) -> list[dict]:
    joined: list[list[str]] = []
    for speaker, text in turns:
        text = clean(text)
        if not re.search(r"\w", text):
            continue
        track = "you" if speaker == user else "them"
        if joined and joined[-1][0] == track and len(joined[-1][1].split()) + len(text.split()) <= 30:
            joined[-1][1] += " " + text
        else:
            joined.append([track, text])
    result, clock = [], 0.0
    for track, text in joined:
        for line in lines(text):
            seconds = max(1.0, len(line.split()) / WORDS_PER_SECOND)
            result.append({"track": track, "audioStart": int(clock * SAMPLE_RATE), "audioEnd": int((clock + seconds) * SAMPLE_RATE), "text": line})
            clock += seconds + 0.3
    return result


def public_meeting(name: str) -> dict:
    file, row, topics, absent = PUBLIC[name]
    data = json.loads(download(file, FILES[file]).read_text(encoding="utf-8").splitlines()[row])
    turns = [(turn["speaker"], turn["content"]) for turn in data["meeting_transcripts"]]
    words = Counter()
    for speaker, text in turns:
        words[speaker] += len(text.split())
    user = "Project Manager" if "Project Manager" in words else words.most_common(1)[0][0]
    queries = data["specific_query_list"]
    questions = [{"id": key, "kind": "broad", "text": text} for key, text in BROAD.items()]
    questions += [{"id": f"q{number}", "kind": "topic", "text": queries[number]["query"].strip(), "reference": clean(queries[number]["answer"])} for number in topics]
    questions += [{"id": f"absent-{number}", "kind": "absent", "text": text} for number, text in enumerate(absent)]
    return {"name": name, "title": "Meeting", "start": "2025-12-11 10:00", "invited": [], "notes": "", "notSaid": NOT_SAID, "questions": questions, "segments": segments(turns, user)}


def main() -> None:
    out = ROOT / "meetings-conversations"
    out.mkdir(exist_ok=True)
    for path in (ROOT / "conversations").glob("*.json"):
        if "questions" in json.loads(path.read_text()):
            shutil.copy(path, out / path.name)
        else:
            (out / path.name).unlink(missing_ok=True)
    for name in PUBLIC:
        (out / f"{name}.json").write_text(json.dumps(public_meeting(name), indent=1, ensure_ascii=False) + "\n")
    for path in sorted(out.glob("*.json")):
        data = json.loads(path.read_text())
        kinds = Counter(question["kind"] for question in data["questions"])
        print(f"{path.stem}: {len(data['segments'])} lines, {data['segments'][-1]['audioEnd'] / SAMPLE_RATE / 60:.0f} min, {dict(kinds)}")


if __name__ == "__main__":
    main()
