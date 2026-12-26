# /// script
# requires-python = "==3.12.*"
# dependencies = ["transformers==5.27.0", "huggingface-hub==2.6.0", "rapidfuzz==3.14.7"]
# ///
"""Scores speech model runs: word error rate, latency and memory.

    uv run score.py wer --references references.json RUN [RUN ...]
    uv run score.py agree RUN RUN

RUN is a file that ASRModelComparisonTests writes (results-<model>.json or
meeting-<model>.json) or that scripts/cohere_transcribe_export/parity.py writes.

wer: both sides go through the Whisper English normalizer, as on the Open ASR
Leaderboard, with the spelling map of openai/whisper-large-v3. Then a word
that repeats the word before it is dropped on both sides, because clean
transcripts leave such repeats out on purpose. The error rate is the edit
distance summed over all clips, divided by the reference words. Latency is
the median and the 90th percentile (nearest rank) of the pass over the clips;
"cold" is the decode before the pass, the first one after the load. Memory is
what the model adds to the process footprint, as Activity Monitor counts it:
the peak footprint minus the footprint before the load. It is not measured when
the process had its peak before the load. A run with a load error or a failed
decode is not scored.

agree: how many clips have the same text in both runs, then each pair that
differs. Both runs must cover the same clips.
"""

import argparse
import json
import math
import statistics
from pathlib import Path

from huggingface_hub import hf_hub_download
from rapidfuzz.distance import Levenshtein
from transformers.models.whisper.english_normalizer import EnglishTextNormalizer

SPELLING_REPO = "openai/whisper-large-v3"
SPELLING_REVISION = "06f233fe06e710322aca913c1bc4249a0d71fce1"
GIB = 1 << 30


class Run:
    """The texts of one run by clip id, and its timings when it has them."""

    def __init__(self, path):
        data = json.loads(Path(path).read_text())
        self.path = path
        self.decode_ms = []
        self.stats = {}
        if "segments" in data:
            self.label = data["name"]
            tracks = {track: [] for track in data["tracks"]}
            for segment in sorted(data["segments"], key=lambda segment: segment["start"]):
                tracks[segment["track"]].append(segment["text"])
            self.texts = {track: " ".join(texts) for track, texts in tracks.items()}
            load_ms = data.get("loadMs")
            self.stats = {
                "load s": None if load_ms is None else load_ms / 1000,
                "pass min": data["passSeconds"] / 60,
                "pass / audio": data["passSeconds"] / data["audioSeconds"],
                **memory_stats(data["memory"]),
            }
        elif "models" in data:
            (model,) = data["models"]
            if model.get("error"):
                raise SystemExit(f"{path}: {model['name']} did not load: {model['error']}")
            failed = [result for result in model["results"] if result.get("error")]
            if failed:
                raise SystemExit(f"{path}: {len(failed)} of {len(model['results'])} decodes failed, first {failed[0]['file']}: {failed[0]['error']}")
            self.label = model["name"]
            self.texts = {Path(result["file"]).stem: result["text"] for result in model["results"]}
            self.decode_ms = [result["ms"] for result in model["results"]]
            seconds = sum(clip["seconds"] for clip in data["clips"])
            self.stats = {
                "load s": model["loadMs"] / 1000,
                "cold ms": model.get("coldMs"),
                "median ms": statistics.median(self.decode_ms),
                "p90 ms": nearest_rank(self.decode_ms, 0.9),
                "RTF": sum(self.decode_ms) / 1000 / seconds,
                **memory_stats(model.get("memory")),
            }
        else:
            self.label = Path(path).stem
            self.texts = {clip: result["text"] for clip, result in data["clips"].items()}
            self.decode_ms = [result["ms"] for result in data["clips"].values()]


def memory_stats(memory):
    if memory is None:
        return {}
    if memory["peakBytes"] <= memory["peakBeforeLoadBytes"]:
        return {"added GiB": "not measured (the peak came before the load)"}
    return {"added GiB": (memory["peakBytes"] - memory["beforeLoadBytes"]) / GIB}


def nearest_rank(values, fraction):
    ordered = sorted(values)
    return ordered[max(0, math.ceil(fraction * len(ordered)) - 1)]


def scoring_words(normalize, text):
    words = normalize(text).split()
    return [word for index, word in enumerate(words) if index == 0 or word != words[index - 1]]


def wer(arguments):
    spelling = json.loads(Path(hf_hub_download(SPELLING_REPO, "normalizer.json", revision=SPELLING_REVISION)).read_text())
    normalize = EnglishTextNormalizer(spelling)
    references = {clip: scoring_words(normalize, text) for clip, text in json.loads(arguments.references.read_text()).items()}
    for path in arguments.runs:
        run = Run(path)
        missing = sorted(set(references) - set(run.texts))
        if missing:
            raise SystemExit(f"{path}: no text for {len(missing)} clips, first {missing[0]}")
        errors = {clip: Levenshtein.distance(words, scoring_words(normalize, run.texts[clip])) for clip, words in references.items()}
        total = sum(len(words) for words in references.values())
        line = [f"{run.label}: WER {100 * sum(errors.values()) / total:.2f}% ({sum(errors.values())}/{total} words, {len(references)} clips)"]
        if len(references) <= 4:
            line += [f"{clip} {100 * errors[clip] / len(words):.2f}%" for clip, words in references.items()]
        line += [
            f"{name} {value:.2f}" if isinstance(value, float) else f"{name} {value}"
            for name, value in run.stats.items()
            if value is not None
        ]
        print(", ".join(line))


def agree(arguments):
    first, second = Run(arguments.runs[0]), Run(arguments.runs[1])
    only_one = sorted(set(first.texts) ^ set(second.texts))
    if only_one:
        raise SystemExit(f"{len(only_one)} clips are in only one run, first {only_one[0]}")
    clips = sorted(first.texts)
    differing = [clip for clip in clips if first.texts[clip] != second.texts[clip]]
    print(f"{first.label} | {second.label}: {len(clips) - len(differing)}/{len(clips)} identical")
    for clip in differing:
        print(f"{clip}\n  {first.texts[clip]}\n  {second.texts[clip]}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    score = commands.add_parser("wer")
    score.add_argument("--references", type=Path, required=True)
    score.add_argument("runs", nargs="+")
    compare = commands.add_parser("agree")
    compare.add_argument("runs", nargs=2)
    arguments = parser.parse_args()
    {"wer": wer, "agree": agree}[arguments.command](arguments)


if __name__ == "__main__":
    main()
