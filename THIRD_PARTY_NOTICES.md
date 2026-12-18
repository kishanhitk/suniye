# Third-Party Notices

Suniye depends on third-party software and model artifacts.

## Runtime dependencies
- sherpa-onnx v1.13.8
  - Source: https://github.com/k2-fsa/sherpa-onnx
  - Pinned by: `scripts/setup_sherpa.sh`
  - Used for: speech recognition C API runtime
  - Local files: `Suniye/Frameworks/libsherpa-onnx-c-api.dylib`, `Suniye/c-api.h`, `Suniye/SherpaOnnx.swift` (from `swift-api-examples`, unmodified)
- ONNX Runtime 1.28.2 (arm64 build from https://github.com/csukuangfj/onnxruntime-libs, the build sherpa-onnx v1.13.8 pins)
  - Source: https://github.com/microsoft/onnxruntime
  - Used for: model inference runtime; its C API is also called directly by the Cohere Transcribe engine
  - Local files: `Suniye/Frameworks/libonnxruntime.dylib`, `Suniye/onnxruntime_c_api.h`, `Suniye/onnxruntime_ep_c_api.h`, `Suniye/onnxruntime_error_code.h` (headers unmodified from the same build)
- llama.cpp
  - Source: https://github.com/ggml-org/llama.cpp
  - Pinned by: `scripts/setup_llama_cpp.sh`
  - Used for: the `llama-server` runtime for Local Gemma and Qwen3-ASR
  - Local file: `Suniye/LocalLLM/llama-server`, embedded as `Contents/Helpers/llama-server`

- MarkdownEngine 0.15.0 (Apache-2.0), from a fork
  - Upstream: https://github.com/nodes-app/swift-markdown-engine, tag `0.15.0`
  - Fork: https://github.com/kishanhitk/swift-markdown-engine, branch `fix/release-view-observers`
  - Change: one commit on `0.15.0`. `dismantleNSView` removes the two clip-view observers that `makeNSView` adds, so a closed editor is released. The two changed files carry a change notice.
  - Pinned by: `project.yml` (revision `c80c69c58c313a39d1a9273878032c0cbf43ad0c`, the `MarkdownEngine` product only)
  - Used for: the Markdown editor of a meeting summary
  - SwiftMath (MIT, https://github.com/mgriebling/SwiftMath) resolves in `Package.resolved` as a dependency of the engine's opt-in `MarkdownEngineLatex` product. The app does not build or link it.
- cohere-metal (MIT, Copyright (c) 2026 Bradley Farquharson), from a fork
  - Upstream: https://github.com/BradleyFarquharson/cohere-metal
  - Fork: https://github.com/kishanhitk/cohere-metal, branch `suniye`
  - Change: ten commits on upstream `03ee5b8`. The beam search runs on an 8-bit output layer, takes a token cap and a cancel check, can build its state before the first search, prefers a text that reached the end token, and reports its token count and whether it reached the end token. A caller can also run the decoder one token at a time and choose each token. The package also links in apps that support macOS 14 (the engine itself still needs macOS 26), and keeps its shader sources in a folder, so that Xcode copies them and does not compile them.
  - Pinned by: `project.yml` (revision `f41858efa098729d34de2e1da2f24afa87863dba`, the `CohereMetal` product only)
  - Used for: the Cohere Transcribe engine on the GPU, on Macs with an M3 or later and macOS 26 or later
- Sparkle 2.9.2 (MIT)
  - Source: https://github.com/sparkle-project/Sparkle
  - Pinned by: `project.yml` (exact version)
  - Used for: app updates; embedded as `Contents/Frameworks/Sparkle.framework`
  - Includes code under its own licenses: bsdiff (BSD-2-Clause), sais-lite (MIT), ed25519 (zlib) and `SUSignatureVerifier.m` (BSD-2-Clause). See Sparkle's `LICENSE`.

## Model artifacts
- Model: `sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8`
- Download source: sherpa-onnx releases
  - https://github.com/k2-fsa/sherpa-onnx/releases/tag/asr-models
- Installed by: `scripts/setup_model.sh` and in-app downloader
- Model: `cohere-transcribe-2.0-onnx-int8` (Cohere Transcribe 2, Apache-2.0) and `cohere-transcribe-2.0-nano-onnx-int8` (Cohere Transcribe 2 Nano, Apache-2.0)
- Download source: GitHub releases of kishanhitk/suniye-models, Suniye's int8 ONNX conversion of `CohereLabs/cohere-transcribe-2.0` (commit `48365bd7`) and `CohereLabs/cohere-transcribe-2.0-nano` (commit `5c711e69`)
  - https://github.com/kishanhitk/suniye-models/releases/tag/cohere-transcribe-2.0-int8-48365bd7-r1
  - https://github.com/kishanhitk/suniye-models/releases/tag/cohere-transcribe-2.0-nano-int8-5c711e69-r1
  - Converted by: `scripts/cohere_transcribe_export`. Each release holds the Apache-2.0 LICENSE and a NOTICE that lists the changes.
- Model: `cohere-transcribe-2.0-metal-q8` and `cohere-transcribe-2.0-nano-metal-q8` (the same checkpoints, Apache-2.0), used in place of the ONNX files where the GPU engine runs
- Download source: https://models.suniye.app (Cloudflare R2, objects locked against change and deletion)
  - https://models.suniye.app/cohere-transcribe-2.0-metal-q8-48365bd7-r1/
  - https://models.suniye.app/cohere-transcribe-2.0-nano-metal-q8-5c711e69-r1/
  - Converted by: `tools/export.py` of the cohere-metal fork at the pinned revision, with 8-bit encoder and decoder weights. Each release holds the Apache-2.0 LICENSE, a NOTICE that lists the changes, and SHA256SUMS.
- Installed by: in-app downloader (opt-in)
- Expected SHA-256: see `ASRModelCatalog.swift` (`suniyeModelsFile`), one per file
- Model: `qwen3-asr-1.7b-q8_0-gguf` (Qwen3-ASR 1.7B, Apache-2.0)
- Download source: Hugging Face, ggml-org's Q8_0 GGUF conversion of `Qwen/Qwen3-ASR-1.7B`
  - https://huggingface.co/ggml-org/Qwen3-ASR-1.7B-GGUF (pinned to commit `36a67868`)
- Installed by: in-app downloader (opt-in)
- Expected SHA-256: see `ASRModelCatalog.swift` (`qwen3ASRFile`), one per file
- Model: Silero VAD v5 (`silero_vad_v5.onnx`, MIT, Copyright (c) 2020-present Silero Team)
  - Source: https://github.com/snakers4/silero-vad, as published by sherpa-onnx at https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad_v5.onnx
  - Bundled as `Suniye/Resources/silero_vad_v5.onnx`; gates Qwen3-ASR so silence never reaches it
  - Expected SHA-256: `6b99cbfd39246b6706f98ec13c7c50c6b299181f2474fa05cbc8046acc274396`
- Model: `gemma-4-e2b-Q4_K_M.gguf`
- Download source: Hugging Face
  - https://huggingface.co/dahus/gemma-4-e2b-it-Q4_K_M-GGUF
- Installed by: in-app Local Gemma downloader
- Expected SHA-256: `d075ddeea9b056b6488af98e4c3776604c7c3196f1e55155c88a085027ab6d31`

## iOS data
- Unicode emoji data 16.0 (Unicode License v3, Copyright (c) 1991-2024 Unicode, Inc.)
  - Source: https://unicode.org/Public/emoji/16.0/emoji-test.txt
  - Generated by: `scripts/build_ios_emoji.py`, which checks the pinned SHA-256 of the source
  - Bundled as `iOS/Keyboard/Resources/emoji.txt`: the fully-qualified emoji without skin-tone variants, by category
  - Used for: the emoji panel of the Suniye keyboard
- Unicode CLDR 49 English emoji annotations (Unicode License v3, Copyright (c) 2015-2024 Unicode, Inc.)
  - Sources: https://raw.githubusercontent.com/unicode-org/cldr-json/49.0.0/cldr-json/cldr-annotations-full/annotations/en/annotations.json and https://raw.githubusercontent.com/unicode-org/cldr-json/49.0.0/cldr-json/cldr-annotations-derived-full/annotationsDerived/en/annotations.json
  - Generated by: `scripts/build_ios_emoji.py`, which checks the pinned SHA-256 of each source
  - Bundled as `iOS/Keyboard/Resources/emoji-search.txt`: each emoji's English name and keywords, with the Unicode emoji version from `emoji-test.txt`
  - Used for: the emoji search of the Suniye keyboard

## Maintainer action required
Before every public release, verify license and redistribution terms of:
- sherpa-onnx binaries
- onnxruntime binaries
- llama.cpp helper binary
- model files

If redistribution terms are incompatible, do not ship bundled binaries. Switch to runtime download/setup only.
