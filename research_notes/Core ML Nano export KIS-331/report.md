# Core ML Nano export (KIS-331)

Date: 2026-12-12. Machine: MacBook with M5, macOS 27.2. Branch `kis-331-ios-export-our-own-core-ml-cohere-nano-model-with`.

## Result

- Suniye's own Core ML export of Cohere Transcribe 2 Nano gives the same text as the Mac Nano engine on 199 of 200 LibriSpeech clips. WER is the same: 2.00%.
- On the Mac Neural Engine, a clip decodes in 86 to 87 ms (median) and 191 to 194 ms (p95). The reference export takes 103 to 105 ms and 185 to 189 ms.
- Peak memory is 124 MiB above the process before load. The reference export uses 239 MiB.
- The first load compiles for the Neural Engine: 41 s on a free Mac, 90 s with a load average of 93. Later loads take 125 to 134 ms.
- On the iPhone 13 mini (4 GB), the decode gives the same tokens as the Mac on all 200 clips. Median decode is 131 to 136 ms and p95 is 303 to 328 ms. The peak footprint of the whole process is 107 to 124 MiB (101 to 117 MiB above the process before load).
- The first load on the iPhone 13 mini takes 59.3 s. Later loads take 215 to 229 ms.
- A keyboard extension on the iPhone 13 mini cannot run this model. Its memory limit is about 77 MiB in total, and Jetsam stopped it in both runs, 76 s after its start in the traced run. The keyboard also did not get the fast load that the app gets after its compile: it waited about 54 s, which matches a full Neural Engine compile.
- Decision (manager, 2026-12-12): keep this export. 4 GB iPhones decode in the app process. The keyboard runs Nano only when the measured available memory allows it.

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

`phone/` builds an app (`dev.suniye.coremlbench`) that runs `bench/BenchCore.swift`, the same code as the Mac bench. The model, the mel files and the clips go into a Documents folder with `devicectl device copy to`. Each launch runs once and writes `<tag>.json`. Runs 1 to 3 used the app's own Documents folder. The keyboard runs below used the app group folder, which the app shares with the keyboard.

- Phone: iPhone14,4 (iPhone 13 mini, 4 GB), iOS 27.0.1, on power. The app has no increased-memory-limit entitlement.
- Before each run, a screenshot showed the home screen or the harness only. Screenshots and JSON: `/Users/kishan/dev/.ios-research/kis-331/phone/`.

| | Run 1 | Run 2 | Run 3 |
|---|---|---|---|
| Load | 59.3 s (Neural Engine compile) | 229 ms | 215 ms |
| First decode | 370 ms | 157 ms | 176 ms |
| Median decode | 136.3 ms | 132.4 ms | 131.2 ms |
| p95 decode | 328.0 ms | 302.9 ms | 303.9 ms |
| Decode time per decoder step, encoder included | 5.05 ms | 4.87 ms | 4.89 ms |
| Peak footprint, whole process | 124 MiB | 107 MiB | 111 MiB |
| Same tokens as the Mac Core ML run | 200/200 | 200/200 | 200/200 |

- `MLModel.compileModel` took 0.46 s (encoder) and 0.09 s (decoder). The 59.3 s does not include them. All of it is the first `MLModel` load, which compiles for the Neural Engine.
- `os_proc_available_memory` at the start was 2092 MiB, so the app process used about 6% of its limit.
- The decode is 1.5 to 1.6 times slower than on the M5 (86 ms median in the same bench).
- The harness was uninstalled after the runs.

## Keyboard extension on the iPhone 13 mini

The harness also has a keyboard, Bench Keyboard (`dev.suniye.coremlbench.keyboard`). It runs the same bench code in the keyboard process, on the files in the app group folder. The app and the keyboard therefore load the same `.mlmodelc` files from the same path. UI tests in `phone/UITests` add the keyboard and turn on Full Access in Settings, and select it with the globe key. The keyboard writes its footprint and `os_proc_available_memory` every 0.5 s to `<tag>.trace.txt`.

Steps:
1. Clean install of the harness. The app run compiled the model: load 65.4 s, median decode 138.1 ms, peak 117 MiB above the process before load.
2. Then the keyboard opened in the harness text field and loaded the same model.

| Time after the keyboard start | Footprint | Available | Reading (inferred) |
|---|---|---|---|
| 0 s | 7.9 MiB | 69.1 MiB | start |
| 17 s to 70 s | 44.2 MiB | 32.8 MiB | flat: the load waits |
| 70.5 s | 16.3 MiB | 60.7 MiB | the wait ends |
| 75.5 s | 40.4 MiB | 36.6 MiB | the load continues |
| 76 s | 76.0 MiB | 1.0 MiB | last line before Jetsam |

- Memory limit: footprint plus available memory is 77 MiB in the keyboard. Two runs started with 69.0 and 69.1 MiB available.
- Jetsam stopped the keyboard in two runs with the reason `per-process-limit`, at 77.3 MiB and 78.6 MiB. These are Jetsam `rpages` counts, a different count from the trace footprint. Both stops are in `logs/JetsamEvent-130728.ips`. `logs/JetsamEvent-130457.ips` shows the first of these keyboard processes during its run, still alive at a 48 MiB peak.
- Compile reuse: no, in the one traced run (kb3). The app had compiled the model just before. A load that can use a compile takes about 0.2 s in the app. In the keyboard, the load waited about 54 s at a flat footprint, and the time to the stop was 76 s. The app's own first load, with a full Neural Engine compile, took 65.4 s. The keyboard writes no stage marker, so "compile" is an inference from these times. The likely cause: the compile cache belongs to each process container, and the app and its keyboard have different containers.
- The model adds 101 to 117 MiB at its peak in the app, so it cannot fit in 77 MiB. In kb3, the footprint reached the limit 76 s after the start. Without a stage marker, the trace does not show whether this was the load or the first decode.
- The keyboard limit on the 8 GB iPhone 17 is about 177 MB (the unit is as the manager gave it). It was not measured in this work.
- After the runs, review fixes changed the harness: the app shows the text field only after it writes `keyboard-tag`, it no longer writes a list of keyboards, and the keyboard stops its trace when the bench ends. The changed harness builds, but it was not run on the phone again.
- One earlier keyboard run (kb1) did not finish: the UI test closed the app at its end, so the keyboard went to the background during the load. It is not in the table.
- Traces, Jetsam logs and screenshots: `/Users/kishan/dev/.ios-research/kis-331/phone/`. The harness, its keyboard and the UI test runner were uninstalled after the runs.

## Memory

Process footprint, as Activity Monitor counts it, compared with the footprint before load:

| | After load | Peak during 200 clips |
|---|---|---|
| v1 | +9 MiB | +124 MiB |
| Reference export | +6 to 7 MiB | +239 MiB |

- These are Mac numbers. The iPhone section has the iPhone 13 mini numbers for an app process.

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
- A keyboard that compiles the model itself, with no app run before it, on a phone with a higher keyboard limit.
- The iOS Swift front end against the transformers front end.
- Clips longer than 26 s, and audio other than read English speech.
