#!/usr/bin/env python3
"""Writes the synthetic meetings of the summary eval to meetings/.

Two fact sets, each in a 45-minute and a 120-minute meeting: 6 planted facts
in talk that is mostly filler. Set A says each fact plainly; set B says it in
passing, inside casual talk. Every meeting has the same notes: 4 typed tasks
under one heading; each belongs under "Action items". The output is the same on each run.
"""

import json
import random
from pathlib import Path

SAMPLE_RATE = 16_000
WORDS_PER_SECOND = 2.5

FACTS = {
    "A": [
        {"id": "A1", "kind": "decision", "track": "them",
         "text": "Okay, that is decided then: we drop Halcyon and go with Brightwell for the payment gateway.",
         "match": [[r"brightwell"]]},
        {"id": "A2", "kind": "action", "track": "you",
         "text": "Marta will send the revised contract to legal by Thursday.",
         "match": [[r"marta"], [r"contract"]]},
        {"id": "A3", "kind": "date", "track": "them",
         "text": "The data migration starts on March 14.",
         "match": [[r"march 14", r"14(th)? (of )?march"]]},
        {"id": "A4", "kind": "number", "track": "you",
         "text": "The budget for the pilot is 48,000 dollars.",
         "match": [[r"48[, ]?000", r"\b48 ?k\b", r"\$48\b"]]},
        {"id": "A5", "kind": "question", "track": "them",
         "text": "We still do not know if the Osaka office needs its own instance.",
         "match": [[r"osaka"]]},
        {"id": "A6", "kind": "action", "track": "you",
         "text": "Devraj owns the load test of the new queue.",
         "match": [[r"devraj"], [r"load[- ]test"]]},
    ],
    "B": [
        {"id": "B1", "kind": "decision", "track": "them",
         "text": "Anyway, yeah, let us just keep the old pricing for the Nordic customers, fine, that is settled, and honestly the coffee here is getting worse.",
         "match": [[r"nordic"]]},
        {"id": "B2", "kind": "action", "track": "you",
         "text": "Oh, and Femi, can you ping the auditors about the SOC 2 letter at some point, no rush, I was just thinking about lunch.",
         "match": [[r"femi"], [r"auditor", r"soc ?2"]]},
        {"id": "B3", "kind": "date", "track": "them",
         "text": "I mean the code freeze is the twenty-second, so whatever, we have time, I think.",
         "match": [[r"twenty[- ]second", r"\b22(nd)?\b"]]},
        {"id": "B4", "kind": "number", "track": "you",
         "text": "Somebody told me churn went to 3.7 percent last month, which, you know, is what it is.",
         "match": [[r"3\.7"]]},
        {"id": "B5", "kind": "question", "track": "them",
         "text": "And nobody really knows who signs off on the Tallinn lease, which is a bit funny when you think about it.",
         "match": [[r"tallinn"]]},
        {"id": "B6", "kind": "decision", "track": "you",
         "text": "So we are not shipping dark mode this quarter, I guess, right, okay, moving on.",
         "match": [[r"dark mode"]]},
    ],
}

NOTES = """## Follow-ups
Book the large room for the offsite
Ask Priya for the hiring plan draft
- Check the renewal terms of the cloud contract
- Send the design review slides to the team
"""
NOTE_LINES = [line.removeprefix("- ") for line in NOTES.splitlines() if line and not line.startswith("## ")]
NOTE_HEADING = next(line.removeprefix("## ") for line in NOTES.splitlines() if line.startswith("## "))
NOTE_SECTION = "Action items"

OPENERS = ["So", "Yeah", "I mean", "Honestly", "Well", "Right", "Okay", "You know", "Anyway", "Hmm"]
SUBJECTS = [
    "the weather this week", "that podcast I mentioned", "the new coffee machine", "my weekend",
    "the traffic on the way in", "the plants by the window", "the playlist in the kitchen",
    "the noise from the street", "the chairs in the big room", "the snacks in the cupboard",
    "the light in this room", "my commute", "the book club", "the gym downstairs",
    "the bakery around the corner", "the new desk lamps", "the movie last night",
    "the train this morning", "the umbrella I lost", "the music next door",
]
VERBS = [
    "has been kind of strange", "was better than I thought", "keeps changing",
    "reminds me of something", "is a bit much", "was fine, I guess", "made me laugh",
    "is still the same", "feels slower lately", "is honestly fine", "surprised me",
    "has been on my mind", "was louder than usual", "seems a little off",
]
TAILS = [
    "", "if you know what I mean", "but it is fine", "not that it matters",
    "I do not know", "anyway", "so there is that", "which is funny", "or something like that",
    "as usual", "I suppose", "more or less",
]
BACKCHANNELS = [
    "Yeah, totally.", "Right, right.", "Mm-hmm.", "Ha, true.", "Sure.", "Yeah, I get that.",
    "Fair enough.", "Oh, nice.", "Huh, okay.", "Same here, honestly.",
]


def filler(rng: random.Random) -> str:
    """One turn of talk with no decision, task, date, number or name."""
    if rng.random() < 0.25:
        return rng.choice(BACKCHANNELS)
    sentences = []
    for _ in range(rng.randint(1, 3)):
        tail = rng.choice(TAILS)
        sentence = f"{rng.choice(OPENERS)}, {rng.choice(SUBJECTS)} {rng.choice(VERBS)}"
        sentences.append(f"{sentence}, {tail}." if tail else f"{sentence}.")
    return " ".join(sentences)


def meeting(fact_set: str, minutes: int) -> dict:
    rng = random.Random(f"{fact_set}-{minutes}")
    facts = FACTS[fact_set]
    total = minutes * 60
    # Each fact at its own share of the meeting.
    places = [total * share for share in (0.1, 0.25, 0.4, 0.55, 0.7, 0.85)]
    segments = []
    track = "you"
    clock = 0.0
    planted = 0
    while clock < total:
        if planted < len(facts) and clock >= places[planted]:
            fact = facts[planted]
            text, track = fact["text"], fact["track"]
            planted += 1
        else:
            text = filler(rng)
            track = "them" if track == "you" else "you"
        seconds = max(1.5, len(text.split()) / WORDS_PER_SECOND)
        start = int(clock * SAMPLE_RATE)
        end = int((clock + seconds) * SAMPLE_RATE)
        segments.append({"track": track, "audioStart": start, "audioEnd": end, "text": text})
        clock += seconds + rng.uniform(0.2, 1.0)
    assert planted == len(facts)
    return {
        "name": f"{fact_set}-{minutes}",
        "factSet": fact_set,
        "minutes": minutes,
        "notes": NOTES,
        "noteLines": NOTE_LINES,
        "noteHeading": NOTE_HEADING,
        "noteSection": NOTE_SECTION,
        "facts": facts,
        "segments": segments,
    }


def main() -> None:
    folder = Path(__file__).resolve().parent / "meetings"
    folder.mkdir(exist_ok=True)
    for fact_set in FACTS:
        for minutes in (45, 120):
            data = meeting(fact_set, minutes)
            words = sum(len(s["text"].split()) for s in data["segments"])
            (folder / f"{data['name']}.json").write_text(json.dumps(data, indent=1) + "\n")
            print(f"{data['name']}: {len(data['segments'])} segments, {words} words")


if __name__ == "__main__":
    main()
