"""Quantize the FP32 graphs from export.py to the int8 files Suniye downloads.

Every MatMul with a constant weight and the token embedding Gather get dynamic
int8 weights; attention products, convolutions, norms and the whole audio
front end stay FP32. The encoder's weights go to external data shards that each
stay below GitHub's 2 GiB release asset limit. The output folder also gets
manifest.json (size and SHA-256 of each file) and SHA256SUMS.

    uv run quantize.py --input-dir <export folder> --output-dir <folder>
"""

import argparse
import hashlib
import json
import shutil
from pathlib import Path

import onnx
from onnx.external_data_helper import set_external_data
from onnxruntime.quantization import QuantType, quantize_dynamic

SHARD_LIMIT_BYTES = 1_900_000_000
SHARD_ALIGNMENT_BYTES = 65_536
INLINE_LIMIT_BYTES = 1_024
FRONT_END_PREFIX = "/front_end/"


def quantize(source, target, external_data):
    graph = onnx.load(str(source), load_external_data=False).graph
    quantize_dynamic(
        model_input=source,
        model_output=target,
        op_types_to_quantize=["MatMul", "Gather"],
        weight_type=QuantType.QInt8,
        nodes_to_exclude=[node.name for node in graph.node if node.name.startswith(FRONT_END_PREFIX)],
        use_external_data_format=external_data,
        extra_options={"MatMulConstBOnly": True},
    )


def write_sharded(model_path, target):
    """Rewrites `model_path` (with its external data) as `target` plus
    `target.name + ".data<N>"` shards, each tensor 64 KiB aligned for mmap."""
    model = onnx.load(str(model_path), load_external_data=True)
    shards = []
    shard_end = 0
    for tensor in model.graph.initializer:
        size = len(tensor.raw_data)
        if size <= INLINE_LIMIT_BYTES:
            continue
        if size > SHARD_LIMIT_BYTES:
            raise ValueError(f"tensor {tensor.name} alone passes the shard limit")
        start = -(-shard_end // SHARD_ALIGNMENT_BYTES) * SHARD_ALIGNMENT_BYTES
        if not shards or start + size > SHARD_LIMIT_BYTES:
            shards.append([])
            start = 0
        shards[-1].append((tensor, start))
        shard_end = start + size
    for index, placed in enumerate(shards):
        location = f"{target.name}.data{index}"
        with open(target.parent / location, "wb") as handle:
            for tensor, start in placed:
                handle.seek(start)
                handle.write(tensor.raw_data)
                set_external_data(tensor, location=location, offset=start, length=len(tensor.raw_data))
                tensor.data_location = onnx.TensorProto.EXTERNAL
                tensor.ClearField("raw_data")
    onnx.save_model(model, str(target))


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1 << 24), b""):
            digest.update(block)
    return digest.hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--input-dir", type=Path, required=True)
    parser.add_argument("--output-dir", type=Path, required=True)
    arguments = parser.parse_args()

    output = arguments.output_dir
    output.mkdir(parents=True, exist_ok=True)
    if any(output.iterdir()):
        raise SystemExit(f"{output} is not empty: the manifest lists every file in it")
    scratch = output / "unsharded"
    scratch.mkdir(exist_ok=True)

    quantize(arguments.input_dir / "encoder.onnx", scratch / "encoder.int8.onnx", external_data=True)
    write_sharded(scratch / "encoder.int8.onnx", output / "encoder.int8.onnx")
    quantize(arguments.input_dir / "decoder.onnx", output / "decoder.int8.onnx", external_data=False)
    shutil.copyfile(arguments.input_dir / "tokens.txt", output / "tokens.txt")
    shutil.rmtree(scratch)

    onnx.checker.check_model(str(output / "encoder.int8.onnx"))
    onnx.checker.check_model(str(output / "decoder.int8.onnx"))

    files = sorted(path for path in output.iterdir() if path.name not in ("manifest.json", "SHA256SUMS"))
    entries = [{"name": path.name, "bytes": path.stat().st_size, "sha256": sha256(path)} for path in files]
    (output / "manifest.json").write_text(json.dumps({"files": entries}, indent=2) + "\n")
    (output / "SHA256SUMS").write_text("".join(f"{entry['sha256']}  {entry['name']}\n" for entry in entries))
    for entry in entries:
        print(f"{entry['bytes']:>14,}  {entry['sha256']}  {entry['name']}")


if __name__ == "__main__":
    main()
