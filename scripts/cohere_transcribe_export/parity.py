"""Transcribe a list of clips with the reference model (transformers) or with
the exported ONNX files, and write the transcripts as JSON for
evals/asr-compare/score.py.

    uv run parity.py reference --model-dir <checkpoint> --clips clips.json --no-dither --output ref.json
    uv run parity.py onnx --model-dir <checkpoint> --onnx-dir <folder> --clips clips.json --output onnx.json

clips.json is a list of {"id", "path", "language"} with 16 kHz mono audio of at
most 35 s, so neither side cuts a clip into chunks. Both sides decode greedily
with the same prompt and stop at end of text or when prompt and output fill
the 512 cache slots. The ONNX graphs have no dither, so compare them with a
reference run with --no-dither.
"""

import argparse
import json
import time
from pathlib import Path

import numpy as np
import onnxruntime
import soundfile
import torch
from transformers import AutoProcessor, AutoTokenizer, CohereAsrV2ForConditionalGeneration

SAMPLE_RATE = 16_000
MAX_CLIP_SECONDS = 35
THREADS = 4


def load_clip(path):
    audio, rate = soundfile.read(path, dtype="float32", always_2d=True)
    if rate != SAMPLE_RATE:
        raise ValueError(f"{path}: {rate} Hz, expected {SAMPLE_RATE}")
    audio = audio.mean(axis=1)
    if len(audio) > MAX_CLIP_SECONDS * SAMPLE_RATE:
        raise ValueError(f"{path}: longer than {MAX_CLIP_SECONDS} s")
    return audio


class ReferenceTranscriber:
    def __init__(self, model_dir, dither):
        torch.set_num_threads(THREADS)
        self.processor = AutoProcessor.from_pretrained(model_dir)
        if not dither:
            self.processor.feature_extractor.dither = 0.0
        self.model = CohereAsrV2ForConditionalGeneration.from_pretrained(model_dir, dtype=torch.float32).eval()

    def __call__(self, audio, language, mode):
        inputs = self.processor.apply_transcription_request(audio, language=language, transcript_mode=mode)
        with torch.no_grad():
            outputs = self.model.generate(**inputs)
        return self.processor.decode(outputs, skip_special_tokens=True, audio_chunk_index=inputs["audio_chunk_index"])[0]


class OnnxTranscriber:
    def __init__(self, model_dir, onnx_dir):
        options = onnxruntime.SessionOptions()
        options.intra_op_num_threads = THREADS
        self.encoder = onnxruntime.InferenceSession(str(self._graph(onnx_dir, "encoder")), options)
        self.decoder = onnxruntime.InferenceSession(str(self._graph(onnx_dir, "decoder")), options)
        cache = next(i for i in self.decoder.get_inputs() if i.name == "in_n_layer_self_k_cache")
        self.cache_shape = cache.shape
        self.tokenizer = AutoTokenizer.from_pretrained(model_dir)
        self.end_of_text = self.tokenizer.convert_tokens_to_ids("<|endoftext|>")

    @staticmethod
    def _graph(folder, name):
        matches = sorted(Path(folder).glob(f"{name}*.onnx"))
        if len(matches) != 1:
            raise ValueError(f"expected one {name}*.onnx in {folder}, found {matches}")
        return matches[0]

    def prompt(self, language, mode):
        pieces = ["▁", "<|startofcontext|>", "<|startoftranscript|>", "<|pnc|>", f"<|{mode}|>", f"<|{language or 'unklang'}|>"]
        return self.tokenizer.convert_tokens_to_ids(pieces)

    def __call__(self, audio, language, mode):
        cross_k, cross_v = self.encoder.run(None, {"audio": audio[None, :]})
        self_k = np.zeros(self.cache_shape, dtype=np.float32)
        self_v = np.zeros(self.cache_shape, dtype=np.float32)
        step = self.prompt(language, mode)
        budget = self.cache_shape[3] - len(step)
        offset, generated = 0, []
        while len(generated) < budget:
            logits, self_k, self_v = self.decoder.run(
                None,
                {
                    "tokens": np.array([step], dtype=np.int64),
                    "in_n_layer_self_k_cache": self_k,
                    "in_n_layer_self_v_cache": self_v,
                    "n_layer_cross_k": cross_k,
                    "n_layer_cross_v": cross_v,
                    "offset": np.array(offset, dtype=np.int64),
                },
            )
            token = int(np.argmax(np.asarray(logits)[0, -1]))
            if token == self.end_of_text:
                break
            generated.append(token)
            offset += len(step)
            step = [token]
        return self.tokenizer.decode(generated, skip_special_tokens=True).strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("side", choices=["reference", "onnx"])
    parser.add_argument("--model-dir", type=Path, required=True)
    parser.add_argument("--onnx-dir", type=Path)
    parser.add_argument("--clips", type=Path, required=True)
    parser.add_argument("--mode", choices=["clean", "verbatim"], default="clean")
    parser.add_argument("--no-dither", action="store_true", help="reference only: turn off the 1e-5 dither")
    parser.add_argument("--output", type=Path, required=True)
    arguments = parser.parse_args()

    if arguments.side == "reference":
        transcribe = ReferenceTranscriber(arguments.model_dir, dither=not arguments.no_dither)
    else:
        if arguments.onnx_dir is None:
            parser.error("onnx needs --onnx-dir")
        transcribe = OnnxTranscriber(arguments.model_dir, arguments.onnx_dir)

    clips = json.loads(arguments.clips.read_text())
    results = {}
    for index, clip in enumerate(clips, start=1):
        started = time.perf_counter()
        text = transcribe(load_clip(clip["path"]), clip.get("language"), arguments.mode)
        results[clip["id"]] = {"text": text, "ms": round((time.perf_counter() - started) * 1000)}
        print(f"{index}/{len(clips)} {clip['id']} {results[clip['id']]['ms']} ms: {text[:80]}", flush=True)

    arguments.output.parent.mkdir(parents=True, exist_ok=True)
    arguments.output.write_text(
        json.dumps(
            {"side": arguments.side, "mode": arguments.mode, "dither": not arguments.no_dither, "clips": results},
            ensure_ascii=False,
            indent=1,
        )
        + "\n"
    )


if __name__ == "__main__":
    main()
