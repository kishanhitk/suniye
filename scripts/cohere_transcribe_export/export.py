"""Export Cohere Transcribe 2 (2.0 or 2.0 Nano) to the FP32 ONNX graphs that
Suniye's Cohere engine runs, plus its tokens.txt.

encoder.onnx
    audio [1, samples] float32, 16 kHz mono
    -> n_layer_cross_k, n_layer_cross_v [layers, 1, heads, frames, head_dim]
decoder.onnx
    tokens [1, n] int64
    in_n_layer_self_k_cache, in_n_layer_self_v_cache [layers, 1, kv_heads, 512, head_dim]
    n_layer_cross_k, n_layer_cross_v (from the encoder)
    offset [] int64: the cache slot of tokens[0]
    -> logits [1, n, vocab], out_n_layer_self_k_cache, out_n_layer_self_v_cache

The encoder holds CohereAsrFeatureExtractor's log-mel front end, without its
dither. The cache has generation_config.max_length (512) slots, so prompt and
transcript together never pass it.

    uv run export.py --model-dir <checkpoint folder> --output-dir <folder>
"""

import argparse
import json
import math
from pathlib import Path

import torch
from torch import nn
from transformers import AutoProcessor, CohereAsrV2ForConditionalGeneration
from transformers.models.cohere_asr_v2.modeling_cohere_asr_v2 import (
    CohereAsrV2CrossAttention,
    apply_rotary_pos_emb,
    repeat_kv,
)

OPSET = 17
LOG_ZERO_GUARD = 2**-24
NORMALIZATION_EPSILON = 1e-5


class LogMelFrontEnd(nn.Module):
    """CohereAsrFeatureExtractor for one unpadded clip: preemphasis, a centered
    STFT with constant padding as a convolution with a DFT basis, slaney mel,
    log, then per-bin normalization over the first samples // hop frames. The
    extractor masks the last STFT frame, so it is dropped here."""

    basis: torch.Tensor
    mel_filters: torch.Tensor

    def __init__(self, extractor):
        super().__init__()
        n_fft = extractor.n_fft
        window = torch.hann_window(extractor.win_length, periodic=False, dtype=torch.float64)
        left = (n_fft - extractor.win_length) // 2
        window = nn.functional.pad(window, (left, n_fft - extractor.win_length - left))
        bins = n_fft // 2 + 1
        angles = (
            2 * math.pi
            * torch.arange(bins, dtype=torch.float64)[:, None]
            * torch.arange(n_fft, dtype=torch.float64)[None, :]
            / n_fft
        )
        basis = torch.cat([torch.cos(angles) * window, -torch.sin(angles) * window])
        self.register_buffer("basis", basis.float()[:, None, :])
        self.register_buffer("mel_filters", extractor.mel_filters.float())
        self.bins = bins
        self.padding = n_fft // 2
        self.hop = extractor.hop_length
        self.preemphasis = extractor.preemphasis

    def forward(self, audio):
        emphasized = torch.cat([audio[:, :1], audio[:, 1:] - self.preemphasis * audio[:, :-1]], dim=1)
        padded = nn.functional.pad(emphasized, (self.padding, self.padding))
        spectrum = nn.functional.conv1d(padded[:, None, :], self.basis, stride=self.hop)
        power = spectrum[:, : self.bins] ** 2 + spectrum[:, self.bins :] ** 2
        mel = torch.log(self.mel_filters @ power + LOG_ZERO_GUARD)[:, :, :-1]
        mean = mel.mean(dim=2, keepdim=True)
        variance = ((mel - mean) ** 2).sum(dim=2, keepdim=True) / (mel.shape[2] - 1)
        normalized = (mel - mean) / (torch.sqrt(variance) + NORMALIZATION_EPSILON)
        return normalized.transpose(1, 2)


class TransposedLinear(nn.Module):
    """A linear layer that keeps its weight as [in, out]. The exporter writes
    that tensor as the MatMul weight as it is; from nn.Linear it would write a
    transposed copy of every weight, which for 2.0 is 8 GB more memory."""

    def __init__(self, weight, bias):
        super().__init__()
        self.weight = nn.Parameter(weight.detach().t().contiguous(), requires_grad=False)
        self.bias = None if bias is None else nn.Parameter(bias.detach(), requires_grad=False)

    def forward(self, hidden_states):
        projected = hidden_states @ self.weight
        return projected if self.bias is None else projected + self.bias


def transpose_linear_weights(module):
    for name, child in module.named_children():
        if isinstance(child, nn.Linear):
            setattr(module, name, TransposedLinear(child.weight, child.bias))
        else:
            transpose_linear_weights(child)


class ConvolutionModuleForExport(nn.Module):
    """The conformer convolution module with its two pointwise convolutions as
    MatMuls, so that MatMul-only int8 quantization covers them."""

    def __init__(self, module):
        super().__init__()
        self.pointwise_in = TransposedLinear(module.pointwise_conv1.weight[:, :, 0], module.pointwise_conv1.bias)
        self.depthwise = module.depthwise_conv
        self.norm = module.norm
        self.activation = module.activation
        self.pointwise_out = TransposedLinear(module.pointwise_conv2.weight[:, :, 0], module.pointwise_conv2.bias)

    def forward(self, hidden_states, attention_mask=None):
        if attention_mask is not None:
            raise ValueError("the export runs the encoder on one unpadded clip, with no mask")
        gated = nn.functional.glu(self.pointwise_in(hidden_states), dim=-1)
        convolved = self.activation(self.norm(self.depthwise(gated.transpose(1, 2))))
        return self.pointwise_out(convolved.transpose(1, 2))


class EncoderForExport(nn.Module):
    """CohereAsrV2Encoder.forward with no attention mask, then the projector
    and each decoder layer's cross-attention keys and values."""

    def __init__(self, model, extractor):
        super().__init__()
        self.front_end = LogMelFrontEnd(extractor)
        self.encoder = model.model.encoder
        for block in self.encoder.layers:
            block.conv = ConvolutionModuleForExport(block.conv)
        self.projector = model.model.multi_modal_projector
        self.cross_attentions = nn.ModuleList(layer.encoder_attn for layer in model.model.decoder.layers)

    def forward(self, audio):
        hidden = self.encoder.subsampler(self.front_end(audio))
        embeddings = self.encoder.rotary_emb(hidden, torch.arange(hidden.shape[1])[None])
        for block in self.encoder.layers:
            hidden = block(hidden, position_embeddings=embeddings)
        hidden = self.projector(self.encoder.out_norm(hidden))
        frames = hidden.shape[1]
        keys, values = [], []
        for attention in self.cross_attentions:
            assert isinstance(attention, CohereAsrV2CrossAttention)
            shape = (1, frames, -1, attention.head_dim)
            keys.append(attention.k_norm(attention.k_proj(hidden).view(shape)).transpose(1, 2))
            values.append(attention.v_proj(hidden).view(shape).transpose(1, 2))
        return torch.stack(keys), torch.stack(values)


class DecoderForExport(nn.Module):
    """One decoder step over a fixed-size self-attention cache: the new tokens'
    keys and values are written at slots offset ..< offset + n, and each token
    attends to the slots up to its own."""

    def __init__(self, model):
        super().__init__()
        self.decoder = model.model.decoder
        self.proj_out = model.proj_out

    def forward(self, tokens, self_keys, self_values, cross_keys, cross_values, offset):
        length = tokens.shape[1]
        hidden = self.decoder.embed_tokens(tokens)
        positions = offset + torch.arange(length)
        cos, sin = self.decoder.rotary_emb(hidden, positions[None])
        slots = torch.arange(self_keys.shape[3])
        written = (slots[None, :] == positions[:, None]).to(hidden.dtype)
        kept = (1 - written.sum(dim=0))[:, None]
        mask = torch.where(slots[None, :] <= positions[:, None], 0.0, torch.finfo(torch.float32).min)

        new_keys, new_values = [], []
        for index, layer in enumerate(self.decoder.layers):
            attention = layer.self_attn
            normed = layer.input_layernorm(hidden)
            shape = (1, length, -1, attention.head_dim)
            query = attention.q_norm(attention.q_proj(normed).view(shape)).transpose(1, 2)
            key = attention.k_norm(attention.k_proj(normed).view(shape)).transpose(1, 2)
            value = attention.v_proj(normed).view(shape).transpose(1, 2)
            query, key = apply_rotary_pos_emb(query, key, cos, sin)
            keys = self_keys[index] * kept + written.transpose(0, 1) @ key
            values = self_values[index] * kept + written.transpose(0, 1) @ value
            new_keys.append(keys)
            new_values.append(values)
            groups = attention.num_key_value_groups
            scores = query @ repeat_kv(keys, groups).transpose(2, 3) * attention.scaling + mask
            attended = torch.softmax(scores, dim=-1) @ repeat_kv(values, groups)
            hidden = hidden + attention.o_proj(attended.transpose(1, 2).reshape(1, length, -1))

            cross = layer.encoder_attn
            normed = layer.post_attention_layernorm(hidden)
            query = cross.q_norm(cross.q_proj(normed).view(1, length, -1, cross.head_dim)).transpose(1, 2)
            weights = torch.softmax(query @ cross_keys[index].transpose(2, 3) * cross.scaling, dim=-1)
            attended = (weights @ cross_values[index]).transpose(1, 2).reshape(1, length, -1)
            hidden = hidden + cross.o_proj(attended)

            hidden = hidden + layer.mlp(layer.final_layernorm(hidden))

        logits = self.proj_out(self.decoder.norm(hidden))
        return logits, torch.stack(new_keys), torch.stack(new_values)


def write_tokens(model_dir, output):
    """Writes one `piece id` line per token. The app drops a generated id that
    has no line, so every id of the decoder's logits must have one."""
    vocabulary = json.loads((model_dir / "tokenizer.json").read_text(encoding="utf-8"))["model"]["vocab"]
    logits = json.loads((model_dir / "config.json").read_text(encoding="utf-8"))["decoder_config"]["vocab_size"]
    pieces = sorted(vocabulary.items(), key=lambda item: item[1])
    if [index for _, index in pieces] != list(range(logits)):
        raise ValueError(f"tokenizer.json ids are not 0 ..< {logits}, the size of the decoder's logits")
    if any(" " in piece or piece.splitlines() != [piece] for piece, _ in pieces):
        raise ValueError("a piece is empty or holds a space or a line break, which tokens.txt cannot carry")
    output.write_text("".join(f"{piece} {index}\n" for piece, index in pieces), encoding="utf-8")


def export_encoder(model, extractor, path):
    encoder = EncoderForExport(model, extractor).eval()
    audio = torch.randn(1, 10 * extractor.sampling_rate) * 0.1
    torch.onnx.export(
        encoder,
        (audio,),
        str(path),
        input_names=["audio"],
        output_names=["n_layer_cross_k", "n_layer_cross_v"],
        dynamic_axes={
            "audio": {1: "samples"},
            "n_layer_cross_k": {3: "frames"},
            "n_layer_cross_v": {3: "frames"},
        },
        opset_version=OPSET,
        do_constant_folding=True,
        dynamo=False,
    )


def export_decoder(model, context, path):
    decoder = DecoderForExport(model).eval()
    config = model.config.decoder_config
    layers = config.num_hidden_layers
    cache = torch.zeros(layers, 1, config.num_key_value_heads, context, config.head_dim)
    cross = torch.randn(layers, 1, config.num_attention_heads, 125, config.head_dim)
    torch.onnx.export(
        decoder,
        (torch.tensor([[13764, 7, 4, 5, 222, 62]]), cache, cache.clone(), cross, cross.clone(), torch.tensor(0)),
        str(path),
        input_names=[
            "tokens",
            "in_n_layer_self_k_cache",
            "in_n_layer_self_v_cache",
            "n_layer_cross_k",
            "n_layer_cross_v",
            "offset",
        ],
        output_names=["logits", "out_n_layer_self_k_cache", "out_n_layer_self_v_cache"],
        dynamic_axes={
            "tokens": {1: "tokens"},
            "n_layer_cross_k": {3: "frames"},
            "n_layer_cross_v": {3: "frames"},
            "logits": {1: "tokens"},
        },
        opset_version=OPSET,
        do_constant_folding=True,
        dynamo=False,
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--model-dir", type=Path, required=True)
    parser.add_argument("--output-dir", type=Path, required=True)
    arguments = parser.parse_args()

    arguments.output_dir.mkdir(parents=True, exist_ok=True)
    write_tokens(arguments.model_dir, arguments.output_dir / "tokens.txt")

    extractor = AutoProcessor.from_pretrained(arguments.model_dir).feature_extractor
    model = CohereAsrV2ForConditionalGeneration.from_pretrained(
        arguments.model_dir, dtype=torch.float32, attn_implementation="eager"
    ).eval()
    context = model.generation_config.max_length
    transpose_linear_weights(model)

    with torch.no_grad():
        export_decoder(model, context, arguments.output_dir / "decoder.onnx")
        export_encoder(model, extractor, arguments.output_dir / "encoder.onnx")


if __name__ == "__main__":
    main()
