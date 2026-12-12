# Core ML Nano export (KIS-331)

Date: 2026-12-12. Machine: MacBook with M5, macOS 27.2. Branch `kis-331-ios-export-our-own-core-ml-cohere-nano-model-with`.

## Result

- Suniye's own Core ML export of Cohere Transcribe 2 Nano gives the same text as the Mac Nano engine on 199 of 200 LibriSpeech clips. WER is the same: 2.00%.
- On the Mac Neural Engine, a clip decodes in 86 to 87 ms (median) and 191 to 194 ms (p95). The reference export takes 103 to 105 ms and 185 to 189 ms.
- Peak memory on the Mac is 50 MiB above the process before load. The reference export peaks at 33 MiB above the process before load in a warm run.
- The first load compiles for the Neural Engine: 41 s on a free Mac, 90 s with a load average of 93. Later loads take 125 to 134 ms.
- On the iPhone 13 mini (4 GB), the decode gives the same tokens as the Mac on all 200 clips, in the app and in a keyboard extension. In the morning runs, the median decode was 131 to 136 ms. In the afternoon runs it was 216 to 427 ms, for a reason that was not found.
- The whole app process peaks at 44 to 53 MiB on the iPhone 13 mini.
- A keyboard extension on the iPhone 13 mini can run this model. Its limit is 77 MiB in total. In 2 runs of 200 clips, the keyboard peaked at 49.5 and 49.7 MiB.
- The app and its keyboard do not share the Neural Engine compile. With the same `.mlmodelc`, each switch between the app and the keyboard makes a slow load, 104 to 119 s on the iPhone 13 mini. The load times show a new Neural Engine compile (inferred, no stage marks the compile). Two app runs in a row load in 1.5 s.
- Decision (manager, 2026-12-12, before the corrected memory numbers): keep this export. The keyboard runs Nano only when the measured available memory allows it (a run-time memory gate). The manager said that the gate design works with either keyboard result.

## Files

- Export script, check scripts and steps: `scripts/cohere_coreml_export/` (`README.md` has the steps and the model contract).
- Models (not in git): `/Users/kishan/dev/.ios-research/models/suniye-coreml-nano/v1/`. `metadata.json` lists the size and SHA-256 of each file.
- Run outputs: `/Users/kishan/dev/.ios-research/kis-331/` (iPhone runs in `phone/`) (`clips-v1b.json`, `bench-v1b-run{1,2,3}.json`, `encoder-v1b.json`, `v1b-chain.log`, `parity-v1-and-reference.log`).
- Source: `CohereLabs/cohere-transcribe-2.0-nano` at revision `5c711e69110b7a9759876fe2e1ad4d831ab7bdc8`, Apache-2.0. `LICENSE-model.md` goes with the model files.

## Text on 200 clips

Clips: `~/dev/.glance-pages/cohere-transcribe-2/clips/librispeech`, 1.5 s to 26.0 s, median 5.0 s. The app's `AudioResampler` converts them from 48 kHz to 16 kHz.

| Engine | WER | Same text as Mac Nano |
|---|---|---|
| Mac Nano (cohere-metal int8, loop rule v2) | 2.00% (73/3648) | 200/200 |
| Suniye Core ML v1 | 2.00% (73/3648) | 199/200 |
| Reference export, same decode rules | 2.03% (74/3648) | 198/200 |

- Tolerance: WER at most 0.1 points above the Mac, and at least 198 of 200 texts the same. v1 meets it.
- The one difference from the Mac, clip `4992-41797-0016`:
  - Mac: "They couldn't run or move, they're just paceboard."
  - v1: "They couldn't run or move. They're just paceboard."
- v1 and the reference export differ on 1 clip, `8455-210777-0055`. The reference adds a word that is not in the audio ("Britain Eula"). v1 and the Mac give "Britain.".
- All 200 clips passed with greedy search. No clip needed beams or halves.
- Decode rules in the check: clean English prompt (token IDs 13764, 7, 4, 5, 222, 62), loop rule v2 (greedy, then 4 beams, then halves), as in `CohereTranscribeDecoding.swift` on main.

## Encoder parity

`eval.py parity` compares the Core ML encoder output with the float32 transformers encoder on the unpadded clip. 8 clips, 147 to 2598 mel frames, every input length that holds each clip.

- Padding has no effect. For each clip, the error is the same in all input lengths.
- All outputs are finite.
- The relative RMS error is 0.017 to 0.083. The reference export gives 0.015 to 0.079 on the same clips. The error comes from the int8 weights and float16, not from the padding.
- `bench` and `eval.py` give the same text on all 200 clips.

## Speed on the Mac Neural Engine

`bench` runs the models as an app does: compiled `.mlmodelc`, `cpuAndNeuralEngine`, greedy search, input arrays made once. It does not include the log-mel front end. 200 clips, 3 runs.

| | v1 run 1 | v1 run 2 | v1 run 3 | Reference (2 runs) |
|---|---|---|---|---|
| Load | 89.8 s (Neural Engine compile, Mac under load) | 134 ms | 125 ms | 13.9 s, then 88 ms |
| First decode | 118 ms | 118 ms | 114 ms | |
| Median decode | 94.8 ms | 87.2 ms | 86.1 ms | 103 to 105 ms |
| p95 decode | 211.0 ms | 190.7 ms | 194.4 ms | 185 to 189 ms |
| Decode time per decoder step, encoder included | 3.36 ms | 3.08 ms | 3.08 ms | 3.6 ms |

- Mac Nano on the GPU: median 27.9 ms on the same clips. The Neural Engine path is slower on the Mac. The iOS engine uses Core ML on the Neural Engine (KIS-330 design).
- Run 1 was the first run after the compile and is slower. Runs 2 and 3 are the steady numbers.
- The first load of an earlier build with the same graph took 41.1 s on a free Mac. That build differed only in the int8 rotary tables (see Review).
- `eval.py clips` times are not speed numbers. They include the Python front end, and the Mac had a load average of 93 during that run.

Encoder time, one `predict` call, noise input, median of 10 (`encoder-v1b.json`, a separate run with the CPU 66% idle; during the chain, under load, the times were 10.1, 16.8, 34.1 and 63.9 ms):

| Input length | Mel frames | Encoder frames | Time |
|---|---|---|---|
| 5 s | 504 | 63 | 7.0 ms |
| 10 s | 1000 | 125 | 9.7 ms |
| 20 s | 2000 | 250 | 21.1 ms |
| 35 s | 3504 | 438 | 47.2 ms |

Compute plan (MLComputePlan, default input length): encoder 2920 operations on the Neural Engine and 14 on the CPU (cost 0.000). Decoder: all 530 operations on the Neural Engine.

## iPhone 13 mini

`phone/` builds an app (`dev.suniye.coremlbench`) that runs `bench/BenchCore.swift`, the same code as the Mac bench. The model, the mel files and the clips go into a Documents folder with `devicectl device copy to`. Each launch runs once and writes `<tag>.json`.

- Phone: iPhone14,4 (iPhone 13 mini, 4 GB), iOS 27.0.1, on power. The app has no increased-memory-limit entitlement.
- Before each run, a screenshot showed the home screen, Settings or the harness. Screenshots and JSON: `/Users/kishan/dev/.ios-research/kis-331/phone/`.

Morning runs (run 1 to 3), with the model in the app's own Documents folder:

| | Run 1 | Run 2 | Run 3 |
|---|---|---|---|
| Load | 59.3 s (Neural Engine compile) | 229 ms | 215 ms |
| First decode | 370 ms | 157 ms | 176 ms |
| Median decode | 136.3 ms | 132.4 ms | 131.2 ms |
| p95 decode | 328.0 ms | 302.9 ms | 303.9 ms |
| Decode time per decoder step, encoder included | 5.05 ms | 4.87 ms | 4.89 ms |
| Same tokens as the Mac Core ML run | 200/200 | 200/200 | 200/200 |

- `MLModel.compileModel` took 0.46 s (encoder) and 0.09 s (decoder). The 59.3 s does not include them. All of it is the first `MLModel` load, which compiles for the Neural Engine.
- `os_proc_available_memory` at the start was 2092 MiB.
- The decode is 1.5 to 1.6 times slower than on the M5 (86 ms median in the same bench).
- The memory numbers of these runs are not used. That bench version kept objects from every clip until the end of the run (see Memory).

Afternoon runs, with the model in the app group folder and the corrected bench. The order was app4, kb5, app5, app6, kb6, app7. The keyboard runs (kb) are in the next section.

| | app4 | app5 | app6 | app7 |
|---|---|---|---|---|
| Run before it | clean install | keyboard | app | keyboard |
| Load | 72.0 s | 104.7 s | 1.5 s | 104.4 s |
| Median decode | 427.2 ms | 258.0 ms | 215.9 ms | 244.8 ms |
| p95 decode | 933.2 ms | 634.5 ms | 492.9 ms | 558.7 ms |
| Peak footprint, whole process | 44.2 MiB | 52.9 MiB | 52.1 MiB | 50.2 MiB |
| Same tokens as the Mac Core ML run | 200/200 | 200/200 | 200/200 | 200/200 |

- The afternoon decodes are 1.6 to 3.3 times slower than the morning decodes. The phone was not under my control before 14:21: another session had run its own tests on it. I did not find the cause. Heat after many compiles is possible but was not measured.
- Stages in app4 (`<tag>.stages.txt`): after the compile 8.1 MiB, after the load 12.1 MiB, after the first decode 32.1 MiB, peak up to the first decode 42.5 MiB.

## Keyboard extension on the iPhone 13 mini

The harness also has a keyboard, Bench Keyboard (`dev.suniye.coremlbench.keyboard`). It runs the same bench code in the keyboard process, on the files in the app group folder. The app and the keyboard therefore load the same `.mlmodelc` files from the same path. UI tests in `phone/UITests` add the keyboard, turn on Full Access in Settings, and select it with the globe key. The keyboard writes its footprint and `os_proc_available_memory` every 0.5 s to `<tag>.trace.txt`, and one line per stage to `<tag>.stages.txt`.

| | kb5 | kb6 |
|---|---|---|
| Run before it | app4 (first compile) | app6 (warm app run) |
| Available at start | 68.7 MiB (footprint 8.3 MiB) | 68.9 MiB (footprint 8.1 MiB) |
| After the compile step | 8.5 MiB | 8.2 MiB |
| After the load | 17.7 MiB (peak 44.5 MiB) | 17.5 MiB (peak 46.7 MiB) |
| After the first decode | 37.8 MiB (peak 44.5 MiB) | 37.5 MiB (peak 46.7 MiB) |
| Peak over 200 clips | 49.7 MiB | 49.5 MiB |
| Load | 119.3 s | 112.5 s |
| Median decode | 278.5 ms | 287.8 ms |
| Same tokens as the Mac Core ML run | 200/200 | 200/200 |

- Memory limit: footprint plus available memory is 77 MiB in the keyboard, in every run. The peak, 49.7 MiB, leaves 27 MiB. This includes the bench's own data for one clip.
- The peak during the load (44.5 to 46.7 MiB) comes before the first decode. The footprint then falls to about 18 MiB.
- Compile reuse: no. The table and the app runs show the pattern:
  - app after app: 1.5 s (app6).
  - keyboard after app: 112.5 and 119.3 s.
  - app after keyboard: 104.4 and 104.7 s.
  So, inferred from the load times, the app and the keyboard do not share the Neural Engine compile, and a compile in one of them removes the other's. On the iPhone 13 mini, every switch between the app and the keyboard costs a full compile. The cause in the system was not examined.
- The keyboard limit on the 8 GB iPhone 17 is about 177 MB (the unit is as the manager gave it). It was not measured in this work.

Earlier keyboard runs, replaced by the table:
- kb2 and kb3: Jetsam stopped the keyboard (`per-process-limit`, 77.3 and 78.6 MiB in `logs/JetsamEvent-130728.ips`). That bench read the mel values of all 200 clips (31.8 MiB) before the first decode, and kept the objects of every clip until the end of the run.
- kb4: one clip at a time, but no autorelease pool for each clip. The keyboard compiled the model itself (the app run before it did not start). After the load 17.8 MiB, after the first decode 38.1 MiB, then the footprint grew during the next decodes to 72.5 MiB, and the keyboard ended at 88 s.
- kb1: the UI test closed the app at its end, so the keyboard went to the background during the load.

Traces, Jetsam logs and screenshots: `/Users/kishan/dev/.ios-research/kis-331/phone/`. The harness, its keyboard and the UI test runner were uninstalled after the runs.

## Memory

Process footprint on the Mac, compared with the footprint before load. 200 clips, warm runs (the compile was done before):

| | After load | Peak during the first decode | Peak during 200 clips | End |
|---|---|---|---|---|
| v1 (2 runs) | +9 MiB | +29 MiB | +50 MiB | +41 MiB |
| Reference export (1 warm run) | +6 MiB | +32 MiB | +33 MiB | +33 MiB |

- A reference run that also did the Neural Engine compile peaked at +80 MiB. The compile is not part of a warm run.
- v1 peaks 17 MiB higher than the reference in a warm run. v1 has 4 encoder input lengths and the reference has 1. That is a likely cause, but it was not tested.
- The first version of this report gave +124 MiB (v1) and +239 MiB (reference). Those numbers were wrong. The bench decoded the clips in one loop with no autorelease pool for each clip, so the objects of every clip stayed until the end of the run. That run also read all mel values before the first decode, and it ended at +118 MiB. With a pool for each clip, the tokens are the same on 200/200.

## Sizes

| File | v1 | Reference |
|---|---|---|
| `CohereNanoEncoder.mlpackage` | 352 MiB | 356 MiB |
| `CohereNanoDecoder.mlpackage` | 72 MiB | 72 MiB |
| Side files (embedding, scales, rope, mel filters, tokenizer) | 18 MiB | 18 MiB |
| Total | 443 MiB | 447 MiB |

The compiled `.mlmodelc` folders are the same size as the packages.

## Input lengths and why

The encoder has 4 enumerated input lengths: 5, 10, 20 and 35 s. The decoder has one fixed cross length, 438 encoder frames (35 s).

- A short clip in a long input does work for padding frames. The encoder time grows with the input length (7.0 ms at 5 s, 47.2 ms at 35 s).
- More enumerated lengths make the first load, which compiles for the Neural Engine, longer. On the M5: 1 length (reference) 13.9 s, 4 lengths (v1) 41.1 s, 6 lengths (5, 10, 15, 20, 25, 35 s) 105.5 s.
- On the 200 clips: 104 use the 5 s input, 60 the 10 s input, 32 the 20 s input, and 4 the 35 s input. Dictation clips are mostly short, so the short lengths save the most time.
- With one 35 s input, each of the 164 clips that use the 5 s or 10 s input would spend 37 to 40 ms more in the encoder (47.2 ms instead of 7.0 or 9.7 ms).
- The decoder cross length is fixed. A try with enumerated cross lengths (export v1-try2) made each step 5.5 ms instead of 3.1 ms, and the footprint grew by 300 MiB.
- 35 s is the window of the Mac engine. Longer audio is split into chunks, as on the Mac.

## Differences from the reference export

| Item | Reference export | Suniye v1 |
|---|---|---|
| Encoder input | one length, 35 s (`mel` [1, 3504, 128]) | 4 enumerated lengths: 504, 1000, 2000, 3504 mel frames (all multiples of 8) |
| Encoder outputs | `cross_k`, `cross_v`, `h_layer8`, `h_layer18` | `cross_k`, `cross_v` only |
| Decoder cross inputs | [4, 8, 438, 128] | the same, fixed. The caller copies the encoder frames and pads with zeros to 438 |
| Int8 embedding rows | | the same scales. 0.62% of values differ by one step, because v1 rounds against the float16 scale that the runtime multiplies by |
| Rope tables, mel filters, embedding scales, `tokenizer.json` | | byte-identical |
| `metadata.json` | | new keys: `encoderInputs` (`maxSeconds`, `tMel`, `tEnc` per length), `windowSeconds`, `cleanEnglishPrompt`, `eosTokenId`, `maxDecodeTokens` (256), front-end settings, `files` (size and SHA-256) |
| License file | `LICENSES.md` | `LICENSE-model.md` (Apache-2.0 notice, source revision, changes) |
| Encoder RoPE | | precomputed float16 table gathered by position, because float16 cannot hold the angles at late frames |
| Int8 quantization | | linear and convolution weights only |
| Padding | | masks after each subsampling convolution, before the depthwise convolution and on the attention keys, so a padded input gives the same frames as the unpadded clip |

Rules for the runtime that the export does not enforce:

- Call each Core ML `prediction` in an `autoreleasepool`. Without it, the output buffers stay until an IOSurface allocation fails. This happened on the Mac within 200 clips.
- Also put each whole decode (the encoder inputs, the encoder and all decoder steps) in an `autoreleasepool`. Without it, the footprint grows with each clip. On the Mac, a run that read one clip at a time with no pool for each clip ended at +93 MiB, against +41 MiB with the pool. In a keyboard, the same bench reached 72.5 of 77 MiB after 88 s.
- The decoder has 256 cache slots. With the 6-token prompt, a text holds at most 251 tokens with its end of text. The loop rule limit is 2 tokens for each 80 ms, so on clips longer than 10 s the Core ML limit is lower than the Mac limit. No clip in the check reached it. 37 of the 200 clips are longer than 10 s.
- The front end in the check is the transformers log-mel front end in float32 on the CPU. The iOS runtime has its own Swift front end. It must match, or the text changes.

## Export from a clean copy

A copy of only the committed files ran `uv sync --frozen` and `export.py` with no other setup. Exit 0, 141 s, peak memory 4.87 GB (`/usr/bin/time -l`; the log was deleted with the copy to free disk space).

- Weights (`weight.bin`) and all side files are byte-identical to v1.
- The model specs of both packages are equal to v1 (protobuf message comparison).
- `Manifest.json` and the bytes of `model.mlmodel` differ: Core ML writes a random ID for each item and does not keep one byte order. `metadata.json` lists the hashes of these files, so it differs too.
- Compare two exports by weights and model specs, not by the file hashes in `metadata.json`.

## Review

Codex Sol is not available. Two Claude subagent reviews ran on the scripts. The first review checked the wrappers on float32 PyTorch with random weights: the encoder matched transformers within 2.1e-6 and the decoder step within 3.6e-7. Those runs were in the reviewer's scratch folder and were not kept.

Fixed from the findings:

- The export also made the encoder rotary tables int8, with one scale for each table. Now only linear and convolution weights are int8. WER and texts did not change. The largest parity difference on the longest clip went from 0.232 to 0.204.
- `bench` reused an old compiled model after a new export. It now recompiles when the package hashes in `metadata.json` change.
- `eval.py encoder` included the front end in the encoder time. It now times only `predict`.
- There was no parity check. `eval.py parity` is new.
- `eval.py` mapped tokenizer pieces by sort order. It now places each piece at its ID.
- `export.py` did not check the checkpoint. It now stops if `model.safetensors` does not have the pinned SHA-256. It also refuses an output folder that is not empty.
- `resample_clips.swift` copied the app's resampler. It now builds with `AudioResampler.swift`. Its output is byte-identical on all 200 clips.

## Not tested

- The iPhone 17, also inside its keyboard.
- Why the afternoon iPhone decodes were slower than the morning decodes.
- A way to keep one Neural Engine compile for both the app and the keyboard.
- The iOS Swift front end against the transformers front end.
- Clips longer than 26 s, and audio other than read English speech.
