"""Decode clips with the Core ML export on this Mac's Neural Engine, as Suniye's
iOS engine does, and write the texts and timings as JSON for
evals/asr-compare/score.py.

    python eval.py clips --model-dir <export> --output run.json <clip.f32> [...]
    python eval.py parity --model-dir <export> --checkpoint <checkpoint> <clip.f32> [...]
    python eval.py mels --model-dir <export> --output-dir <folder> <clip.f32> [...]
    python eval.py encoder --model-dir <export> --output encoder.json
    python eval.py plan --model-dir <export>

A clip is raw float32 mono at 16 kHz (resample_clips.swift writes them), no
longer than the export's window. The log-mel front end is the reference's
(transformers CohereAsrFeatureExtractor without dither), in float32 on the CPU.

clips: one chunk with the clean English prompt and loop rule v2, which
decodes greedily, then with 4 beams when the greedy text fails the rule, then
each half of the clip. The searches are ports of CohereGreedySearch and
CohereBeamSearch (Suniye/SpeechModels/Engines/CohereTranscribeDecoding.swift).
The decoder has 256 cache slots, so a text holds at most 251 tokens with its
end of text. The rule's limit is 2 tokens for each 80 ms, so on clips longer
than 10 s a text that needs more than 251 tokens fails here and can pass on
the Mac.
parity: the error of the Core ML encoder output against transformers'
float32 encoder on the unpadded clip, for each input length that holds the
clip: the relative RMS error (norm of the difference over norm of the
reference), the largest difference over the largest reference value, and
whether the whole output is finite.
mels: each clip's log-mel frames as float16 [frames, 128] (<name>.mel), for
bench.swift.
encoder: the time of one encoder call for each input length.
plan: the share of each model's operations that Core ML puts on the Neural
Engine (MLComputePlan), for the default input length.
"""

import argparse
import ctypes
import importlib.util
import json
import math
import statistics
import time
from pathlib import Path

import coremltools as ct
import numpy as np
import torch

SAMPLE_RATE = 16_000
BEAM_WIDTH = 4
MAX_TOKENS_PER_ENCODER_FRAME = 2
SAMPLES_PER_ENCODER_FRAME = 1_280
REPEAT_LIMIT = 8
LONGEST_PHRASE_WORDS = 4
QUIET_WINDOW_SAMPLES = 1_600
MASKED = np.float16(-1e4)

_onnx_export_path = Path(__file__).resolve().parent.parent / "cohere_transcribe_export" / "export.py"
_spec = importlib.util.spec_from_file_location("cohere_onnx_export", _onnx_export_path)
if _spec is None or _spec.loader is None:
    raise ImportError(f"cannot load {_onnx_export_path}")
onnx_export = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(onnx_export)


class RusageInfoV4(ctypes.Structure):
    _fields_ = [
        ("ri_uuid", ctypes.c_uint8 * 16),
        *[
            (name, ctypes.c_uint64)
            for name in (
                "ri_user_time ri_system_time ri_pkg_idle_wkups ri_interrupt_wkups ri_pageins ri_wired_size "
                "ri_resident_size ri_phys_footprint ri_proc_start_abstime ri_proc_exit_abstime "
                "ri_child_user_time ri_child_system_time ri_child_pkg_idle_wkups ri_child_interrupt_wkups "
                "ri_child_pageins ri_child_elapsed_abstime ri_diskio_bytesread ri_diskio_byteswritten "
                "ri_cpu_time_qos_default ri_cpu_time_qos_maintenance ri_cpu_time_qos_background "
                "ri_cpu_time_qos_utility ri_cpu_time_qos_legacy ri_cpu_time_qos_user_initiated "
                "ri_cpu_time_qos_user_interactive ri_billed_system_time ri_serviced_system_time "
                "ri_logical_writes ri_lifetime_max_phys_footprint ri_instructions ri_cycles "
                "ri_billed_energy ri_serviced_energy ri_interval_max_phys_footprint ri_runnable_time"
            ).split()
        ],
    ]


_libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib")


def footprint():
    """The process footprint now and its lifetime peak, as Activity Monitor counts it."""
    info = RusageInfoV4()
    if _libc.proc_pid_rusage(_libc.getpid(), 4, ctypes.byref(info)) != 0:
        raise OSError("proc_pid_rusage failed")
    return info.ri_phys_footprint, info.ri_lifetime_max_phys_footprint


class Vocabulary:
    """CohereVocabulary.text: drops control tokens, joins byte fallbacks, ▁ is a space."""

    def __init__(self, tokenizer_path):
        vocabulary = json.loads(Path(tokenizer_path).read_text(encoding="utf-8"))["model"]["vocab"]
        self.pieces = [""] * (max(vocabulary.values()) + 1)
        for piece, index in vocabulary.items():
            self.pieces[index] = piece

    def text(self, tokens):
        data = bytearray()
        for token in tokens:
            piece = self.pieces[token]
            if piece.startswith("<|") or piece in ("<unk>", "<pad>", ""):
                continue
            if len(piece) == 6 and piece.startswith("<0x") and piece.endswith(">"):
                data.append(int(piece[3:5], 16))
                continue
            data.extend(piece.replace("▁", " ").encode("utf-8"))
        return data.decode("utf-8", errors="replace").strip()


class CoreMLNano:
    def __init__(self, model_dir, compute_units):
        model_dir = Path(model_dir)
        self.metadata = json.loads((model_dir / "metadata.json").read_text(encoding="utf-8"))
        meta = self.metadata
        self.front_end = onnx_export.LogMelFrontEnd(FrontEndSettings(model_dir, meta)).eval()
        self.vocabulary = Vocabulary(model_dir / "tokenizer.json")
        self.slots = meta["maxDecodeTokens"]
        self.cross_frames = meta["tEnc"]
        self.layers, self.kv_heads, self.cross_heads, self.head_dim = (
            meta["decoderLayers"], meta["kvHeads"], meta["crossHeads"], meta["headDim"]
        )
        self.eos = meta["eosTokenId"]
        self.prompt = meta["cleanEnglishPrompt"]
        vocab, width = meta["vocabSize"], meta["embedDim"]
        self.embed_rows = np.fromfile(model_dir / f"embed_tokens_{vocab}x{width}_i8.bin", np.int8).reshape(vocab, width)
        self.embed_scales = np.fromfile(model_dir / f"embed_scales_{vocab}_f16.bin", np.float16).astype(np.float32)
        self.rope_cos = np.fromfile(model_dir / f"dec_rope_cos_{self.slots}x{self.head_dim}_f16.bin", np.float16).reshape(self.slots, -1)
        self.rope_sin = np.fromfile(model_dir / f"dec_rope_sin_{self.slots}x{self.head_dim}_f16.bin", np.float16).reshape(self.slots, -1)

        started = time.perf_counter()
        self.encoder = ct.models.MLModel(str(model_dir / "CohereNanoEncoder.mlpackage"), compute_units=compute_units)
        self.decoder = ct.models.MLModel(str(model_dir / "CohereNanoDecoder.mlpackage"), compute_units=compute_units)
        self.load_ms = (time.perf_counter() - started) * 1000

    def mel(self, samples):
        with torch.no_grad():
            return self.front_end(torch.from_numpy(samples)[None]).numpy()[0]

    def encoder_inputs(self, mel, bucket=None):
        """The encoder inputs for `mel` padded to `bucket` (by default the
        shortest input length that holds it), and the encoder frames that hold
        audio."""
        frames = mel.shape[0]
        if bucket is None:
            bucket = next(entry for entry in self.metadata["encoderInputs"] if entry["tMel"] >= frames)
        t_mel = bucket["tMel"]
        padded = np.zeros((1, t_mel, mel.shape[1]), np.float16)
        padded[0, :frames] = mel
        lengths = [frames]
        for _ in range(3):
            lengths.append((lengths[-1] - 1) // 2 + 1)

        def mask(size, valid):
            return (np.arange(size) < valid).astype(np.float16)

        inputs = {
            "mel": padded,
            "sub_mask1": mask(t_mel // 2, lengths[1])[None, None, :, None],
            "sub_mask2": mask(t_mel // 4, lengths[2])[None, None, :, None],
            "sub_mask3": mask(t_mel // 8, lengths[3])[None, None, :, None],
            "enc_mask": mask(t_mel // 8, lengths[3])[None, :],
        }
        return inputs, lengths[3]

    def encode(self, samples):
        """Returns the decoder's cross inputs: keys, values and the frame bias."""
        inputs, valid = self.encoder_inputs(self.mel(samples))
        out = self.encoder.predict(inputs)
        keys = np.zeros((self.layers, self.cross_heads, self.cross_frames, self.head_dim), np.float16)
        values = np.zeros_like(keys)
        t_enc = out["cross_k"].shape[2]
        keys[:, :, :t_enc] = out["cross_k"]
        values[:, :, :t_enc] = out["cross_v"]
        bias = np.where(np.arange(self.cross_frames) < valid, np.float16(0), MASKED).astype(np.float16)
        return {"cross_k": keys, "cross_v": values, "cross_attn_bias": bias[None, None, None, :]}

    def step(self, cross, token, cache):
        """Runs `token` at slot len(cache) and returns its logits and the longer cache.
        A cache is (keys, values, filled) with the arrays shared until written."""
        keys, values, filled = cache
        bias = np.full(self.slots + 1, MASKED, np.float16)
        bias[:filled] = 0
        bias[self.slots] = 0
        embed = (self.embed_rows[token].astype(np.float32) * self.embed_scales[token]).astype(np.float16)
        out = self.decoder.predict({
            "token_embed": embed[None, None, :],
            "rope_cos": self.rope_cos[filled][None, None, None, :],
            "rope_sin": self.rope_sin[filled][None, None, None, :],
            "self_k_cache": keys,
            "self_v_cache": values,
            "self_attn_bias": bias[None, None, None, :],
            **cross,
        })
        keys = keys.copy()
        values = values.copy()
        keys[:, :, filled] = out["new_self_k"][:, :, 0]
        values[:, :, filled] = out["new_self_v"][:, :, 0]
        return out["logits"][0].astype(np.float32), (keys, values, filled + 1)

    def prompt_state(self, cross):
        shape = (self.layers, self.kv_heads, self.slots, self.head_dim)
        cache = (np.zeros(shape, np.float16), np.zeros(shape, np.float16), 0)
        logits = None
        for token in self.prompt:
            logits, cache = self.step(cross, token, cache)
        return logits, cache

    def search(self, samples, width, counter):
        """One search of loop rule v2: greedy for width 1, else beams. Returns
        (text, tokens, reached_end)."""
        cross = self.encode(samples)
        # The token fed at the last cache slot is the last one a text can hold before its end of text.
        limit = min(token_limit(len(samples)), self.slots - len(self.prompt) + 1)
        logits, cache = self.prompt_state(cross)
        counter["steps"] += len(self.prompt)

        def decode(token, cache):
            counter["steps"] += 1
            return self.step(cross, token, cache)

        tokens = greedy_search(logits, cache, decode, self.eos, limit) if width == 1 else beam_search(
            logits, cache, decode, self.eos, limit, width
        )
        if tokens is None:
            return "", limit, False
        return self.vocabulary.text(tokens), len(tokens) + 1, True

    def transcribe(self, samples):
        counter = {"steps": 0}
        greedy = self.search(samples, 1, counter)
        if passes(greedy, len(samples)):
            return greedy[0], greedy[1], "greedy", counter["steps"]
        beams = self.search(samples, BEAM_WIDTH, counter)
        if passes(beams, len(samples)):
            return beams[0], beams[1], "beams", counter["steps"]
        cut = quiet_middle(samples)
        texts, tokens = [], 0
        for half in (samples[:cut], samples[cut:]):
            result = self.search(half, 1, counter)
            if passes(result, len(half)):
                texts.append(result[0])
                tokens += result[1]
        return " ".join(text.strip() for text in texts if text.strip()), tokens, "halves", counter["steps"]


class FrontEndSettings:
    """The feature extractor values that LogMelFrontEnd reads, from the export's side files."""

    def __init__(self, model_dir, meta):
        bins = meta["melBins"]
        frequencies = meta["nFft"] // 2 + 1
        self.mel_filters = torch.from_numpy(
            np.fromfile(model_dir / f"mel_filters_{bins}x{frequencies}_f32.bin", np.float32).reshape(bins, frequencies)
        )
        self.n_fft = meta["nFft"]
        self.win_length = meta["winLength"]
        self.hop_length = meta["hopLength"]
        self.preemphasis = meta["preEmphasis"]


def token_limit(sample_count):
    frames = -(-sample_count // SAMPLES_PER_ENCODER_FRAME)
    return MAX_TOKENS_PER_ENCODER_FRAME * max(1, frames)


def longest_repeat(text):
    words = "".join(c if c.isalnum() or c == "'" else " " for c in text.lower()).split()
    longest = 1
    for size in range(1, LONGEST_PHRASE_WORDS + 1):
        if len(words) < 2 * size:
            continue
        for start in range(len(words) - 2 * size + 1):
            phrase = words[start:start + size]
            count = 1
            while start + (count + 1) * size <= len(words) and words[start + count * size:start + (count + 1) * size] == phrase:
                count += 1
            longest = max(longest, count)
    return longest


def passes(result, sample_count):
    text, tokens, reached_end = result
    return reached_end and tokens <= token_limit(sample_count) and longest_repeat(text) < REPEAT_LIMIT


def quiet_middle(samples):
    middle = len(samples) // 2
    lowest = math.inf
    start = len(samples) // 4
    while start + QUIET_WINDOW_SAMPLES <= len(samples) * 3 // 4:
        window = samples[start:start + QUIET_WINDOW_SAMPLES].astype(np.float32)
        energy = float(np.dot(window, window))
        if energy < lowest:
            lowest = energy
            middle = start + QUIET_WINDOW_SAMPLES // 2
        start += QUIET_WINDOW_SAMPLES
    return middle


def greedy_search(logits, cache, decode, eos, limit):
    """CohereGreedySearch.run."""
    tokens = []
    for length in range(1, limit + 1):
        token = int(np.argmax(logits))
        if token == eos:
            return tokens
        if length >= limit:
            break
        tokens.append(token)
        logits, cache = decode(token, cache)
    return None


def beam_search(logits, cache, decode, eos, limit, width):
    """CohereBeamSearch.run."""

    def candidates(logits):
        top = np.argsort(-logits, kind="stable")[: 2 * width]
        maximum = float(logits[top[0]])
        log_sum = math.log(float(np.exp(logits.astype(np.float64) - maximum).sum()))
        return [(int(token), float(logits[token]) - maximum - log_sum) for token in top]

    beams = [([], 0.0, logits, cache)]
    results = []
    for length in range(1, limit + 1):
        continuations = sorted(
            ((parent, token, beams[parent][1] + log_probability)
             for parent in range(len(beams)) for token, log_probability in candidates(beams[parent][2])),
            key=lambda item: -item[2],
        )
        following = []
        for rank, (parent, token, score) in enumerate(continuations[: 2 * width]):
            if token == eos:
                if rank < width:
                    mean = score / length
                    index = next((i for i, result in enumerate(results) if mean > result[1]), len(results))
                    results.insert(index, (beams[parent][0], mean))
                    del results[width:]
            elif len(following) < width and length < limit:
                following.append((parent, token, score))
        if not following:
            break
        if len(results) >= width and not following[0][2] / length > results[width - 1][1]:
            break
        next_beams = []
        for parent, token, score in following:
            tokens, _, _, parent_cache = beams[parent]
            next_logits, next_cache = decode(token, parent_cache)
            next_beams.append((tokens + [token], score, next_logits, next_cache))
        beams = next_beams
    return results[0][0] if results else None


def read_metadata(model_dir):
    return json.loads((Path(model_dir) / "metadata.json").read_text(encoding="utf-8"))


def load_samples(path, meta):
    samples = np.fromfile(path, np.float32)
    if len(samples) > meta["windowSeconds"] * SAMPLE_RATE:
        raise ValueError(f"{path}: longer than the {meta['windowSeconds']} s window")
    if len(samples) < 2 * meta["hopLength"]:
        raise ValueError(f"{path}: shorter than two mel frames")
    return samples


def positive_int(text):
    value = int(text)
    if value < 1:
        raise argparse.ArgumentTypeError("must be 1 or more")
    return value


def nearest_rank(values, fraction):
    ordered = sorted(values)
    return ordered[max(0, math.ceil(fraction * len(ordered)) - 1)]


def run_clips(arguments):
    meta = read_metadata(arguments.model_dir)
    clips = [(Path(path), load_samples(path, meta)) for path in arguments.clips]
    before, peak_before = footprint()
    nano = CoreMLNano(arguments.model_dir, ct.ComputeUnit[arguments.compute_units])
    after_load, _ = footprint()
    started = time.perf_counter()
    nano.transcribe(clips[0][1])
    cold_ms = (time.perf_counter() - started) * 1000

    results = []
    for path, samples in clips:
        started = time.perf_counter()
        text, tokens, search, steps = nano.transcribe(samples)
        ms = (time.perf_counter() - started) * 1000
        results.append({"file": path.stem + ".wav", "ms": round(ms, 1), "text": text, "tokens": tokens,
                        "search": search, "decoderSteps": steps})
    now, peak = footprint()
    decode_ms = [result["ms"] for result in results]
    seconds = sum(len(samples) for _, samples in clips) / SAMPLE_RATE
    report = {
        "generatedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "machine": arguments.machine,
        "clips": [{"file": path.stem + ".wav", "seconds": len(samples) / SAMPLE_RATE} for path, samples in clips],
        "models": [{
            "id": arguments.label,
            "name": f"Core ML Nano {Path(arguments.model_dir).name} {arguments.compute_units}",
            "loadMs": round(nano.load_ms, 1),
            "coldMs": round(cold_ms, 1),
            "memory": {"beforeLoadBytes": before, "peakBeforeLoadBytes": peak_before, "afterLoadBytes": after_load,
                       "peakBytes": peak, "endBytes": now},
            "results": results,
        }],
    }
    Path(arguments.output).write_text(json.dumps(report, indent=1, ensure_ascii=False) + "\n", encoding="utf-8")
    searches = {name: sum(result["search"] == name for result in results) for name in ("greedy", "beams", "halves")}
    print(f"{len(results)} clips: load {nano.load_ms / 1000:.2f} s, cold {cold_ms:.0f} ms, median {statistics.median(decode_ms):.0f} ms, "
          f"p95 {nearest_rank(decode_ms, 0.95):.0f} ms, RTF {sum(decode_ms) / 1000 / seconds:.4f}, searches {searches}, "
          f"footprint added {f'{(peak - before) / 2**20:.0f} MiB' if peak > peak_before else 'not measured'}")


def run_mels(arguments):
    meta = read_metadata(arguments.model_dir)
    front_end = onnx_export.LogMelFrontEnd(FrontEndSettings(Path(arguments.model_dir), meta)).eval()
    arguments.output_dir.mkdir(parents=True, exist_ok=True)
    for path in map(Path, arguments.clips):
        with torch.no_grad():
            mel = front_end(torch.from_numpy(load_samples(path, meta))[None]).numpy()[0]
        mel.astype(np.float16).tofile(arguments.output_dir / f"{path.stem}.mel")
    print(f"wrote {len(arguments.clips)} mel files to {arguments.output_dir}")


def run_encoder(arguments):
    nano = CoreMLNano(arguments.model_dir, ct.ComputeUnit[arguments.compute_units])
    rng = np.random.default_rng(0)
    rows = []
    for entry in nano.metadata["encoderInputs"]:
        samples = (rng.standard_normal(entry["maxSeconds"] * SAMPLE_RATE) * 0.05).astype(np.float32)
        inputs, _ = nano.encoder_inputs(nano.mel(samples), entry)
        nano.encoder.predict(inputs)
        times = []
        for _ in range(arguments.repeats):
            started = time.perf_counter()
            nano.encoder.predict(inputs)
            times.append((time.perf_counter() - started) * 1000)
        rows.append({**entry, "medianMs": round(statistics.median(times), 1), "minMs": round(min(times), 1)})
        print(f"{entry['maxSeconds']:>3} s (tMel {entry['tMel']}): median {statistics.median(times):.1f} ms, min {min(times):.1f} ms")
    if arguments.output:
        Path(arguments.output).write_text(json.dumps(rows, indent=1) + "\n", encoding="utf-8")


def reference_cross(model, mel):
    """transformers' encoder, projector and cross-attention keys and values for one unpadded clip."""
    with torch.no_grad():
        hidden = model.model.encoder(input_features=torch.from_numpy(mel)[None]).last_hidden_state
        hidden = model.model.multi_modal_projector(hidden)
        keys, values = [], []
        for layer in model.model.decoder.layers:
            attention = layer.encoder_attn
            heads = (-1, attention.head_dim)
            keys.append(attention.k_norm(attention.k_proj(hidden).unflatten(-1, heads)).transpose(1, 2)[0])
            values.append(attention.v_proj(hidden).unflatten(-1, heads).transpose(1, 2)[0])
    return torch.stack(keys).numpy(), torch.stack(values).numpy()


def run_parity(arguments):
    from transformers import CohereAsrV2ForConditionalGeneration

    model = CohereAsrV2ForConditionalGeneration.from_pretrained(
        arguments.checkpoint, dtype=torch.float32, attn_implementation="eager"
    ).eval()
    nano = CoreMLNano(arguments.model_dir, ct.ComputeUnit.CPU_AND_NE)
    worst = 0.0
    for path in map(Path, arguments.clips):
        mel = nano.mel(load_samples(path, nano.metadata))
        reference = np.stack(reference_cross(model, mel))
        cells = []
        for bucket in (entry for entry in nano.metadata["encoderInputs"] if entry["tMel"] >= mel.shape[0]):
            inputs, valid = nano.encoder_inputs(mel, bucket)
            out = nano.encoder.predict(inputs)
            finite = bool(np.isfinite(out["cross_k"]).all() and np.isfinite(out["cross_v"]).all())
            output = np.stack([out["cross_k"][:, :, :valid], out["cross_v"][:, :, :valid]]).astype(np.float32)
            error = float(np.linalg.norm(output - reference) / np.linalg.norm(reference))
            largest = float(np.abs(output - reference).max() / np.abs(reference).max())
            worst = max(worst, error if finite else math.inf)
            cells.append(f"{bucket['maxSeconds']} s rms {error:.4f} max {largest:.4f}{'' if finite else ' NOT FINITE'}")
        print(f"{path.stem} ({mel.shape[0]} mel frames): " + ", ".join(cells))
    print(f"largest relative RMS error: {worst:.4f}")


def run_plan(arguments):
    from coremltools.models.compute_plan import MLComputePlan

    for name in ("CohereNanoEncoder", "CohereNanoDecoder"):
        model = ct.models.MLModel(str(Path(arguments.model_dir) / f"{name}.mlpackage"), compute_units=ct.ComputeUnit.CPU_AND_NE)
        plan = MLComputePlan.load_from_path(model.get_compiled_model_path(), compute_units=ct.ComputeUnit.CPU_AND_NE)
        program = plan.model_structure.program
        if program is None:
            raise ValueError(f"{name} is not an ML program")
        costs = {}
        for function in program.functions.values():
            for operation in function.block.operations:
                usage = plan.get_compute_device_usage_for_mlprogram_operation(operation)
                cost = plan.get_estimated_cost_for_mlprogram_operation(operation)
                if usage is None:
                    continue
                device = type(usage.preferred_compute_device).__name__
                weight = cost.weight if cost is not None else 0.0
                total = costs.setdefault(device, [0, 0.0])
                total[0] += 1
                total[1] += weight
        summary = ", ".join(f"{device}: {count} ops, cost {weight:.3f}" for device, (count, weight) in sorted(costs.items()))
        print(f"{name}: {summary}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("clips", "parity", "mels", "encoder", "plan"):
        command = commands.add_parser(name)
        command.add_argument("--model-dir", type=Path, required=True)
        if name in ("clips", "encoder"):
            command.add_argument("--compute-units", default="CPU_AND_NE", choices=["CPU_AND_NE", "CPU_ONLY", "ALL"])
        if name == "parity":
            command.add_argument("--checkpoint", type=Path, required=True)
            command.add_argument("clips", nargs="+")
        if name == "mels":
            command.add_argument("--output-dir", type=Path, required=True)
            command.add_argument("clips", nargs="+")
        if name == "clips":
            command.add_argument("--output", type=Path, required=True)
            command.add_argument("--label", default="coreml-nano")
            command.add_argument("--machine", default="")
            command.add_argument("clips", nargs="+")
        if name == "encoder":
            command.add_argument("--output", type=Path)
            command.add_argument("--repeats", type=positive_int, default=10)
    arguments = parser.parse_args()
    runners = {"clips": run_clips, "parity": run_parity, "mels": run_mels, "encoder": run_encoder, "plan": run_plan}
    runners[arguments.command](arguments)


if __name__ == "__main__":
    main()
