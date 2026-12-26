# Cohere Transcribe 2 ONNX export

Converts `CohereLabs/cohere-transcribe-2.0` and `CohereLabs/cohere-transcribe-2.0-nano` to the int8 ONNX files that Suniye downloads from the releases of `kishanhitk/suniye-models`.

## Pinned inputs

| Model | Hugging Face commit | `model.safetensors` SHA-256 |
|---|---|---|
| Cohere Transcribe 2 | `48365bd792a8542f8a833ee468c261106a9dc80d` | `fa297096a0ca09110b7d21c89a8987ed5e8bfbd377809221dd45f0da11319e30` |
| Cohere Transcribe 2 Nano | `5c711e69110b7a9759876fe2e1ad4d831ab7bdc8` | `4b59b6cec716eb988ac7e2e519293d42c5ddd6c615f58914849508f6d2bedc14` |

- Reference code: `transformers` at commit `581cb557` (`cohere_asr_v2`).
- Tools: torch 2.15.0, onnx 1.23.2, onnxruntime 1.28.0. `uv.lock` pins the rest.

## Steps

```bash
cd scripts/cohere_transcribe_export
uv sync --frozen
uv run --frozen hf download CohereLabs/cohere-transcribe-2.0 --revision 48365bd792a8542f8a833ee468c261106a9dc80d --local-dir <checkpoint>
shasum -a 256 <checkpoint>/model.safetensors
uv run --frozen python export.py --model-dir <checkpoint> --output-dir <fp32>
uv run --frozen python quantize.py --input-dir <fp32> --output-dir <int8>
```

`<int8>` then holds the release files, `manifest.json` (size and SHA-256 of each file) and `SHA256SUMS`. The export needs about 12 GB of memory for 2.0.

## Parity check

```bash
uv run --frozen python parity.py reference --model-dir <checkpoint> --clips clips.json --no-dither --output ref.json
uv run --frozen python parity.py onnx --model-dir <checkpoint> --onnx-dir <int8> --clips clips.json --output onnx.json
uv run ../../evals/asr-compare/score.py agree ref.json onnx.json
```

- `clips.json` is a list of `{"id", "path", "language"}`: 16 kHz mono, at most 35 s.
- The reference model dithers its input. The ONNX front end does not, so compare with `--no-dither`.
- `../../evals/asr-compare/prepare_public_sets.py` makes the LibriSpeech clips.

## Parity results

Measured on 2026-12-08 with the clean prompt. FLEURS is the 28 clips in 14 languages of the model repository's `tests/samples.json`. LibriSpeech is 200 clips of test-clean (3,648 words).

| Check | Cohere Transcribe 2 | Cohere Transcribe 2 Nano |
|---|---|---|
| Reference with no dither against `nemo_transcript` in `tests/samples.json`, FLEURS, clean and verbatim | 28/28, 28/28 | 28/28, 28/28 |
| FP32 ONNX against the reference, FLEURS, clean and verbatim | 28/28, 28/28 | 28/28, 28/28 |
| FP32 ONNX against the reference, LibriSpeech | 200/200 | 200/200 |
| int8 against the reference, LibriSpeech: same text | 190/200 | 183/200 |
| LibriSpeech word error rate: reference, int8 | 1.40%, 1.40% | 1.97%, 2.00% |
| FLEURS character error rate: reference, int8 | 7.80%, 4.67% | 8.39%, 8.65% |

- On one FLEURS clip (`pt_br-1829`) the 2.0 reference writes a sentence twice and int8 does not. Without that clip, the character error rate is 4.73% for the reference and 4.83% for int8.
- The verbatim prompt has 4 fewer word errors on LibriSpeech for 2.0 (1.29%) and 3 fewer for Nano (1.92%). For each model, 3 of them are the fillers "you know" and "ah", which the clean prompt leaves out on purpose.

## Graphs

- `encoder.int8.onnx`
  - Input `audio` [1, samples]: float32, 16 kHz mono, at most 35 s.
  - Outputs `n_layer_cross_k` and `n_layer_cross_v` [layers, 1, 8, frames, 128]: the cross-attention keys and values of each decoder layer.
  - The weights are in `encoder.int8.onnx.data<N>`, each file below 1.9 GB.
- `decoder.int8.onnx`
  - Inputs: `tokens` [1, n] int64, `in_n_layer_self_k_cache` and `in_n_layer_self_v_cache` [layers, 1, 4, 512, 128], the cross keys and values, and `offset` (int64 scalar, the cache slot of the first token).
  - Outputs: `logits` [1, n, 16384] and both caches.
- `tokens.txt`: one `piece id` line per token of `tokenizer.json`.

## What the conversion changes

- The audio front end is in the encoder graph: pre-emphasis, STFT as a convolution, mel filter bank, log and normalization per mel band. It has no dither.
- `nn.Linear` and kernel-1 `Conv1d` weights are stored as [in, out] MatMul weights.
- The decoder self-attention cache has 512 slots, the reference's `max_length`. The encoder graph computes the cross-attention keys and values.
- MatMul weights and the token embedding are int8 (dynamic quantization). The front end, the other convolutions, the norms and the attention products stay float32.
