# /// script
# requires-python = "==3.12.*"
# dependencies = ["numpy==2.5.5", "soundfile==0.14.0"]
# ///
"""Builds the public clip sets for the speech model measurements.

    uv run prepare_public_sets.py librispeech --source <LibriSpeech folder> --output <folder>
    uv run prepare_public_sets.py ami --audio <folder> --annotations <folder> --output <folder>

librispeech: 100 utterances of test-clean and 100 of test-other, drawn with
seed 306 from those of at most 35 s. Writes 16k/<id>.wav (the original
samples), 48k/<id>.wav (afconvert to 48 kHz, the rate the microphone gives the
app), clips.json for parity.py and references.json.

ami: meeting IN1016 of the AMI Meeting Corpus (CC BY 4.0). --audio holds
IN1016.Headset-<n>.wav and --annotations the unpacked ami_public_manual
archive. you.wav is headset 0 and them.wav the other headsets added. Each
headset is silent outside its speaker's annotated segments, so each track
holds only its own speakers. references.json holds each track's words in time
order.
"""

import argparse
import json
import math
import random
import subprocess
import xml.etree.ElementTree as ElementTree
from pathlib import Path

import numpy as np
import soundfile

SEED = 306
PER_SUBSET = 100
MAX_SECONDS = 35
CAPTURE_RATE = 48_000
MEETING = "IN1016"


def librispeech(source, output):
    for folder in ("16k", "48k"):
        (output / folder).mkdir(parents=True, exist_ok=True)
    clips, references = [], {}
    for subset in ("test-clean", "test-other"):
        utterances = {}
        for transcript in sorted((source / subset).rglob("*.trans.txt")):
            for line in transcript.read_text().splitlines():
                utterance, text = line.split(" ", 1)
                utterances[utterance] = (transcript.parent / f"{utterance}.flac", text)
        eligible = [
            utterance
            for utterance, (path, _) in sorted(utterances.items())
            if soundfile.info(path).duration <= MAX_SECONDS
        ]
        for utterance in sorted(random.Random(SEED).sample(eligible, PER_SUBSET)):
            path, text = utterances[utterance]
            audio, rate = soundfile.read(path, dtype="int16")
            narrow = output / "16k" / f"{utterance}.wav"
            soundfile.write(narrow, audio, rate, subtype="PCM_16")
            wide = output / "48k" / f"{utterance}.wav"
            subprocess.run(
                ["afconvert", "-f", "WAVE", "-d", f"LEF32@{CAPTURE_RATE}", "--src-complexity", "bats", "-r", "127", narrow, wide],
                check=True,
            )
            clips.append({"id": utterance, "path": str(narrow), "language": "en"})
            references[utterance] = text
    (output / "clips.json").write_text(json.dumps(clips, indent=1) + "\n")
    (output / "references.json").write_text(json.dumps(references, indent=1) + "\n")
    print(f"{len(clips)} clips in {output}")


def required(element, name):
    value = element.get(name)
    if value is None:
        raise ValueError(f"<{element.tag}> has no {name} attribute")
    return value


def speakers_by_channel(annotations):
    meetings = ElementTree.parse(annotations / "corpusResources" / "meetings.xml").getroot()
    meeting = next(m for m in meetings.iter("meeting") if m.get("observation") == MEETING)
    return {int(required(s, "channel")): required(s, "nxt_agent") for s in meeting.iter("speaker")}


def segments(annotations, agent):
    root = ElementTree.parse(annotations / "segments" / f"{MEETING}.{agent}.segments.xml").getroot()
    return [(float(required(s, "transcriber_start")), float(required(s, "transcriber_end"))) for s in root.iter("segment")]


def words(annotations, agent):
    """(start, word) of each spoken word, punctuation left out. A word with no
    start time takes the time of the word before it."""
    root = ElementTree.parse(annotations / "words" / f"{MEETING}.{agent}.words.xml").getroot()
    timed, start = [], 0.0
    for word in root.iter("w"):
        if word.get("punc") == "true":
            continue
        if word.text is None:
            raise ValueError(f"word {word.get('{http://nite.sourceforge.net/}id')} has no text")
        start = float(word.get("starttime", start))
        timed.append((start, word.text.strip()))
    return timed


def gated_headset(audio_folder, channel, spans):
    audio, rate = soundfile.read(audio_folder / f"{MEETING}.Headset-{channel}.wav", dtype="float32")
    keep = np.zeros(len(audio), dtype=bool)
    for start, end in spans:
        keep[int(start * rate) : math.ceil(end * rate)] = True
    return np.where(keep, audio, 0.0).astype(np.float32), rate


def ami(audio_folder, annotations, output):
    output.mkdir(parents=True, exist_ok=True)
    agents = speakers_by_channel(annotations)
    headsets = {channel: gated_headset(audio_folder, channel, segments(annotations, agent)) for channel, agent in sorted(agents.items())}
    rates = {rate for _, rate in headsets.values()}
    if len(rates) != 1:
        raise ValueError(f"the headsets differ in sample rate: {sorted(rates)}")
    (rate,) = rates
    length = max(len(audio) for audio, _ in headsets.values())
    padded = {channel: np.pad(audio, (0, length - len(audio))) for channel, (audio, _) in headsets.items()}
    soundfile.write(output / "you.wav", padded[0], rate, subtype="FLOAT")
    others = [audio for channel, audio in padded.items() if channel != 0]
    soundfile.write(output / "them.wav", np.sum(others, axis=0, dtype=np.float32), rate, subtype="FLOAT")

    you = words(annotations, agents[0])
    them = sorted(
        (timed for channel, agent in agents.items() if channel != 0 for timed in words(annotations, agent)),
        key=lambda timed: timed[0],
    )
    references = {"you": " ".join(word for _, word in you), "them": " ".join(word for _, word in them)}
    (output / "references.json").write_text(json.dumps(references, indent=1) + "\n")
    print(f"{MEETING}: {length / rate / 60:.1f} min, you {len(you)} words, them {len(them)} words")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    libri = commands.add_parser("librispeech")
    libri.add_argument("--source", type=Path, required=True)
    libri.add_argument("--output", type=Path, required=True)
    meeting = commands.add_parser("ami")
    meeting.add_argument("--audio", type=Path, required=True)
    meeting.add_argument("--annotations", type=Path, required=True)
    meeting.add_argument("--output", type=Path, required=True)
    arguments = parser.parse_args()
    if arguments.command == "librispeech":
        librispeech(arguments.source, arguments.output)
    else:
        ami(arguments.audio, arguments.annotations, arguments.output)


if __name__ == "__main__":
    main()
