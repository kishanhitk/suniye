"""Scores the speaker split eval. README.md defines every score and the gate.

  python3 -I score.py fixtures <fixtures folder> <lines folder>
  python3 -I score.py meetings <refs folder> <output folder>

  python3 -I score.py manifest <output folder> <dev|test> <headset|array> <method:thresholds>...
  python3 -I score.py runs <output folder>

`manifest` checks the run and writes run.json into a new output folder.
`runs` prints one "<method> <threshold or -> <result folder>" line per test host
of one meeting. `meetings` scores the result folders that run.json names against
the references, writes scores.json, prints one table, picks the threshold of each
method on dev, and gives the gate verdict on the test headset run.
"""

from __future__ import annotations

import bisect
import json
import math
import os
import sys
from typing import Any

SAMPLE_RATE = 16000
SECOND = SAMPLE_RATE
LOST_MINIMUM = 30 * SECOND
GATE = {
    "wrong_time": 0.10,
    "wrong_time_meeting": 0.20,
    "wrong_lines": 0.10,
    "wrong_lines_meeting": 0.20,
    "lost": 2,
    "line_ratio": 1.5,
    "line_ratio_meeting": 2.0,
    "missed_replies": 0.20,
    "seconds_per_hour": 120,
    "memory_bytes": 10**9,
}
DEFAULT_THRESHOLD = {"S1": 0.5, "S2": 0.5, "F": 0.6}
GRID = {method: [round(default + step, 1) for step in (-0.2, -0.1, 0, 0.1, 0.2)] for method, default in DEFAULT_THRESHOLD.items()}
MEETINGS = {
    "dev": ["IS1008a", "ES2011a", "TS3004a", "IB4001"],
    "test": [f"{series}{part}" for series in ["IS1009", "ES2004", "TS3003", "EN2002"] for part in "abcd"],
}


def samples(seconds):
    """Seconds to a sample position, rounded as Swift's `rounded()` does."""
    return math.floor(seconds * SAMPLE_RATE + 0.5)


def read_rttm(path):
    turns = []
    with open(path, encoding="utf-8") as f:
        for line in f:
            fields = line.split()
            if fields:
                start, duration = float(fields[3]), float(fields[4])
                turns.append((samples(start), samples(start + duration), fields[7]))
    return turns


def read_uem(path):
    with open(path, encoding="utf-8") as f:
        fields = f.read().split()
    return samples(float(fields[2])), samples(float(fields[3]))


def unions(turns):
    """Each speaker's turns, joined where they overlap or touch."""
    talk = {}
    for start, end, speaker in sorted(turns, key=lambda t: (t[0], t[1])):
        if end <= start:
            continue
        spans = talk.setdefault(speaker, [])
        if spans and start <= spans[-1][1]:
            spans[-1][1] = max(spans[-1][1], end)
        else:
            spans.append([start, end])
    return talk


def segments(ref, lines, system, uem):
    """Pieces of the UEM in which nothing changes: (start, end, reference
    speakers talking, index of the line, system speakers talking)."""
    events = {uem[0], uem[1]}
    for talk in (ref, system):
        for spans in talk.values():
            for start, end in spans:
                events.update((min(max(start, uem[0]), uem[1]), min(max(end, uem[0]), uem[1])))
    line_starts = [line[0] for line in lines]
    for start, end, _ in lines:
        events.update((min(max(start, uem[0]), uem[1]), min(max(end, uem[0]), uem[1])))
    points = sorted(events)

    ref_starts = {speaker: [s[0] for s in spans] for speaker, spans in ref.items()}
    system_starts = {speaker: [s[0] for s in spans] for speaker, spans in system.items()}

    def active(talk, starts, position):
        found = set()
        for speaker, spans in talk.items():
            index = bisect.bisect_right(starts[speaker], position) - 1
            if index >= 0 and spans[index][1] > position:
                found.add(speaker)
        return frozenset(found)

    for start, end in zip(points, points[1:]):
        if end <= start:
            continue
        line = bisect.bisect_right(line_starts, start) - 1
        line = line if line >= 0 and lines[line][1] > start else None
        yield start, end, active(ref, ref_starts, start), line, active(system, system_starts, start)


def best_match(rows, columns, weight):
    """The one to one map of rows to columns with the most total weight
    (Hungarian method on a square cost matrix). Rows with no column stay out."""
    rows, columns = sorted(rows), sorted(columns)
    size = max(len(rows), len(columns))
    if size == 0:
        return {}
    top = max([weight(r, c) for r in rows for c in columns] or [0])

    def cost(i, j):
        if i < len(rows) and j < len(columns):
            return top - weight(rows[i], columns[j])
        return top

    infinity = 1 << 200
    u, v = [0] * (size + 1), [0] * (size + 1)
    match, way = [0] * (size + 1), [0] * (size + 1)
    for i in range(1, size + 1):
        match[0] = i
        column = 0
        least = [infinity] * (size + 1)
        used = [False] * (size + 1)
        while True:
            used[column] = True
            row, delta, next_column = match[column], infinity, 0
            for j in range(1, size + 1):
                if not used[j]:
                    current = cost(row - 1, j - 1) - u[row] - v[j]
                    if current < least[j]:
                        least[j], way[j] = current, column
                    if least[j] < delta:
                        delta, next_column = least[j], j
            for j in range(size + 1):
                if used[j]:
                    u[match[j]] += delta
                    v[j] -= delta
                else:
                    least[j] -= delta
            column = next_column
            if match[column] == 0:
                break
        while column:
            previous = way[column]
            match[column] = match[previous]
            column = previous
    result = {}
    for j in range(1, size + 1):
        i = match[j] - 1
        if i < len(rows) and j - 1 < len(columns) and weight(rows[i], columns[j - 1]) > 0:
            result[rows[i]] = columns[j - 1]
    return result


def score_meeting(ref_turns, uem, lines, system_turns):
    """Scores one meeting. `lines` and turns are (start, end, speaker) in samples."""
    ref = unions(ref_turns)
    system = unions(system_turns)
    pieces = list(segments(ref, lines, system, uem))
    shown = lambda line: lines[line][2] if line is not None else None

    alone, together = {}, {}
    overlap_time = {}
    for start, end, talking, line, system_talking in pieces:
        length = end - start
        speaker = shown(line)
        if talking and speaker is not None:
            for person in talking:
                together[(speaker, person)] = together.get((speaker, person), 0) + length
            if len(talking) == 1:
                person = next(iter(talking))
                alone[(speaker, person)] = alone.get((speaker, person), 0) + length
        for s in system_talking:
            for person in talking:
                overlap_time[(s, person)] = overlap_time.get((s, person), 0) + length

    shown_speakers = {speaker for speaker, _ in together}
    people = set(ref)
    line_map = best_match(shown_speakers, people, lambda s, p: alone.get((s, p), 0) * 2**32 + together.get((s, p), 0))
    system_map = best_match(set(system), people, lambda s, p: overlap_time.get((s, p), 0))

    speech = wrong = 0
    der_error = der_total = 0
    line_speech, line_wrong = [0] * len(lines), [0] * len(lines)
    alone_time, alone_shown = {p: 0 for p in people}, {p: 0 for p in people}
    turn_wrong = {}
    starts = {p: [s[0] for s in spans] for p, spans in ref.items()}
    for start, end, talking, line, system_talking in pieces:
        length = end - start
        correct = sum(1 for s in system_talking if system_map.get(s) in talking)
        der_error += (max(len(talking), len(system_talking)) - correct) * length
        der_total += len(talking) * length
        if not talking:
            continue
        speech += length
        is_wrong = line_map.get(shown(line)) not in talking
        if is_wrong:
            wrong += length
        if line is not None:
            line_speech[line] += length
            line_wrong[line] += length if is_wrong else 0
        if is_wrong:
            for person in talking:
                index = bisect.bisect_right(starts[person], start) - 1
                turn_wrong[(person, index)] = turn_wrong.get((person, index), 0) + length
        if len(talking) == 1:
            person = next(iter(talking))
            alone_time[person] += length
            if line_map.get(shown(line)) == person:
                alone_shown[person] += length

    counted_lines = [i for i, (s, e, _) in enumerate(lines) if 2 * line_speech[i] >= min(e, uem[1]) - max(s, uem[0]) > 0]
    wrong_lines = [i for i in counted_lines if 2 * line_wrong[i] > line_speech[i]]
    eligible = [p for p in people if alone_time[p] >= LOST_MINIMUM]
    lost = [p for p in eligible if 2 * alone_shown[p] < alone_time[p]]

    def turns(low, high, alone):
        """Reference turns of `low` to `high` samples inside the UEM; with
        `alone`, only those with nobody else talking during them."""
        found = []
        for person, spans in ref.items():
            for index, (s, e) in enumerate(spans):
                if low <= e - s <= high and uem[0] <= s and e <= uem[1]:
                    if not (alone and any(o != person and any(a < e and b > s for a, b in ref[o]) for o in ref)):
                        found.append((person, index, e - s))
        return found

    replies = {(p, i): 2 * turn_wrong.get((p, i), 0) > n for p, i, n in turns(SECOND, 2 * SECOND, alone=True)}
    very_short = turns(1, SECOND - 1, alone=False)
    return {
        "speech": speech,
        "wrong": wrong,
        "lines": len(counted_lines),
        "shown_lines": sum(1 for i in range(len(lines)) if line_speech[i] > 0),
        "wrong_lines": len(wrong_lines),
        "eligible_speakers": len(eligible),
        "lost": len(lost),
        "replies": {f"{p}#{i}": missed for (p, i), missed in replies.items()},
        "very_short": len(very_short),
        "very_short_wrong": sum(1 for p, i, n in very_short if 2 * turn_wrong.get((p, i), 0) > n),
        "der_error": der_error,
        "der_total": der_total,
        "reference_speakers": len([p for p in people if any(min(e, uem[1]) > max(s, uem[0]) for s, e in ref[p])]),
        "system_speakers": len([s for s in system if any(min(e, uem[1]) > max(b, uem[0]) for b, e in system[s])]),
        "shown_speakers": len(shown_speakers),
    }


def as_turns(items):
    return [(item["start"], item["end"], item["speaker"]) for item in items]


def ratio(a, b):
    return a / b if b else None


def write_manifest(out, split, stream, specs):
    """Writes run.json for a new run: dev takes the whole grid of each method on
    the headset stream, test takes one grid value per method."""
    if split not in MEETINGS or stream not in ("headset", "array"):
        raise SystemExit(f"score.py: no {split} split or {stream} stream")
    if split == "dev" and stream != "headset":
        raise SystemExit("score.py: thresholds are picked on the headset stream")
    methods = []
    for spec in specs:
        name, _, values = spec.partition(":")
        if name not in GRID or name in (m["name"] for m in methods):
            raise SystemExit(f"score.py: a method is S1, S2 or F, each once, not {spec}")
        thresholds = values.split(",")
        try:
            chosen = sorted(float(value) for value in thresholds)
        except ValueError:
            raise SystemExit(f"score.py: the thresholds of {name} are not numbers") from None
        if split == "dev" and chosen != GRID[name]:
            raise SystemExit(f"score.py: dev runs the whole grid of {name}: {','.join(map(str, GRID[name]))}")
        if split == "test" and (len(chosen) != 1 or chosen[0] not in GRID[name]):
            raise SystemExit(f"score.py: test runs one grid value of {name}: one of {','.join(map(str, GRID[name]))}")
        methods.append({"name": name, "thresholds": [str(value) for value in chosen]})
    if not methods:
        raise SystemExit("score.py: name at least one method")
    path = os.path.join(out, "run.json")
    if os.path.exists(path):
        raise SystemExit(f"score.py: {out} holds a run already; use a new output folder")
    with open(path, "w", encoding="utf-8") as f:
        json.dump({"split": split, "stream": stream, "methods": methods}, f, indent=1)


def read_manifest(out):
    with open(os.path.join(out, "run.json"), encoding="utf-8") as f:
        return json.load(f)


def result_folders(manifest):
    """(method, threshold, folder) of each test host of a meeting, O first."""
    return [("O", None, "O")] + [(m["name"], t, f"{m['name']}-{t}") for m in manifest["methods"] for t in m["thresholds"]]


def load_result(folder, meeting) -> dict[str, Any] | None:
    path = os.path.join(folder, f"{meeting}.json")
    if os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    if os.path.exists(os.path.join(folder, f"{meeting}.started")):
        return {"error": "the test host stopped during the split (see logs/)"}
    return None


def score_folders(refs, out):
    manifest = read_manifest(out)
    meetings = MEETINGS[manifest["split"]]
    report = {"split": manifest["split"], "stream": manifest["stream"], "incomplete": [], "methods": {}}
    inputs = {}
    for meeting in meetings:
        rttm, uem_path = os.path.join(refs, f"{meeting}.rttm"), os.path.join(refs, f"{meeting}.uem")
        result = load_result(os.path.join(out, "O"), meeting)
        if not (os.path.exists(rttm) and os.path.exists(uem_path)) or result is None or result.get("error"):
            report["incomplete"].append(meeting)
            continue
        ref_turns, uem = read_rttm(rttm), read_uem(uem_path)
        scores = score_meeting(ref_turns, uem, as_turns(result["lines"]), as_turns(result["turns"]))
        if scores["der_error"] != 0:
            raise SystemExit(f"score.py: the reference turns of {meeting} do not score a DER of 0 against the references")
        if scores["speech"] == 0 or scores["lines"] == 0:
            report["incomplete"].append(meeting)
            continue
        inputs[meeting] = (ref_turns, uem, scores)

    for _, _, name in result_folders(manifest):
        method = {"meetings": {}, "failed": {}, "missing": []}
        for meeting, (ref_turns, uem, base) in inputs.items():
            result = load_result(os.path.join(out, name), meeting)
            if result is None:
                method["missing"].append(meeting)
                continue
            if result.get("error"):
                method["failed"][meeting] = result["error"]
                continue
            scores = score_meeting(ref_turns, uem, as_turns(result["lines"]), as_turns(result["turns"]))
            scores["baseline_shown_lines"] = base["shown_lines"]
            scores["baseline_replies"] = base["replies"]
            scores["audio_seconds"] = result["audioSamples"] / SAMPLE_RATE
            scores["seconds"] = result["loadSeconds"] + result["splitSeconds"]
            scores["memory_bytes"] = result["memoryBytes"]
            method["meetings"][meeting] = scores
        method["pooled"] = pool(method["meetings"])
        report["methods"][name] = method
    baseline = report["methods"]["O"]["pooled"]
    report["line_rules_fail"] = bool(baseline) and not (
        baseline["wrong_time"] <= GATE["wrong_time"]
        and baseline["wrong_time_worst"] <= GATE["wrong_time_meeting"]
        and baseline["wrong_lines"] <= GATE["wrong_lines"]
        and baseline["wrong_lines_worst"] <= GATE["wrong_lines_meeting"]
    )
    return report


def pool(meetings):
    if not meetings:
        return {}
    values = list(meetings.values())
    total = lambda key: sum(m[key] for m in values)
    replies = [missed for m in values for key, missed in m["replies"].items() if not m["baseline_replies"].get(key, True)]
    return {
        "wrong_time": ratio(total("wrong"), total("speech")),
        "wrong_time_worst": max(m["wrong"] / m["speech"] for m in values),
        "wrong_lines": ratio(total("wrong_lines"), total("lines")),
        "wrong_lines_worst": max(m["wrong_lines"] / m["lines"] if m["lines"] else 1.0 for m in values),
        "lost": total("lost"),
        "eligible_speakers": total("eligible_speakers"),
        "line_ratio": ratio(total("shown_lines"), total("baseline_shown_lines")),
        "line_ratio_worst": max(m["shown_lines"] / m["baseline_shown_lines"] for m in values),
        "missed_replies": ratio(sum(replies), len(replies)),
        "replies": len(replies),
        "very_short_wrong": ratio(total("very_short_wrong"), total("very_short")),
        "der": ratio(total("der_error"), total("der_total")),
        "seconds_per_hour": ratio(total("seconds"), total("audio_seconds") / 3600),
        "memory_bytes": max(m["memory_bytes"] for m in values),
    }


def gate(method):
    """The gate rules a method fails."""
    failures = ["7 (failed on " + ", ".join(sorted(method["failed"])) + ")"] if method["failed"] else []
    p = method["pooled"]
    if not p:
        return failures
    checks = [
        ("1", p["wrong_time"] <= GATE["wrong_time"] and p["wrong_time_worst"] <= GATE["wrong_time_meeting"]),
        ("2", p["wrong_lines"] is not None and p["wrong_lines"] <= GATE["wrong_lines"] and p["wrong_lines_worst"] <= GATE["wrong_lines_meeting"]),
        ("3", p["lost"] <= GATE["lost"]),
        ("4", p["line_ratio"] <= GATE["line_ratio"] and p["line_ratio_worst"] <= GATE["line_ratio_meeting"]),
        ("5", p["replies"] == 0 or p["missed_replies"] <= GATE["missed_replies"]),
        ("6", p["seconds_per_hour"] <= GATE["seconds_per_hour"] and p["memory_bytes"] <= GATE["memory_bytes"]),
    ]
    return failures + [rule for rule, passed in checks if not passed]


def percent(value):
    return "n/a" if value is None else f"{100 * value:.1f}%"


def times(value):
    return "n/a" if value is None else f"{value:.2f}"


def number(value):
    return "n/a" if value is None else f"{value:.0f}"


def verdicts(report):
    """Gate verdicts, only for a complete test run on the headset mix."""
    if report["split"] != "test" or report["stream"] != "headset" or report["incomplete"]:
        return {}
    if report["line_rules_fail"]:
        return {name: "no verdict: the line rules fail rule 1 or 2 with the reference turns" for name in report["methods"] if name != "O"}
    result = {}
    for name, method in report["methods"].items():
        if name != "O":
            failed = gate(method)
            if method["missing"]:
                result[name] = "no verdict: no result for " + ", ".join(method["missing"]) + ("; fails " + ", ".join(failed) if failed else "")
            else:
                result[name] = "pass" if not failed else "fail " + ", ".join(failed)
    return result


def print_report(report):
    print(f"{report['split']} set, {report['stream']} stream")
    if report["incomplete"]:
        print(f"Incomplete: no data, no speech or no reference result for {', '.join(report['incomplete'])}. No verdict.")
    if report["line_rules_fail"]:
        print("The reference turns through the line rules fail rule 1 or 2: the line rules fail the gate, not the methods.")
    gate_verdicts = verdicts(report)
    print("| Method | Wrong time (worst) | Wrong lines (worst) | Lost | Lines vs baseline (worst) | Missed replies | DER | s per hour | Memory | Gate |")
    print("|---|---|---|---|---|---|---|---|---|---|")
    for name, method in report["methods"].items():
        p = method["pooled"]
        verdict = gate_verdicts.get(name, "")
        if not verdict and method["failed"]:
            verdict = "failed on " + ", ".join(sorted(method["failed"]))
        if not p:
            print(f"| {name} | no scores | | | | | | | | {verdict} |")
            continue
        print(
            f"| {name} | {percent(p['wrong_time'])} ({percent(p['wrong_time_worst'])}) "
            f"| {percent(p['wrong_lines'])} ({percent(p['wrong_lines_worst'])}) "
            f"| {p['lost']} of {p['eligible_speakers']} "
            f"| {times(p['line_ratio'])} ({times(p['line_ratio_worst'])}) "
            f"| {percent(p['missed_replies'])} of {p['replies']} "
            f"| {percent(p['der'])} | {number(p['seconds_per_hour'])} | {p['memory_bytes'] / 1e6:.0f} MB | {verdict} |"
        )
    if report["split"] == "dev":
        for method, (threshold, value) in sorted(pick_thresholds(report).items()):
            print(f"Chosen on dev: {method} threshold {threshold} (wrong time {percent(value)})")


def pick_thresholds(report):
    """Per method, the threshold with the lowest pooled wrong time over all dev
    meetings; a tie goes to the value nearest the default, then the lower one.
    No pick while a meeting or a threshold of that method has no result."""
    if report["incomplete"]:
        return {}
    candidates = {}
    for name, method in report["methods"].items():
        if name == "O":
            continue
        base, threshold = name.split("-", 1)
        complete = not method["missing"] and not method["failed"]
        candidates.setdefault(base, []).append((complete, method["pooled"].get("wrong_time"), float(threshold), threshold))
    picks = {}
    for base, options in candidates.items():
        if all(complete for complete, *_ in options):
            tenths = lambda value: round(10 * value)
            _, value, _, threshold = min(options, key=lambda o: (o[1], abs(tenths(o[2]) - tenths(DEFAULT_THRESHOLD[base])), o[2]))
            picks[base] = (threshold, value)
    return picks


def check_fixtures(fixtures, lines_folder):
    failures = 0
    names = sorted(name for name in os.listdir(fixtures) if name.endswith(".json"))
    for name in names:
        with open(os.path.join(fixtures, name), encoding="utf-8") as f:
            fixture = json.load(f)
        with open(os.path.join(lines_folder, f"{fixture['name']}.lines.json"), encoding="utf-8") as f:
            lines = as_turns(json.load(f))
        expect = fixture["expect"]
        problems = []
        if "lines" in expect:
            wanted = [(samples(s), samples(e), speaker) for s, e, speaker in expect["lines"]]
            if lines != wanted:
                problems.append(f"lines {lines} != {wanted}")
        if "line_count" in expect and len(lines) != expect["line_count"]:
            problems.append(f"{len(lines)} lines, {expect['line_count']} expected")
        if "reference" in fixture:
            ref = [(samples(t["start"]), samples(t["end"]), t["speaker"]) for t in fixture["reference"]]
            turns = [(samples(t["start"]), samples(t["end"]), t["speaker"]) for t in fixture["turns"]]
            uem = (samples(fixture["chunks"][0]["start"]), samples(fixture["chunks"][-1]["end"]))
            scores = score_meeting(ref, uem, lines, turns)
            got = {
                "wrong_time": [scores["wrong"] / SECOND, scores["speech"] / SECOND],
                "wrong_lines": [scores["wrong_lines"], scores["lines"]],
                "lost": [scores["lost"], scores["eligible_speakers"]],
            }
            for key, value in got.items():
                if key in expect and [round(x, 6) for x in value] != [round(x, 6) for x in expect[key]]:
                    problems.append(f"{key} {value} != {expect[key]}")
        print(f"{'ok  ' if not problems else 'FAIL'} {fixture['name']}" + "".join(f"\n     {p}" for p in problems))
        failures += bool(problems)
    print(f"{len(names) - failures} of {len(names)} fixtures pass")
    return 1 if failures or not names else 0


def main(args):
    if args[:1] == ["fixtures"] and len(args) == 3:
        return check_fixtures(args[1], args[2])
    if args[:1] == ["manifest"] and len(args) >= 5:
        write_manifest(args[1], args[2], args[3], args[4:])
        return 0
    if args[:1] == ["runs"] and len(args) == 2:
        for method, threshold, folder in result_folders(read_manifest(args[1])):
            print(method, threshold or "-", folder)
        return 0
    if args[:1] == ["meetings"] and len(args) == 3:
        report = score_folders(args[1], args[2])
        with open(os.path.join(args[2], "scores.json"), "w", encoding="utf-8") as f:
            json.dump(report, f, indent=1, sort_keys=True, allow_nan=False)
        print_report(report)
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
