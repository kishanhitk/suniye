# Speaker split eval (KIS-440)

Measures whether a local speaker split is good enough to show a speaker on each line of a group call's "Them" track. The method splits one track into speaker turns. The lines are the app's `MeetingSegmenter` chunks, cut again where a speaker starts. Each line shows one speaker.

## Data

- AMI Meeting Corpus, CC BY 4.0. Headset mix (`Mix-Headset.wav`, the stand-in for call audio) and one table microphone (`Array1-01.wav`, the stand-in for one room).
- Test: IS1009a-d, ES2004a-d, TS3003a-d, EN2002a-d (Full-corpus-ASR split), 9.06 hours per stream.
- Dev, for thresholds only: IS1008a, ES2011a, TS3004a, IB4001, 1.44 hours.
- References: `only_words` RTTM and UEM of [BUTSpeechFIT/AMI-diarization-setup](https://github.com/BUTSpeechFIT/AMI-diarization-setup) at commit 2509d893.
- All downloads are untrusted. `fetch.py` checks each file before any other tool reads it: byte count, the WAV chunks and format (16 kHz, mono, 16-bit PCM), the RTTM and UEM fields, and that the UEM ends within 2 s of the audio. A file that fails is deleted.

## Methods

| Method | Model | Threshold grid (default first) |
|---|---|---|
| O | The reference turns | none |
| S1 | sherpa-onnx v1.13.8: pyannote segmentation 3.0 + NeMo TitaNet small | 0.5, 0.3, 0.4, 0.6, 0.7 |
| S2 | sherpa-onnx v1.13.8: pyannote segmentation 3.0 + WeSpeaker ResNet34 VoxCeleb | 0.5, 0.3, 0.4, 0.6, 0.7 |
| F | FluidAudio 0.18.8 offline diarizer (pyannote community-1 Core ML, VBx) | 0.6, 0.4, 0.5, 0.7, 0.8 |

- sherpa-onnx: fast clustering, no speaker count, 4 threads. The app's library is built with speaker diarization off, so `build_sherpa.sh` builds the same tag and flags with it on into `<data>/sherpa-lib/`, and `run.sh` loads that library into the S1 and S2 test hosts only.
- FluidAudio: the model files of the revision that FluidAudio 0.18.8 pins (`df2625ac`). The test runs FluidAudio in offline mode, so it never downloads.
- `models.txt` lists every model file with its URL and SHA-256. `fetch.py models` checks each hash before the file gets its name. The sherpa-onnx hashes come from the first download; the FluidAudio hashes were checked against the Hub on 2026-12-21.
- The threshold of each method is picked on dev by the lowest pooled wrong time. A tie goes to the value nearest the default, then the lower value. The test set runs once with it.

## Line rules

Times are 16 kHz sample positions.

1. `MeetingSegmenter` cuts the track as for the call track: 6 to 12 s chunks.
2. A speaker cut goes where a speaker starts a turn after a time of not talking. Silence makes no cut.
3. In time order, a piece under 1 s joins the piece before it; the first piece joins the next one. This repeats until no piece is under 1 s.
4. Each piece is a line. It shows the speaker with the most time in it; on a tie, the speaker whose time starts first, then the lower name. A line with no speech shows the speaker of the last turn before it, or of the first turn after it.

## Scores

All scores count reference speech inside the UEM, each moment once.

- Map: per meeting, shown line speakers 1 to 1 to reference speakers, with the most time where that speaker shows and that person talks alone (Hungarian method). A tie goes to the map with the most time where the shown speaker is one of the people talking, then to the scorer's fixed order of names.
- Wrong time: speech time where the shown speaker, after the map, is not one of the people talking.
- Wrong lines: of the lines with at least half their time in speech, those with more than half of their speech time wrong.
- Lost speakers: a person with at least 30 s of speech alone, less than half of it shown under that person.
- Missed replies: turns of 1 to 2 s with nobody else talking, that the baseline (O through the line rules) shows right, now more than half wrong.
- Lines vs baseline: lines that hold any speech, over the same count for the baseline. A line with no speech shows no text.
- DER: strict (no collar, overlap scored), on the raw turns. Context only.
- Speed: load and split seconds per hour of audio, one fresh test host per meeting. Memory: peak physical footprint of the test host above its footprint at test start.

## Gate (headset mix, 16 test meetings)

1. Wrong time at most 10% pooled, 20% in each meeting.
2. Wrong lines at most 10% pooled, 20% in each meeting.
3. At most 2 lost speakers.
4. Lines at most 1.5 times the baseline pooled, 2 times in each meeting.
5. Missed replies at most 20% (passes when there is no such reply).
6. At most 120 s per hour of audio, and 1 GB (10^9 bytes) of memory.
7. A result on every meeting. An error or a crash on any meeting fails the method.

A meeting with no data, or with no speech or no counted baseline line, leaves the run with no verdict. These numbers are product choices, fixed before any result.

Checks: the reference turns score a DER of exactly 0 against the references (`score.py` stops otherwise), and the fixtures pass.

## Run

Every run generates `SuniyeEval.xcodeproj` at the repo root from `project.yml` here (the app spec plus the `SuniyeEvalTests` target and FluidAudio, with the app's package pins) and builds its `SuniyeEval` scheme into the checkout's `.derivedData-eval`. The app project has no FluidAudio entry, so app builds and CI never fetch it. Each run stops when the free disk would go under `SPEAKER_EVAL_MIN_FREE_GB` (default 1).

The scripts run on Python 3.9 or later. `fetch.py models` extracts archives only with `tarfile.data_filter`: Python 3.9.17+, 3.10.12+, 3.11.4+ or 3.12+. The macOS `/usr/bin/python3` (3.9.6) lacks it.

```bash
DATA=/path/outside/the/repo/kis-440-data
python3 -I evals/speaker-split/fetch.py models "$DATA"
evals/speaker-split/build_sherpa.sh "$DATA"

# Line rules and scorer, on fixtures/ (the worked examples of the plan)
evals/speaker-split/run.sh . "$DATA" "$DATA/out/fixtures" fixtures

# Thresholds on dev, then the test set with the chosen ones
evals/speaker-split/run.sh . "$DATA" "$DATA/out/dev" dev headset S1:0.3,0.4,0.5,0.6,0.7 S2:0.3,0.4,0.5,0.6,0.7 F:0.4,0.5,0.6,0.7,0.8
evals/speaker-split/run.sh . "$DATA" "$DATA/out/test" test headset S1:<t> S2:<t> F:<t>

# The eval build is about 2 GB; delete it after the last run
rm -rf .derivedData-eval
```

- Each run needs a new output folder. `run.json` names its split, stream, methods and thresholds, and only those result folders are scored. Dev takes the whole grid of each method on the headset stream; test takes one grid value per method.
- One meeting at a time: fetch into `audio/<stream>/`, the reference turns, then one fresh test host per method and threshold, then the audio is deleted (`SPEAKER_EVAL_KEEP=1` keeps it).
- The gate verdict is given only for a complete test run on the headset stream. If the reference turns fail rule 1 or 2 through the line rules, the report says that the line rules fail, and gives no method verdict.
- `SPEAKER_EVAL_NO_BUILD=1` skips the build and runs the last `build-for-testing` products.
- `SPEAKER_EVAL_GATE=<command>` starts each build and test host through that command (`<command> xcodebuild ...`), for example a script that waits until the machine has room. It must `exec` the command, so that a disk stop reaches xcodebuild. Speed scores need a machine with no other heavy work.
- Free disk: the build stops at once under the floor; a meeting whose audio would take the disk under it is not fetched; a run that sees the disk under it finishes the meeting in progress and stops.
- A test host that stops during a split leaves `<method>-<threshold>/<meeting>.started` with no result: that method failed on that meeting.
- `score.py meetings <data>/refs <out>` prints the table again and writes `scores.json`.
