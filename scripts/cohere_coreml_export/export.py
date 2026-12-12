"""Export Cohere Transcribe 2 Nano to the int8 Core ML packages that Suniye's
iOS engine runs on the Neural Engine, with the side files its runtime reads.
README.md gives the model contract and the steps.

    python export.py --model-dir <checkpoint> --output-dir <folder> [--encoder-seconds 5,10,20,35]
"""

import argparse
import hashlib
import json
import shutil
from pathlib import Path

import coremltools as ct
import numpy as np
import torch
from coremltools.optimize.coreml import OpLinearQuantizerConfig, OptimizationConfig, linear_quantize_weights
from torch import nn
from transformers import AutoProcessor, CohereAsrV2ForConditionalGeneration
from transformers.models.cohere_asr_v2.modeling_cohere_asr_v2 import (
    CohereAsrV2CrossAttention,
    CohereAsrV2RMSNorm,
    apply_rotary_pos_emb,
    repeat_kv,
)

SAMPLE_RATE = 16_000
ENCODER_SECONDS = (5, 10, 20, 35)
SUBSAMPLING = 8
CACHE_SLOTS = 256
MASKED = -1e4
SOURCE_REVISION = "5c711e69110b7a9759876fe2e1ad4d831ab7bdc8"
SOURCE_WEIGHTS_SHA256 = "4b59b6cec716eb988ac7e2e519293d42c5ddd6c615f58914849508f6d2bedc14"
DEPLOYMENT_TARGET = ct.target.iOS18
MINIMUM_IOS = "18.0"


class SafeRMSNorm(nn.Module):
    """CohereAsrV2RMSNorm in a form that float16 can hold. Dividing by the
    largest magnitude first keeps the squares at or below 1, and the floor on
    the mean square turns an all-zero vector (a padded frame) into zeros
    instead of NaN. When the largest magnitude is at least 1e-4, the scaled
    mean square is at least 1 / size, far above the floor, and the result is
    x / rms(x) * weight. The original gives the same when its epsilon
    (2.4e-10) is small next to the mean square of x."""

    def __init__(self, norm: CohereAsrV2RMSNorm):
        super().__init__()
        self.weight = norm.weight

    def forward(self, hidden):
        scale = hidden.abs().amax(dim=-1, keepdim=True).clamp(min=1e-4)
        scaled = hidden / scale
        mean_square = scaled.pow(2).mean(dim=-1, keepdim=True).clamp(min=1e-6)
        return self.weight * scaled * torch.rsqrt(mean_square)


def make_norms_safe(module):
    for name, child in module.named_children():
        if isinstance(child, CohereAsrV2RMSNorm):
            setattr(module, name, SafeRMSNorm(child))
        else:
            make_norms_safe(child)


class EncoderForCoreML(nn.Module):
    """CohereAsrV2Encoder.forward for one padded clip, then the projector and
    each decoder layer's cross-attention keys and values."""

    rope_cos: torch.Tensor
    rope_sin: torch.Tensor

    def __init__(self, model, frames):
        super().__init__()
        self.encoder = model.model.encoder
        self.projector = model.model.multi_modal_projector
        self.cross_attentions = nn.ModuleList(layer.encoder_attn for layer in model.model.decoder.layers)
        # A table, because float16 cannot hold the rotation angles of the later frames.
        cos, sin = self.encoder.rotary_emb(torch.zeros(1), torch.arange(frames)[None])
        self.register_buffer("rope_cos", cos)
        self.register_buffer("rope_sin", sin)

    def subsample(self, mel, masks):
        hidden = mel.unsqueeze(1)
        step = -1
        for layer in self.encoder.subsampler.layers:
            hidden = layer(hidden)
            if isinstance(layer, nn.Conv2d):
                if layer.stride != (1, 1):
                    step += 1
                hidden = hidden * masks[step]
        return self.encoder.subsampler.linear(hidden.transpose(1, 2).flatten(2))

    def block(self, block, hidden, embeddings, attention_bias, keep):
        hidden = hidden + 0.5 * block.feed_forward1(block.norm_feed_forward1(hidden))

        attention = block.self_attn
        normed = block.norm_self_att(hidden)
        heads = (-1, attention.head_dim)
        query = attention.q_norm(attention.q_proj(normed).unflatten(-1, heads)).transpose(1, 2)
        key = attention.k_norm(attention.k_proj(normed).unflatten(-1, heads)).transpose(1, 2)
        value = attention.v_proj(normed).unflatten(-1, heads).transpose(1, 2)
        query, key = apply_rotary_pos_emb(query, key, *embeddings)
        groups = attention.num_key_value_groups
        scores = query @ repeat_kv(key, groups).transpose(2, 3) * attention.scaling + attention_bias
        attended = torch.softmax(scores, dim=-1) @ repeat_kv(value, groups)
        hidden = hidden + attention.o_proj(attended.transpose(1, 2).flatten(2))

        conv = block.conv
        gated = nn.functional.glu(conv.pointwise_conv1(block.norm_conv(hidden).transpose(1, 2)), dim=1) * keep
        convolved = conv.activation(conv.norm(conv.depthwise_conv(gated)))
        hidden = hidden + conv.pointwise_conv2(convolved).transpose(1, 2)

        return hidden + 0.5 * block.feed_forward2(block.norm_feed_forward2(hidden))

    def forward(self, mel, sub_mask1, sub_mask2, sub_mask3, enc_mask):
        hidden = self.subsample(mel, (sub_mask1, sub_mask2, sub_mask3))
        keep = enc_mask[:, None, :]
        attention_bias = ((1 - enc_mask) * MASKED)[:, None, None, :]
        positions = (torch.cumsum(torch.ones_like(enc_mask[0]), dim=0) - 1).long()
        embeddings = (self.rope_cos[:, positions], self.rope_sin[:, positions])
        for block in self.encoder.layers:
            hidden = self.block(block, hidden, embeddings, attention_bias, keep)
        hidden = self.projector(self.encoder.out_norm(hidden))
        keys, values = [], []
        for attention in self.cross_attentions:
            assert isinstance(attention, CohereAsrV2CrossAttention)
            heads = (-1, attention.head_dim)
            keys.append(attention.k_norm(attention.k_proj(hidden).unflatten(-1, heads)).transpose(1, 2)[0])
            values.append(attention.v_proj(hidden).unflatten(-1, heads).transpose(1, 2)[0])
        return torch.stack(keys), torch.stack(values)


class DecoderForCoreML(nn.Module):
    """One decoder step for one token over a fixed-size self-attention cache
    that the caller keeps."""

    def __init__(self, model):
        super().__init__()
        self.decoder = model.model.decoder
        self.proj_out = model.proj_out

    def forward(
        self, token_embed, rope_cos, rope_sin, self_k_cache, self_v_cache, self_attn_bias, cross_k, cross_v, cross_attn_bias
    ):
        hidden = token_embed
        new_keys, new_values = [], []
        for index, layer in enumerate(self.decoder.layers):
            attention = layer.self_attn
            normed = layer.input_layernorm(hidden)
            shape = (1, 1, -1, attention.head_dim)
            query = attention.q_norm(attention.q_proj(normed).view(shape)).transpose(1, 2)
            key = attention.k_norm(attention.k_proj(normed).view(shape)).transpose(1, 2)
            value = attention.v_proj(normed).view(shape).transpose(1, 2)
            query, key = apply_rotary_pos_emb(query, key, rope_cos[0], rope_sin[0])
            new_keys.append(key[0])
            new_values.append(value[0])
            keys = torch.cat([self_k_cache[index][None], key], dim=2)
            values = torch.cat([self_v_cache[index][None], value], dim=2)
            groups = attention.num_key_value_groups
            scores = query @ repeat_kv(keys, groups).transpose(2, 3) * attention.scaling + self_attn_bias
            attended = torch.softmax(scores, dim=-1) @ repeat_kv(values, groups)
            hidden = hidden + attention.o_proj(attended.transpose(1, 2).reshape(1, 1, -1))

            cross = layer.encoder_attn
            normed = layer.post_attention_layernorm(hidden)
            query = cross.q_norm(cross.q_proj(normed).view(1, 1, -1, cross.head_dim)).transpose(1, 2)
            scores = query @ cross_k[index][None].transpose(2, 3) * cross.scaling + cross_attn_bias
            attended = (torch.softmax(scores, dim=-1) @ cross_v[index][None]).transpose(1, 2).reshape(1, 1, -1)
            hidden = hidden + cross.o_proj(attended)

            hidden = hidden + layer.mlp(layer.final_layernorm(hidden))

        logits = self.proj_out(self.decoder.norm(hidden))[0]
        return logits, torch.stack(new_keys), torch.stack(new_values)


def mel_frames(seconds, hop):
    """The encoder input length for clips of up to `seconds`: their frames,
    rounded up to a multiple of SUBSAMPLING."""
    frames = seconds * SAMPLE_RATE // hop
    return -(-frames // SUBSAMPLING) * SUBSAMPLING


def quantize(model):
    """Int8 for the linear and convolution weights only. Other constants, such
    as the encoder rotary tables, stay float16."""
    weights = OpLinearQuantizerConfig(mode="linear_symmetric", dtype="int8", granularity="per_channel")
    config = OptimizationConfig()
    config.set_op_type("linear", weights)
    config.set_op_type("conv", weights)
    quantized = linear_quantize_weights(model, config=config)
    if not isinstance(quantized, ct.models.MLModel):
        raise TypeError(f"linear_quantize_weights returned {type(quantized).__name__}, not an MLModel")
    return quantized


def encoder_input_shapes(lengths, mel_bins):
    def shapes(make):
        if len(lengths) == 1:
            return make(lengths[0])
        return ct.EnumeratedShapes(shapes=[make(t) for t in lengths], default=make(lengths[-1]))

    return [
        ct.TensorType(name="mel", shape=shapes(lambda t: [1, t, mel_bins]), dtype=np.float16),
        ct.TensorType(name="sub_mask1", shape=shapes(lambda t: [1, 1, t // 2, 1]), dtype=np.float16),
        ct.TensorType(name="sub_mask2", shape=shapes(lambda t: [1, 1, t // 4, 1]), dtype=np.float16),
        ct.TensorType(name="sub_mask3", shape=shapes(lambda t: [1, 1, t // 8, 1]), dtype=np.float16),
        ct.TensorType(name="enc_mask", shape=shapes(lambda t: [1, t // 8]), dtype=np.float16),
    ]


def encoder_example(frames, mel_bins):
    return (
        torch.randn(1, frames, mel_bins),
        torch.ones(1, 1, frames // 2, 1),
        torch.ones(1, 1, frames // 4, 1),
        torch.ones(1, 1, frames // 8, 1),
        torch.ones(1, frames // 8),
    )


def convert_encoder(model, mel_bins, lengths, output):
    encoder = EncoderForCoreML(model, lengths[-1] // SUBSAMPLING).eval()
    traced = torch.jit.trace(encoder, encoder_example(lengths[0], mel_bins))
    converted = ct.convert(
        traced,
        inputs=encoder_input_shapes(lengths, mel_bins),
        outputs=[ct.TensorType(name="cross_k", dtype=np.float16), ct.TensorType(name="cross_v", dtype=np.float16)],
        compute_precision=ct.precision.FLOAT16,
        minimum_deployment_target=DEPLOYMENT_TARGET,
        compute_units=ct.ComputeUnit.CPU_AND_NE,
    )
    quantize(converted).save(str(output))


def convert_decoder(model, cross_frames, output):
    config = model.config.decoder_config
    cache_shape = (config.num_hidden_layers, config.num_key_value_heads, CACHE_SLOTS, config.head_dim)
    cross_shape = (config.num_hidden_layers, config.num_attention_heads, cross_frames, config.head_dim)

    shapes = {
        "token_embed": (1, 1, config.hidden_size),
        "rope_cos": (1, 1, 1, config.head_dim),
        "rope_sin": (1, 1, 1, config.head_dim),
        "self_k_cache": cache_shape,
        "self_v_cache": cache_shape,
        "self_attn_bias": (1, 1, 1, CACHE_SLOTS + 1),
        "cross_k": cross_shape,
        "cross_v": cross_shape,
        "cross_attn_bias": (1, 1, 1, cross_frames),
    }
    example = tuple(torch.randn(shape) * 0.1 for shape in shapes.values())
    traced = torch.jit.trace(DecoderForCoreML(model).eval(), example)
    converted = ct.convert(
        traced,
        inputs=[ct.TensorType(name=name, shape=shape, dtype=np.float16) for name, shape in shapes.items()],
        outputs=[
            ct.TensorType(name="logits", dtype=np.float16),
            ct.TensorType(name="new_self_k", dtype=np.float16),
            ct.TensorType(name="new_self_v", dtype=np.float16),
        ],
        compute_precision=ct.precision.FLOAT16,
        minimum_deployment_target=DEPLOYMENT_TARGET,
        compute_units=ct.ComputeUnit.CPU_AND_NE,
    )
    quantize(converted).save(str(output))


def write_side_files(model, extractor, model_dir, folder):
    """The token embedding as int8 rows with one float16 scale per row
    (symmetric), the decoder's rotary tables for the 256 cache slots, the mel
    filter bank and the tokenizer."""
    embedding = model.model.decoder.embed_tokens.weight.detach().double()
    scales = (embedding.abs().amax(dim=1).clamp(min=1e-12) / 127).half().double()
    rows = torch.round(embedding / scales[:, None]).clamp(-127, 127).to(torch.int8)
    vocab, width = rows.shape
    rows.numpy().tofile(folder / f"embed_tokens_{vocab}x{width}_i8.bin")
    scales.numpy().astype(np.float16).tofile(folder / f"embed_scales_{vocab}_f16.bin")

    rotary = model.model.decoder.rotary_emb
    positions = torch.arange(CACHE_SLOTS)[None]
    cos, sin = rotary(torch.zeros(1, dtype=torch.float32), positions)
    head_dim = cos.shape[-1]
    cos[0].numpy().astype(np.float16).tofile(folder / f"dec_rope_cos_{CACHE_SLOTS}x{head_dim}_f16.bin")
    sin[0].numpy().astype(np.float16).tofile(folder / f"dec_rope_sin_{CACHE_SLOTS}x{head_dim}_f16.bin")

    filters = np.asarray(extractor.mel_filters, dtype=np.float32)
    bins, frequencies = filters.shape
    filters.tofile(folder / f"mel_filters_{bins}x{frequencies}_f32.bin")
    shutil.copyfile(model_dir / "tokenizer.json", folder / "tokenizer.json")


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def file_entries(folder):
    return {
        str(path.relative_to(folder)): {"bytes": path.stat().st_size, "sha256": sha256(path)}
        for path in sorted(p for p in folder.rglob("*") if p.is_file() and p.name != "metadata.json")
    }


def encoder_seconds(text):
    seconds = [int(part) for part in text.split(",")]
    if len(set(seconds)) != len(seconds) or min(seconds) <= 0:
        raise argparse.ArgumentTypeError("give distinct positive seconds")
    return tuple(sorted(seconds))


def write_metadata(model, extractor, model_dir, folder, seconds, lengths):
    vocabulary = json.loads((model_dir / "tokenizer.json").read_text(encoding="utf-8"))["model"]["vocab"]
    config = model.config.decoder_config
    prompt = ["▁", "<|startofcontext|>", "<|startoftranscript|>", "<|pnc|>", "<|clean|>", "<|en|>"]
    metadata = {
        "schemaVersion": 1,
        "modelId": "CohereLabs/cohere-transcribe-2.0-nano",
        "sourceRevision": SOURCE_REVISION,
        "license": "Apache-2.0",
        "minimumIOS": MINIMUM_IOS,
        "quantization": "int8 linear and convolution weights, linear symmetric, per output channel",
        "sampleRate": SAMPLE_RATE,
        "nFft": extractor.n_fft,
        "winLength": extractor.win_length,
        "hopLength": extractor.hop_length,
        "preEmphasis": extractor.preemphasis,
        "melBins": extractor.feature_size,
        "encoderInputs": [
            {"maxSeconds": limit, "tMel": frames, "tEnc": frames // SUBSAMPLING}
            for limit, frames in zip(seconds, lengths)
        ],
        "tMel": lengths[-1],
        "tEnc": lengths[-1] // SUBSAMPLING,
        "windowSeconds": seconds[-1],
        "maxDecodeTokens": CACHE_SLOTS,
        "decoderLayers": config.num_hidden_layers,
        "crossHeads": config.num_attention_heads,
        "kvHeads": config.num_key_value_heads,
        "headDim": config.head_dim,
        "embedDim": config.hidden_size,
        "vocabSize": config.vocab_size,
        "eosTokenId": vocabulary["<|endoftext|>"],
        "cleanEnglishPrompt": [vocabulary[piece] for piece in prompt],
        "files": file_entries(folder),
    }
    (folder / "metadata.json").write_text(json.dumps(metadata, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--model-dir", type=Path, required=True)
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument(
        "--encoder-seconds",
        type=encoder_seconds,
        default=ENCODER_SECONDS,
        help="the longest clip of each encoder input length, comma separated (default %(default)s); the last is the window",
    )
    arguments = parser.parse_args()

    weights = sha256(arguments.model_dir / "model.safetensors")
    if weights != SOURCE_WEIGHTS_SHA256:
        raise SystemExit(f"model.safetensors has SHA-256 {weights}, not that of revision {SOURCE_REVISION}")
    folder = arguments.output_dir
    if folder.exists() and any(folder.iterdir()):
        raise SystemExit(f"{folder} is not empty; metadata.json would list files this export did not write")
    folder.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(Path(__file__).resolve().parent / "LICENSE-model.md", folder / "LICENSE-model.md")

    extractor = AutoProcessor.from_pretrained(arguments.model_dir).feature_extractor
    model = CohereAsrV2ForConditionalGeneration.from_pretrained(
        arguments.model_dir, dtype=torch.float32, attn_implementation="eager"
    ).eval()
    seconds = arguments.encoder_seconds
    lengths = [mel_frames(limit, extractor.hop_length) for limit in seconds]

    with torch.no_grad():
        write_side_files(model, extractor, arguments.model_dir, folder)
        make_norms_safe(model)
        convert_encoder(model, extractor.feature_size, lengths, folder / "CohereNanoEncoder.mlpackage")
        convert_decoder(model, lengths[-1] // SUBSAMPLING, folder / "CohereNanoDecoder.mlpackage")
    write_metadata(model, extractor, arguments.model_dir, folder, seconds, lengths)


if __name__ == "__main__":
    main()
