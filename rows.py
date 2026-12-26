"""rows.py <folder>: the transcript files of the Import rows, and expect.json with what each one must give.

Each line of a file is our own text. A line in "lines" is [start in seconds, speaker or null, text]; "pieces" gives the word
counts of the stored lines of one long line. "refused" is the cause that the toast shows."""
import json
import sys
from pathlib import Path

out = Path(sys.argv[1])
out.mkdir(parents=True, exist_ok=True)
files = []


def add(name, text, rows, expect, how="panel", encoding="utf-8", data=None):
    (out / name).write_bytes(data if data is not None else text.encode(encoding))
    files.append({"file": name, "rows": rows, "how": how, "expect": expect})


def vtt(cues, head=""):
    t = lambda s: "%02d:%02d:%06.3f" % (s // 3600, s % 3600 // 60, s % 60)  # noqa: E731
    return "WEBVTT\n\n" + head + "".join("%s --> %s\n%s\n\n" % (t(a), t(b), text) for a, b, text in cues)


def srt(cues):
    t = lambda s: ("%02d:%02d:%06.3f" % (s // 3600, s % 3600 // 60, s % 60)).replace(".", ",")  # noqa: E731
    return "".join("%d\n%s --> %s\n%s\n\n" % (i, t(a), t(b), text) for i, (a, b, text) in enumerate(cues, 1))


# Rows 50 and 68: a .markdown file with heading, list, bold and italic marks, a fence and a rule.
add("r68-marks.markdown", """# Weekly sync

Some words before the first time.

- **Priya** [00:05]: We ship the beta on *Friday*.
This row has no time and joins the line before it.
## A heading joins nothing
---
```
1. *[00:12]* Rohan: The tests pass on both phones.
[00:20] We wait for the store review.
""", [50, 68], {"lines": [[5, "Priya", "We ship the beta on *Friday*. This row has no time and joins the line before it."],
                         [12, "Rohan", "The tests pass on both phones."],
                         [20, None, "We wait for the store review."]]})

# Row 50: another plain-text extension, read as txt.
add("r50-minutes.log", "[00:03] Priya: The log file is a transcript too.\n[00:09] Rohan: It reads as a txt file.\n",
    [50], {"lines": [[3, "Priya", "The log file is a transcript too."], [9, "Rohan", "It reads as a txt file."]]})

# Row 68: "[00:05] text" rows with no name, and a row with no time.
add("r68-plain.txt", "[00:05] We start with the budget.\nIt holds for this quarter.\n[00:15] The next review is in March.\n",
    [68], {"lines": [[5, None, "We start with the budget. It holds for this quarter."], [15, None, "The next review is in March."]]})

# Rows 65, 75 and 76: a VTT with NOTE, STYLE and REGION blocks, <v> tags, a "Name: " start, and a cue with no name.
add("r65-cues.vtt", vtt([(1, 4, "Priya: We start with the budget."), (5, 8, "<v Rohan>The budget <b>holds</b>."),
                         (9, 12, "<v.loud Marta>Ship it on Friday."), (13, 16, "Nobody names this cue.")],
                        head="NOTE noteword is not a line\n\nSTYLE\n::cue { color: red } styleword\n\nREGION\nid:regionword\n\n"),
    [65], {"lines": [[1, "Priya", "We start with the budget."], [5, "Rohan", "The budget holds."],
                             [9, "Marta", "Ship it on Friday."], [13, None, "Nobody names this cue."]],
                   "absent": ["noteword", "styleword", "regionword"]})

# Row 66: SubRip, a "Name: " start names its cue and the cues after it, up to the next name.
add("r66-names.srt", srt([(1, 4, "Priya Shah: Welcome to the review."), (5, 8, "The first item is the price."),
                          (9, 12, "Rohan: The price holds."), (13, 16, "It holds for a year.")]),
    [66], {"lines": [[1, "Priya Shah", "Welcome to the review."], [5, "Priya Shah", "The first item is the price."],
                     [9, "Rohan", "The price holds."], [13, "Rohan", "It holds for a year."]]})

# Rows 67 and 74: Otter text, and the "_otter_ai" end of the title.
add("r67-standup_otter_ai.txt", """Priya Shah  0:16
We ship the beta on Friday.
The store review takes two days.

Rohan  0:42
The tests pass.

Transcribed by https://otter.ai
""", [67, 74], {"title": "r67-standup", "lines": [[16, "Priya Shah", "We ship the beta on Friday. The store review takes two days."],
                                               [42, "Rohan", "The tests pass."]]})

# Row 70: the name rules of a cue, in a file whose first cue names its speaker.
add("r70-names.vtt", vtt([(1, 2, "Priya: Let us start."), (3, 4, "Priya S.: An initial is a name."),
                          (5, 6, "priya.shah: A dot inside a word is a name."), (7, 8, "Dr. Priya Shah: A title is a name."),
                          (9, 10, "J.R. Smith: Initials are a name."), (11, 12, "One two three four five: Five words are no name."),
                          (13, 14, "Ready now? Rohan: A question mark is no name."),
                          (15, 16, "Abcdefghij Klmnopqrst Uvwxyzabcd Efghijklmnopq: More than 40 characters are no name."),
                          (17, 18, "Note: the price holds."), (19, 20, "Yes. The plan: we wait.")]),
    [70], {"lines": [[1, "Priya", "Let us start."], [3, "Priya S.", "An initial is a name."],
                     [5, "priya.shah", "A dot inside a word is a name."], [7, "Dr. Priya Shah", "A title is a name."],
                     [9, "J.R. Smith", "Initials are a name."], [11, None, "One two three four five: Five words are no name."],
                     [13, None, "Ready now? Rohan: A question mark is no name."],
                     [15, None, "Abcdefghij Klmnopqrst Uvwxyzabcd Efghijklmnopq: More than 40 characters are no name."],
                     [17, "Note", "the price holds."], [19, None, "Yes. The plan: we wait."]]})

# Rows 71 and 75: timed text in a file that names its speakers, and in one that does not.
add("r71-named.txt", "[00:00] Priya: We have to choose today.\n[00:05] We have three options: ship or wait.\n",
    [71], {"lines": [[0, "Priya", "We have to choose today."], [5, "We have three options", "ship or wait."]]})
add("r71-unnamed.txt", "[00:00] We have to choose today.\n[00:05] We have three options: ship or wait.\n[00:10] We wait.\n",
    [71], {"lines": [[0, None, "We have to choose today."], [5, None, "We have three options: ship or wait."], [10, None, "We wait."]]})

# Row 72: UTF-16 with a byte order mark.
add("r72-utf16.txt", "[00:02] Priya: The café opens at nine.\n[00:06] Rohan: Señor Díaz brings the keys.\n", [72],
    {"lines": [[2, "Priya", "The café opens at nine."], [6, "Rohan", "Señor Díaz brings the keys."]]}, encoding="utf-16")

# Row 73: an end before its start, the last one too, a long line of whole sentences, and one long sentence.
sentences = " ".join("Sentence %s has exactly nine words in it today." % w for w in
                     ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"])
long_sentence = " ".join(["word"] * 69) + " end."
add("r73-ends.vtt", vtt([(1, 0.5, "<v Priya>The end of this cue is before its start."), (5, 30, "<v Priya>" + sentences),
                         (31, 50, "<v Rohan>" + long_sentence), (60, 59, "<v Rohan>The last cue ends before its start too.")]),
    [73], {"lines": [[1, "Priya", "The end of this cue is before its start."]], "ends": [[1, 5], [60, 62]],
           "pieces": {"5": [54, 36], "31": [60, 10]}})

# Row 57: a transcript file from 400 days ago, with Keep transcripts at 7 days.
add("r57-old.txt", "[00:01] Priya: This file is old.\n[00:04] Rohan: Its transcript is new.\n", [57],
    {"lines": [[1, "Priya", "This file is old."], [4, "Rohan", "Its transcript is new."]], "createdDaysAgo": 400})

# Row 78: text that is not UTF-8 or UTF-16, a file larger than 32 MB, and a line that ends after 4 hours.
add("r78-latin1.txt", "", [78], {"refused": "Suniye couldn’t find a transcript with times in this file."},
    data="[00:01] Priya: Caf\xe9 at nine.\n".encode("latin-1"))
big = "".join("[%02d:%02d:%02d] Priya: This row fills the file to more than thirty two megabytes.\n" % (s // 3600, s % 3600 // 60, s % 60)
              for s in range(0, 14400, 1))
add("r78-big.txt", big * (33 * 1024 * 1024 // len(big) + 1), [78], {"refused": "Suniye couldn’t find a transcript with times in this file."})
add("r78-long.srt", srt([(1, 4, "Priya: We start."), (14398, 14402, "Rohan: This cue ends after four hours.")]), [78],
    {"refused": "The file is longer than 4 hours."})

# Row 79: a CSV export, by a drop on the Meetings page, and text without times through the panel.
add("r79-export.csv", "Timestamp,Speaker,Text\n00:00:05,Priya,We ship the beta on Friday.\n00:00:12,Rohan,The tests pass.\n", [79],
    {"refused": "any"}, how="drop")
add("r79-notimes.txt", "Priya: We ship the beta on Friday.\nRohan: The tests pass.\n", [79],
    {"refused": "Suniye couldn’t find a transcript with times in this file."})

names = [f["file"] for f in files]
assert not any(a != b and b.startswith(a.split(".")[0]) for a in names for b in names), "a name is the start of another"
(out / "expect.json").write_text(json.dumps(files, indent=1, ensure_ascii=False))
print(len(files), "files in", out)
