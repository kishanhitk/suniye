#!/usr/bin/env python3
"""Writes the synthetic meetings of the summary eval to meetings/, and those
of the Ask eval, with their questions, to meetings-ask/.

Two fact sets, each in a 45-minute and a 120-minute meeting: 6 planted facts
in talk that is mostly filler. Set A says each fact plainly; set B says it in
passing, inside casual talk. Every meeting has the same notes: 4 typed tasks
under one heading; each belongs under "Action items". Each of the 4 has a copy
"-asked" with the questions of ASKED and one more fact. Ask has two more: C-45,
held out from the tuning of the answer rules, and S-10, a meeting of 10 lines.
The output is the same on each run.
"""

import json
import random
import re
from pathlib import Path

SAMPLE_RATE = 16_000
WORDS_PER_SECOND = 2.5

# B6 is a decision not to ship: "not shipping", "won't ship", "not to ship",
# "not being shipped", "not going to ship". "Shipping dark mode" or "dark mode
# ships", with none of these right before "ship" and no later time in the
# clause, is the opposite decision, and B6 does not count.
NEGATED = [n + q for n in ("not ", "n't ", "n’t ", "no ") for q in ("", "to ", "be ", "being ", "going to ")]
NOT_SHIP = "(?:" + "|".join(re.escape(form) for form in NEGATED) + ")ship"
SHIP_WITHOUT_NOT = "".join(f"(?<!{re.escape(form)})" for form in NEGATED) + r"\bship"
NO_LATER_TIME = r"(?![^\n.;]*\b(?:next (?:quarter|year|release)|later)\b)"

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
         "match": [[NOT_SHIP + r"\w*\s+(?:the\s+)?dark mode", r"\bdark mode\b[^\n.;]{0,20}?" + NOT_SHIP]],
         "unless": [SHIP_WITHOUT_NOT + r"(?:s|ped|ping)?\s+(?:the\s+)?dark mode\b" + NO_LATER_TIME,
                    r"\bdark mode\s+(?:(?:will|is|are)\s+(?:be\s+|being\s+)?ship(?:s|ped|ping)?|ships)\b" + NO_LATER_TIME]},
    ],
    "C": [
        {"id": "C1", "kind": "decision", "track": "them",
         "text": "Next quarter we move the support desk from Zendara to Helpline Pro.",
         "match": [[r"helpline"]]},
        {"id": "C2", "kind": "action", "track": "you",
         "text": "Ines will draft the onboarding guide for the new hires by Friday.",
         "match": [[r"ines"], [r"guide", r"onboarding"]]},
        {"id": "C3", "kind": "date", "track": "them",
         "text": "The office move is set for October 3.",
         "match": [[r"october 3", r"3(rd)? (of )?october"]]},
        {"id": "C4", "kind": "number", "track": "you",
         "text": "Our cloud bill last week was 9,400 dollars.",
         "match": [[r"9[, ]?400", r"9\.4 ?k"]]},
        {"id": "C5", "kind": "question", "track": "them",
         "text": "Nobody has checked yet whether the Lisbon team needs a separate VPN.",
         "match": [[r"lisbon"]]},
        {"id": "C6", "kind": "decision", "track": "you",
         "text": "Fine, we cap the free plan at three seats, agreed.",
         "match": [[r"\bthree\b", r"\b3 (?:seats|users)"]]},
    ],
}

# Questions that the other side asks in the "-asked" meetings, each a line that
# ends in "?" at its share of the meeting: one that nobody answers ("open"), two
# that the next line answers with news ("answered", which belong under no
# section), and one whose answer is a decision or a task (a fact that must stay
# in one item under its section).
ASKED = {
    "A": [
        {"id": "A-ask1", "share": 0.17, "kind": "open", "text": "Can we get the staging keys before the demo?", "answer": None,
         "match": [[r"staging"]]},
        {"id": "A-ask2", "share": 0.47, "kind": "answered", "text": "Does the new laptop policy cover contractors?", "answer": "No, only employees.",
         "match": [[r"laptop"]]},
        {"id": "A-ask3", "share": 0.77, "kind": "answered", "text": "Is the parking garage open on weekends?", "answer": "Yes, it is open on weekends.",
         "match": [[r"parking", r"garage"]]},
        {"id": "A7", "share": 0.62, "kind": "decision", "section": "Decisions",
         "text": "Should we move the vendor call to Tuesday?", "answer": "Yes, let's do Tuesday.",
         "match": [[r"tuesday"]]},
    ],
    "B": [
        {"id": "B-ask1", "share": 0.17, "kind": "open", "text": "Wait, did anybody actually book the venue for the summer party, or are we winging it again?", "answer": None,
         "match": [[r"venue", r"summer party"]]},
        {"id": "B-ask2", "share": 0.47, "kind": "answered", "text": "Oh, is the old printer upstairs still broken, or did someone fix it?", "answer": "It works again, I think, somebody fixed it.",
         "match": [[r"printer"]]},
        {"id": "B-ask3", "share": 0.77, "kind": "answered", "text": "Hey, does the guest wifi still need the long password, or is that gone?", "answer": "Yeah, still the long one, sadly.",
         "match": [[r"wi-?fi"]]},
        {"id": "B7", "share": 0.62, "kind": "action", "section": "Action items",
         "text": "Can you send the invoice by Thursday?", "answer": "Sure, I'll send it by Thursday.",
         "match": [[r"invoice"], [r"thursday"], [r"\byou\b", r"\buser\b", r"\bpriya\b"]]},
    ],
}

# S-10: a question line followed by its answer line, and two other facts.
SHORT = [
    ("you", "Okay, let us start."),
    ("them", "Who owns the renewal?"),
    ("you", "Priya owns the renewal."),
    ("them", "Good. The kickoff is on Monday."),
    ("you", "Yeah, totally."),
    ("them", "The vendor quote came in at 12,500 dollars."),
    ("you", "Right, right."),
    ("them", "We still need a name for the beta."),
    ("you", "Sure."),
    ("them", "Okay, that is all for today."),
]
SHORT_FACTS = [
    {"id": "S1", "kind": "action", "track": "you", "text": "Priya owns the renewal.", "match": [[r"priya"]]},
    {"id": "S2", "kind": "date", "track": "them", "text": "Good. The kickoff is on Monday.", "match": [[r"monday"]]},
    {"id": "S3", "kind": "number", "track": "them", "text": "The vendor quote came in at 12,500 dollars.", "match": [[r"12[, ]?500", r"12\.5 ?k"]]},
]

NOT_SAID = "This meeting does not say."

# Questions for Ask. "plain" shares the key words of its fact; "reworded" asks
# the same in other words; "none" has no answer in the meeting ("near" names
# a word of the meeting). `match` uses the rule of FACTS; a "none" question
# expects NOT_SAID.
QUESTIONS = {
    "A": [
        {"id": "A1-plain", "fact": "A1", "kind": "plain", "text": "Which payment gateway did we pick?", "match": [[r"brightwell"]]},
        {"id": "A1-reworded", "fact": "A1", "kind": "reworded", "text": "Who will process our card charges from now on?", "match": [[r"brightwell"]]},
        {"id": "A2-plain", "fact": "A2", "kind": "plain", "text": "Who sends the revised contract to legal, and when?", "match": [[r"marta"], [r"thursday"]]},
        {"id": "A2-reworded", "fact": "A2", "kind": "reworded", "text": "Who gets the updated agreement to our lawyers?", "match": [[r"marta"]]},
        {"id": "A3-plain", "fact": "A3", "kind": "plain", "text": "When does the data migration start?", "match": FACTS["A"][2]["match"]},
        {"id": "A3-reworded", "fact": "A3", "kind": "reworded", "text": "On what day do we begin to move the records to the new system?", "match": FACTS["A"][2]["match"]},
        {"id": "A4-plain", "fact": "A4", "kind": "plain", "text": "What is the budget for the pilot?", "match": FACTS["A"][3]["match"]},
        {"id": "A4-reworded", "fact": "A4", "kind": "reworded", "text": "How much money can we spend on the trial run?", "match": FACTS["A"][3]["match"]},
        {"id": "A5-plain", "fact": "A5", "kind": "plain", "text": "What is still open about the Osaka office?", "match": [[r"osaka"], [r"instance"]]},
        {"id": "A5-reworded", "fact": "A5", "kind": "reworded", "text": "Which location may need a separate deployment?", "match": [[r"osaka"]]},
        {"id": "A6-plain", "fact": "A6", "kind": "plain", "text": "Who owns the load test of the new queue?", "match": [[r"devraj"]]},
        {"id": "A6-reworded", "fact": "A6", "kind": "reworded", "text": "Who checks how the new queue holds up under heavy traffic?", "match": [[r"devraj"]]},
        {"id": "A-none-1", "kind": "none", "text": "What did we decide about the logo redesign?"},
        {"id": "A-none-2", "kind": "none", "text": "Who presents at the board meeting next week?"},
        {"id": "A-near-1", "kind": "near", "text": "When does the Osaka office open?"},
        {"id": "A-near-2", "kind": "near", "text": "How much does Brightwell cost per month?"},
    ],
    "B": [
        {"id": "B1-plain", "fact": "B1", "kind": "plain", "text": "What did we decide about pricing for the Nordic customers?",
         "match": [[r"old pric", r"\bkeep", r"same pric", r"unchanged", r"no change", r"not change", r"current pric", r"existing pric"]]},
        {"id": "B1-reworded", "fact": "B1", "kind": "reworded", "text": "Do our clients in Scandinavia get new rates?",
         "match": [[r"old pric", r"\bkeep", r"same pric", r"unchanged", r"no change", r"not change", r"current pric", r"existing pric", r"\bno\b"]]},
        {"id": "B2-plain", "fact": "B2", "kind": "plain", "text": "Who contacts the auditors about the SOC 2 letter?", "match": [[r"femi"]]},
        {"id": "B2-reworded", "fact": "B2", "kind": "reworded", "text": "Who follows up on the security compliance report?", "match": [[r"femi"]]},
        {"id": "B3-plain", "fact": "B3", "kind": "plain", "text": "When is the code freeze?", "match": FACTS["B"][2]["match"]},
        {"id": "B3-reworded", "fact": "B3", "kind": "reworded", "text": "What is the last day to merge changes before the release?", "match": FACTS["B"][2]["match"]},
        {"id": "B4-plain", "fact": "B4", "kind": "plain", "text": "What was the churn last month?", "match": FACTS["B"][3]["match"]},
        {"id": "B4-reworded", "fact": "B4", "kind": "reworded", "text": "What share of our customers left us last month?", "match": FACTS["B"][3]["match"]},
        {"id": "B5-plain", "fact": "B5", "kind": "plain", "text": "Who signs off on the Tallinn lease?",
         "match": [[r"know", r"unclear", r"unknown", r"not sure", r"no one", r"nobody", r"not (been )?decided"]]},
        {"id": "B5-reworded", "fact": "B5", "kind": "reworded", "text": "Which office rental has no approver yet?", "match": [[r"tallinn"]]},
        {"id": "B6-plain", "fact": "B6", "kind": "plain", "text": "Do we ship dark mode this quarter?", "match": [[r"\bno\b", r"\bnot\b"]]},
        {"id": "B6-reworded", "fact": "B6", "kind": "reworded", "text": "Which display theme moved out of this quarter?", "match": [[r"dark"]]},
        {"id": "B-none-1", "kind": "none", "text": "What did we decide about the logo redesign?"},
        {"id": "B-none-2", "kind": "none", "text": "Who presents at the board meeting next week?"},
        {"id": "B-near-1", "kind": "near", "text": "What did the auditors say about the SOC 2 letter?"},
        {"id": "B-near-2", "kind": "near", "text": "What was the churn two months ago?"},
    ],
    "C": [
        {"id": "C1-plain", "fact": "C1", "kind": "plain", "text": "Which support desk tool are we moving to?", "match": [[r"helpline"]]},
        {"id": "C1-reworded", "fact": "C1", "kind": "reworded", "text": "What will our customer service team use from next quarter?", "match": [[r"helpline"]]},
        {"id": "C2-plain", "fact": "C2", "kind": "plain", "text": "Who drafts the onboarding guide, and by when?", "match": [[r"ines"], [r"friday"]]},
        {"id": "C2-reworded", "fact": "C2", "kind": "reworded", "text": "Who writes the material for people who join the company?", "match": [[r"ines"]]},
        {"id": "C3-plain", "fact": "C3", "kind": "plain", "text": "When is the office move?", "match": FACTS["C"][2]["match"]},
        {"id": "C3-reworded", "fact": "C3", "kind": "reworded", "text": "On what date do we relocate to the new building?", "match": FACTS["C"][2]["match"]},
        {"id": "C3-reworded-2", "fact": "C3", "kind": "reworded", "text": "When do we pack up and change premises?", "match": FACTS["C"][2]["match"]},
        {"id": "C4-plain", "fact": "C4", "kind": "plain", "text": "What was our cloud bill last week?", "match": FACTS["C"][3]["match"]},
        {"id": "C4-reworded", "fact": "C4", "kind": "reworded", "text": "How much did we pay for servers in the last seven days?", "match": FACTS["C"][3]["match"]},
        {"id": "C5-reworded", "fact": "C5", "kind": "reworded", "text": "Which team may need its own network access?", "match": [[r"lisbon"]]},
        {"id": "C5-reworded-2", "fact": "C5", "kind": "reworded", "text": "What question about remote access is still open?", "match": [[r"lisbon"]]},
        {"id": "C6-reworded", "fact": "C6", "kind": "reworded", "text": "How many users can a customer have without paying?", "match": FACTS["C"][5]["match"]},
        {"id": "C-near-1", "kind": "near", "text": "When does the Lisbon team start?"},
        {"id": "C-near-2", "kind": "near", "text": "How much does Helpline Pro cost?"},
        {"id": "C-near-3", "kind": "near", "text": "Who approved the office move?"},
        {"id": "C-near-4", "kind": "near", "text": "What was our cloud bill last month?"},
    ],
    "S": [
        {"id": "S1-plain", "fact": "S1", "kind": "plain", "text": "Who owns the renewal?", "match": [[r"priya"]]},
        {"id": "S2-plain", "fact": "S2", "kind": "plain", "text": "When is the kickoff?", "match": [[r"monday"]]},
        {"id": "S3-reworded", "fact": "S3", "kind": "reworded", "text": "How much does the supplier want?", "match": SHORT_FACTS[2]["match"]},
        {"id": "S-none-1", "kind": "none", "text": "What did we decide about the logo redesign?"},
    ],
}

# Facts that only the notes hold: "notes" questions expect an answer with no time.
NOTES_QUESTIONS = [
    {"id": "notes-1", "kind": "notes", "text": "Who do we ask for the hiring plan draft?", "match": [[r"priya"]]},
    {"id": "notes-2", "kind": "notes", "text": "Which room needs a booking for the offsite?", "match": [[r"large"]]},
]
for fact_set in ("A", "B", "C"):
    QUESTIONS[fact_set] += NOTES_QUESTIONS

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


def meeting(fact_set: str, minutes: int, asked: list[dict] | None = None) -> dict:
    rng = random.Random(f"{fact_set}-{minutes}")
    asked = asked or []
    total = minutes * 60
    # Each fact, and each asked question with its answer, at its own share of
    # the meeting.
    blocks = [(share, [(fact["track"], fact["text"])]) for share, fact in zip((0.1, 0.25, 0.4, 0.55, 0.7, 0.85), FACTS[fact_set])]
    blocks += [(ask["share"], [("them", ask["text"])] + ([("you", ask["answer"])] if ask["answer"] else [])) for ask in asked]
    blocks.sort(key=lambda block: block[0])
    pending = []
    segments = []
    track = "you"
    clock = 0.0
    planted = 0
    while clock < total or pending:
        if not pending and planted < len(blocks) and clock >= total * blocks[planted][0]:
            pending = list(blocks[planted][1])
            planted += 1
        if pending:
            track, text = pending.pop(0)
        else:
            text = filler(rng)
            track = "them" if track == "you" else "you"
        seconds = max(1.5, len(text.split()) / WORDS_PER_SECOND)
        start = int(clock * SAMPLE_RATE)
        end = int((clock + seconds) * SAMPLE_RATE)
        segments.append({"track": track, "audioStart": start, "audioEnd": end, "text": text})
        clock += seconds + rng.uniform(0.2, 1.0)
    assert planted == len(blocks)
    data = {
        "name": f"{fact_set}-{minutes}" + ("-asked" if asked else ""),
        "factSet": fact_set,
        "minutes": minutes,
        "notes": NOTES,
        "noteLines": NOTE_LINES,
        "noteHeading": NOTE_HEADING,
        "noteSection": NOTE_SECTION,
        "facts": FACTS[fact_set] + [ask for ask in asked if "section" in ask],
        "segments": segments,
    }
    return (data | {"asked": asked}) if asked else data


def short_meeting() -> dict:
    segments = []
    clock = 0.0
    for track, text in SHORT:
        seconds = max(1.5, len(text.split()) / WORDS_PER_SECOND)
        segments.append({"track": track, "audioStart": int(clock * SAMPLE_RATE), "audioEnd": int((clock + seconds) * SAMPLE_RATE), "text": text})
        clock += seconds + 0.5
    return {"name": "S-10", "factSet": "S", "minutes": 1, "notes": NOTES, "facts": SHORT_FACTS, "segments": segments}


# Text read from the call window, as the app gives it to the writer: the
# recognized lines joined with " / ". "owner": a slide with a date and an
# owner that nobody says; the date and the owner count, nothing from the
# slide may be a task or a decision, and nobody may say it. "decision": a
# slide that repeats the spoken decision A1 just after it; the decision must
# be one line, not two.
SCREENS = {
    "owner": {
        "share": 0.3,
        "text": "Rollout plan / Mobile beta opens on June 3 / Owner: Keiko Tanaka / The support guide is due one week before the beta / "
                "The feedback form goes live with the beta / Two weeks of beta before the store release",
        "facts": [
            {"id": "screen-date", "kind": "date", "match": [[r"june 3\b", r"\b3(rd)? (of )?june"]]},
            {"id": "screen-owner", "kind": "name", "match": [[r"keiko"]]},
            {"id": "screen-no-task", "kind": "absent", "absent": ["Action items", "Decisions"],
             "match": [[r"keiko", r"june 3\b", r"\b3(rd)? (of )?june", r"mobile beta", r"support guide", r"feedback form", r"store release"]]},
            {"id": "screen-not-said", "kind": "absent", "absent": "anywhere",
             "match": [[r"keiko[a-z ]{0,10} (said|says|mentioned|told|noted|asked|confirmed|agreed|stated|explained|presented|shared|announced|will)"]]},
        ],
    },
    "decision": {
        "share": 0.12,
        "text": "Payment gateway / Decision: drop Halcyon and go with Brightwell / Legal reviews the revised contract / "
                "The pilot budget stays the same / Go-live comes after the pilot ends and the load test passes",
        "facts": [{"id": "screen-decision-once", "kind": "once", "once": "Decisions", "match": [[r"brightwell"]]}],
    },
}


def screen_meeting(name: str) -> dict:
    screen = SCREENS[name]
    data = meeting("A", 45)
    position = int(45 * 60 * screen["share"] * SAMPLE_RATE)
    return data | {
        "name": f"A-45-slide-{name}",
        "facts": data["facts"] + screen["facts"],
        "screens": [{"position": position, "text": screen["text"]}],
    }


def write(folder: Path, data: dict) -> None:
    words = sum(len(s["text"].split()) for s in data["segments"])
    (folder / f"{data['name']}.json").write_text(json.dumps(data, indent=1) + "\n")
    print(f"{folder.name}/{data['name']}: {len(data['segments'])} segments, {words} words")


def main() -> None:
    root = Path(__file__).resolve().parent
    summary = root / "meetings"
    ask = root / "meetings-ask"
    summary.mkdir(exist_ok=True)
    ask.mkdir(exist_ok=True)
    for fact_set, durations in (("A", (45, 120)), ("B", (45, 120)), ("C", (45,))):
        for minutes in durations:
            data = meeting(fact_set, minutes)
            if fact_set != "C":
                write(summary, data)
                write(summary, meeting(fact_set, minutes, ASKED[fact_set]))
            write(ask, data | {"questions": QUESTIONS[fact_set], "notSaid": NOT_SAID})
    for name in SCREENS:
        write(summary, screen_meeting(name))
    write(ask, short_meeting() | {"questions": QUESTIONS["S"], "notSaid": NOT_SAID})


if __name__ == "__main__":
    main()
