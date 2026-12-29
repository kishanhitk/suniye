# Cohere Transcribe 2 Nano Core ML export

Converts `CohereLabs/cohere-transcribe-2.0-nano` to the int8 Core ML packages and side files that Suniye's iOS engine runs on the Neural Engine.

## Pinned inputs

| Model | Hugging Face commit | `model.safetensors` SHA-256 |
|---|---|---|
| Cohere Transcribe 2 Nano | `5c711e69110b7a9759876fe2e1ad4d831ab7bdc8` | `4b59b6cec716eb988ac7e2e519293d42c5ddd6c615f58914849508f6d2bedc14` |

- Reference code: `transformers` at commit `581cb557` (`cohere_asr_v2`).
- Tools: torch 2.15.0, coremltools 9.0, numpy 2.3.5. `uv.lock` pins the rest.
- numpy 2.5 and later breaks coremltools 9.0: its `int` op converter calls `int()` on a one-element array.

## Steps

```bash
cd scripts/cohere_coreml_export
uv sync --frozen
uv run --frozen hf download CohereLabs/cohere-transcribe-2.0-nano --revision 5c711e69110b7a9759876fe2e1ad4d831ab7bdc8 --local-dir <checkpoint>
shasum -a 256 <checkpoint>/model.safetensors
uv run --frozen python export.py --model-dir <checkpoint> --output-dir <export>
```

- `<export>` must be empty or missing. It then holds the two `.mlpackage` folders, the side files, `LICENSE-model.md` and `metadata.json` (size and SHA-256 of each file).
- `--encoder-seconds 5,10,20,35` sets the encoder input lengths. The last one is the window.

## Mac check

```bash
swiftc -O -parse-as-library resample_clips.swift ../../Suniye/SpeechModels/Engines/AudioResampler.swift -o resample_clips
./resample_clips <clips16k> <clip.wav>...
uv run --frozen python eval.py clips --model-dir <export> --output run.json <clips16k>/*.f32
uv run ../../evals/asr-compare/score.py wer --references references.json run.json
uv run ../../evals/asr-compare/score.py agree <mac run.json> run.json
uv run --frozen python eval.py parity --model-dir <export> --checkpoint <checkpoint> <clips16k>/<clip>.f32...

uv run --frozen python eval.py mels --model-dir <export> --output-dir <mels> <clips16k>/*.f32
swiftc -O bench/main.swift bench/BenchCore.swift -o coreml-bench
./coreml-bench <export> <compiled> <mels> <clips16k> bench.json

uv run --frozen python eval.py encoder --model-dir <export>
uv run --frozen python eval.py plan --model-dir <export>
```

- `resample_clips.swift` builds with the app's `AudioResampler.swift`, so the check decodes the same samples as the Mac engines.
- `eval.py clips` decodes one chunk with the clean English prompt and loop rule v2: greedy, then 4 beams, then halves. Greedy search is the same as in the Mac engines. Beam search is a port of `CohereBeamSearch` (the ONNX engine). The cohere-metal engine has its own beam search.
  - The decoder has 256 cache slots, so a text holds at most 251 tokens with its end of text. The rule limit is 2 tokens for each 80 ms. On a clip longer than 10 s, a text that needs more than 251 tokens fails here and can pass on the Mac.
- `eval.py parity` compares the encoder output with transformers' float32 encoder on the unpadded clip, for each input length that holds the clip, and checks that the whole output is finite.
- `bench` times the models as an app runs them: compiled `.mlmodelc`, `cpuAndNeuralEngine`, input arrays made once, the cache written in place, greedy search. It leaves out the log-mel front end. Its first run compiles the packages and fills the Neural Engine cache. `bench/BenchCore.swift` has no command-line code, so an iOS app can run the same code.
- `eval.py encoder` times each encoder input length. `eval.py plan` gives the share of operations on the Neural Engine.

## iPhone check

```bash
cd phone
export BENCH_TEAM=<Apple development team ID>
xcodegen generate
xcodebuild -project CoreMLBench.xcodeproj -scheme CoreMLBench -configuration Release -destination generic/platform=iOS -derivedDataPath build -allowProvisioningUpdates build-for-testing
xcrun devicectl device install app --device <udid> build/Build/Products/Release-iphoneos/CoreMLBench.app
# the first launch creates the app group folder, then shows "No model"
xcrun devicectl device process launch --device <udid> dev.suniye.coremlbench setup
xcrun devicectl device copy to --device <udid> --domain-type appGroupDataContainer --domain-identifier group.dev.suniye.coremlbench --source <export> --destination Documents/model
# then the same for <mels> -> Documents/mels and <clips16k> -> Documents/clips16k
xcrun devicectl device process launch --device <udid> --terminate-existing dev.suniye.coremlbench run1
xcrun devicectl device copy from --device <udid> --domain-type appGroupDataContainer --domain-identifier group.dev.suniye.coremlbench --source Documents/run1.json --destination run1.json
```

Keyboard run, after an app run (`run1` above), so that the app has compiled the model first. It needs UI Automation on the phone.

```bash
xctestrun=$(ls build/Build/Products/CoreMLBench_CoreMLBench_iphoneos*.xctestrun)
xcodebuild test-without-building -xctestrun "$xctestrun" -destination id=<udid> -only-testing:BenchUITests/EnableKeyboardTests
TEST_RUNNER_BENCH_TAG=kb1 TEST_RUNNER_BENCH_HOLD_SECONDS=600 xcodebuild test-without-building -xctestrun "$xctestrun" -destination id=<udid> -only-testing:BenchUITests/SwitchKeyboardTests
for f in kb1.start.json kb1.stages.txt kb1.trace.txt kb1.txt kb1.json; do
  xcrun devicectl device copy from --device <udid> --domain-type appGroupDataContainer --domain-identifier group.dev.suniye.coremlbench --source Documents/$f --destination $f
done
```

If jetsam stops the keyboard, only `kb1.start.json`, `kb1.stages.txt` and `kb1.trace.txt` exist. The stop reason is in the `JetsamEvent-*.ips` logs (`--domain-type systemCrashLogs`).

- The app and Bench Keyboard read and write `Documents` in the app group `group.dev.suniye.coremlbench`. `devicectl` copies files only into subfolders of an app group container.
- The app runs `bench/BenchCore.swift` once per launch. The first launch argument names the output: `<tag>.json`, and `<tag>.txt` with the summary line, written last. `<tag>.start.json` is written first. Files of an earlier run with the same tag are removed first.
- `<tag>.stages.txt` has one line per stage (compiled, loaded, first decode) with the footprint, the peak and the available memory in MiB.
- The JSON adds `process`, `availableMemoryAtStartBytes` (`os_proc_available_memory`), `footprintAtStartBytes`, `machine` and `system`.
- `<tag> keyboard` writes `keyboard-tag` and shows a text field. Bench Keyboard runs the bench once when it appears and finds `keyboard-tag`. It also writes `<tag>.trace.txt`: seconds, footprint MiB and available MiB every 0.5 s.
- `EnableKeyboardTests` adds Bench Keyboard in Settings and turns on Full Access, which the app group folder needs.
- `SwitchKeyboardTests` launches the app in keyboard mode and selects Bench Keyboard with the globe key. iOS does not use the keyboard that the text field asks for. The test holds the screen for `BENCH_HOLD_SECONDS`, because the app goes to the background when the test ends.
- Uninstall `dev.suniye.coremlbench` and `dev.suniye.coremlbench.uitests.xctrunner` after the runs.

## Model contract

`CohereNanoEncoder.mlpackage`, enumerated shapes, one per encoder input length (`metadata.json` `encoderInputs`, `T` = `tMel`):

| Input | Shape | Value |
|---|---|---|
| `mel` | [1, T, 128] float16 | normalized log-mel frames, zero after the clip's frames |
| `sub_mask1` | [1, 1, T/2, 1] float16 | 1 for the frames after the first subsampling step that hold audio |
| `sub_mask2` | [1, 1, T/4, 1] float16 | the same after the second step |
| `sub_mask3` | [1, 1, T/8, 1] float16 | the same after the third step |
| `enc_mask` | [1, T/8] float16 | the same as `sub_mask3` |

Outputs `cross_k`, `cross_v` [4, 8, T/8, 128] float16.

`CohereNanoDecoder.mlpackage`, one token per call:

| Input | Shape | Value |
|---|---|---|
| `token_embed` | [1, 1, 1024] float16 | the token's row of `embed_tokens`, times its scale |
| `rope_cos`, `rope_sin` | [1, 1, 1, 128] float16 | the token's slot row of `dec_rope_*` |
| `self_k_cache`, `self_v_cache` | [4, 4, 256, 128] float16 | keys and values of the earlier tokens, one slot each |
| `self_attn_bias` | [1, 1, 1, 257] float16 | 0 for the earlier slots and the last entry, -1e4 for the rest |
| `cross_k`, `cross_v` | [4, 8, 438, 128] float16 | the encoder output, zero padded to 438 frames |
| `cross_attn_bias` | [1, 1, 1, 438] float16 | 0 for frames that hold audio, -1e4 for the rest |

Outputs `logits` [1, 16384] and `new_self_k`, `new_self_v` [4, 4, 1, 128] float16. The caller writes them at the token's slot.

- The decoder's cross length is fixed. Enumerated cross lengths made each step slower and the footprint larger.
- Each `prediction` call returns autoreleased output buffers. Call it inside `autoreleasepool`, or the output buffers pile up until an IOSurface allocation fails (seen on the Mac within the first 200 clips).
- Frames that hold audio: `f0` = samples / 160 (rounded down), then `f(n+1)` = (`f(n)` - 1) / 2 + 1 three times.
- Side files: `embed_tokens_16384x1024_i8.bin` (int8 rows) with `embed_scales_16384_f16.bin` (one scale per row), `dec_rope_cos_256x128_f16.bin`, `dec_rope_sin_256x128_f16.bin`, `mel_filters_128x257_f32.bin`, `tokenizer.json`.
- `metadata.json` adds `cleanEnglishPrompt` (the 6 prompt token IDs), `eosTokenId`, `maxDecodeTokens` (256 cache slots) and the front-end settings.

## What the conversion changes

- Each RMSNorm divides by the largest magnitude first and has a floor on the mean square. float16 then holds the squares, and a padded all-zero frame gives zeros, not NaN.
- The encoder masks padded frames after each subsampling convolution, before each depthwise convolution and in each attention, as `transformers` does for a padded batch. A padded input gives the frames of the unpadded clip.
- The encoder rotary embedding is a table of the window's frames, because float16 cannot hold the rotation angles of the later frames.
- Linear and convolution weights are int8, linear symmetric, per output channel (`coremltools.optimize`). Other constants, such as the encoder rotary tables, and all activations are float16.
- The token embedding is outside the decoder, as int8 rows with float16 scales. The output projection inside the decoder has its own int8 copy.
- The log-mel front end is not in the packages. The app computes it in float32.
