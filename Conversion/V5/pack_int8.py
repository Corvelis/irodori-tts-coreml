"""Build the standalone v5 Small MF weight-INT8 trial without modifying FP16."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory
from types import SimpleNamespace

from prepare_render_models import DIT_FUNCTIONS, compile_package


CONDITIONS = ("text-condition", "style-condition", "speaker-condition")
DIT_NAMES = tuple(name for _, _, name in DIT_FUNCTIONS)
SHORT_PLANS = ((64, 96, "dit-f64k96"), (128, 32, "dit-f128k32"))
WEIGHT = Path("weights/weight.bin")


def export_short_plan(model, frames, context, name, output, temp):
    """Specialize only the v5 128x96 graph, retaining the same quantized blobs."""
    import coremltools as ct

    spec = model.get_spec()
    inputs = {item.name: list(item.type.multiArrayType.shape) for item in spec.description.input}
    if inputs.get("noise") != [1, 128, 32] or inputs.get("keys") != [12, 20, 96, 64]:
        raise ValueError("Expected the v5 128x96 DiT graph")
    dims = {128: frames, 96: context, 224: frames + context}

    def resize(values):
        for index, size in enumerate(values):
            if size in dims:
                values[index] = dims[size]

    def resize_type(t):
        for dim in t.tensorType.dimensions:
            if dim.constant.size in dims:
                dim.constant.size = dims[dim.constant.size]

    def resize_constant(value):
        resize_type(value.type)
        # Only reshape vectors and slice ends depend on sequence length.
        values = value.immediateValue.tensor.ints.values
        if any(x in dims for x in values):
            if not (list(values) in ([1, 128, 1280], [1, 10, 128, 64], [1, 128, 20, 64])
                    or (len(values) == 4 and list(values[1:]) == [20, 96, 64])):
                raise ValueError(f"Unexpected DiT shape constant {list(values)}")
            resize(values)

    for item in [*spec.description.input, *spec.description.output]:
        resize(item.type.multiArrayType.shape)
    function = spec.mlProgram.functions["main"]
    for argument in function.inputs:
        resize_type(argument.type)
    for block in function.block_specializations.values():
        for op in block.operations:
            for out in op.outputs:
                resize_type(out.type)
            for value in op.attributes.values():
                resize_constant(value)
            for binding in op.inputs.values():
                for arg in binding.arguments:
                    if arg.HasField("value"):
                        resize_constant(arg.value)
    with TemporaryDirectory(dir=temp) as scratch:
        package = Path(scratch) / f"{name}.mlpackage"
        ct.utils.save_spec(spec, str(package), weights_dir=model.weights_dir)
        compile_package(package, output)


def quantize_dit(source: Path, name: str, output: Path, temp: Path):
    import coremltools as ct

    # Use one policy for *all* shapes, including the two 1280 x 32 projections.
    # Different thresholds for compact and wide models prevent weight sharing.
    optimize = ct.optimize.coreml
    config = optimize.OptimizationConfig(global_config=optimize.OpLinearQuantizerConfig(
        mode="linear_symmetric", dtype="int8", granularity="per_channel", weight_threshold=2048,
    ))
    model = ct.models.MLModel(str(source), skip_model_load=True)
    with TemporaryDirectory(dir=temp) as scratch:
        package = Path(scratch) / f"{name}.mlpackage"
        quantized = optimize.linear_quantize_weights(model, config)
        if name == "dit":
            for frames, context, variant in SHORT_PLANS:
                export_short_plan(quantized, frames, context, variant, output, temp)
        quantized.save(str(package))
        compile_package(package, output)


def quantize_conditions(args, output: Path, temp: Path):
    from export_conditions import merge_text
    from quantize_conditions import quantize

    with TemporaryDirectory(dir=temp) as scratch:
        for name in CONDITIONS:
            package = Path(scratch) / f"{name}.mlpackage"
            quantize(args.conditions / package.name, package, mlp_only=False)
            if name == "text-condition":
                wide = Path(scratch) / "text64.mlpackage"
                quantize(args.text64, wide, mlp_only=False)
                merge_text(SimpleNamespace(package32=package, package64=wide, models=output))
                shutil.rmtree(wide)
            else:
                compile_package(package, output)
            shutil.rmtree(package)


def sha256(path: Path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def clone(source, target):
    # APFS clones leave both the existing app and benchmark inputs independent.
    if subprocess.run(["/bin/cp", "-c", source, target], stderr=subprocess.DEVNULL).returncode:
        shutil.copy2(source, target)


def verify_model(directory: Path):
    metadata = json.loads((directory / "metadata.json").read_text())[0]
    functions = metadata.get("functions") or [metadata]
    if any("Int8" not in f["storagePrecision"] for f in functions):
        raise ValueError(f"Missing INT8 weights in {directory.name}")
    if directory.name == "text-condition.mlmodelc":
        widths = {f["name"]: json.loads(f["inputSchema"][0]["shape"])[1] for f in functions}
        if widths != {"main": 32, "text64": 64}:
            raise ValueError(f"Unexpected text functions: {widths}")
    if not (directory / WEIGHT).is_file() or not (directory / "coremldata.bin").is_file():
        raise ValueError(f"Incomplete model: {directory.name}")
    return {entry["name"]: json.loads(entry["shape"]) for entry in metadata["inputSchema"]}


def pack(args, output: Path, temp: Path):
    manifest = json.loads((args.base / "manifest.json").read_text())
    shapes = [(f["frames"], f["context"], f["name"]) for f in manifest["ditFunctions"]]
    if (manifest["version"] != 2 or manifest["sampleRate"] != 48000
            or tuple(shapes) != DIT_FUNCTIONS or manifest.get("textTokenCapacity") != 64):
        raise ValueError("Expected the 32/64-token Small MF v2 base")
    replace = {f"{name}.mlmodelc" for name in CONDITIONS + DIT_NAMES}
    output.mkdir()
    for entry in args.base.iterdir():
        if entry.name == "manifest.json" or entry.name in replace or entry.name.startswith("."):
            continue
        if entry.is_dir():
            shutil.copytree(entry, output / entry.name, copy_function=clone)
        else:
            clone(entry, output / entry.name)

    verify_shapes = list(DIT_FUNCTIONS)
    if args.compiled:
        for shape in SHORT_PLANS:
            if (args.compiled / f"{shape[2]}.mlmodelc").is_dir():
                replace.add(f"{shape[2]}.mlmodelc")
                verify_shapes.append(shape)
        for name in replace:
            shutil.copytree(args.compiled / name, output / name, copy_function=clone)
    else:
        quantize_conditions(args, output, temp)
        verify_shapes.extend(SHORT_PLANS)
        for frames, context, name in DIT_FUNCTIONS:
            source = args.compact if context == 96 else args.render / f"dit-{frames}x{context}/dit-fp16.mlpackage"
            quantize_dit(source, name, output, temp)
    for name in CONDITIONS:
        verify_model(output / f"{name}.mlmodelc")

    common = output / "dit.mlmodelc" / WEIGHT
    digest = sha256(common)
    for frames, context, name in verify_shapes:
        directory = output / f"{name}.mlmodelc"
        inputs = verify_model(directory)
        weight = directory / WEIGHT
        if inputs["noise"] != [1, frames, 32] or inputs["keys"] != [12, 20, context, 64]:
            raise ValueError(f"Unexpected DiT shape for {name}")
        if name != "dit":
            if sha256(weight) != digest:
                raise ValueError(f"{name} weights differ from compact DiT")
            weight.unlink()
            if not args.transfer:
                os.link(common, weight)
    # The decoder already uses identical weights for its different input sizes.
    seen = {}
    for weight in output.glob("decoder_stage_[23]_*.mlmodelc/weights/weight.bin"):
        original = seen.setdefault(sha256(weight), weight)
        if original != weight:
            weight.unlink()
            os.link(original, weight)
    manifest.update(weightFormat="int8", sharedDiTSHA256=digest)
    (output / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", type=Path, required=True, help="FP16 Models folder")
    parser.add_argument("--output", type=Path, required=True, help="New Models-INT8 folder")
    parser.add_argument("--compiled", type=Path, help="Reuse the six compiled INT8 components")
    parser.add_argument("--compact", type=Path, help="Compact FP16 DiT .mlpackage")
    parser.add_argument("--render", type=Path, help="Parent of dit-128x256 and dit-256x256")
    parser.add_argument("--conditions", type=Path, help="FP16 condition packages")
    parser.add_argument("--text64", type=Path, help="FP16 text64 .mlpackage")
    parser.add_argument("--transfer", action="store_true", help="Recreate secondary DiT links on the device")
    args = parser.parse_args()
    if not args.compiled and not all((args.compact, args.render, args.conditions, args.text64)):
        parser.error("supply all four FP16 package arguments or --compiled")
    if args.output.exists() or args.base.resolve() in args.output.resolve().parents:
        parser.error("use a new output folder outside the base model")
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(dir=args.output.parent) as scratch:
        staged = Path(scratch) / "models"
        pack(args, staged, Path(scratch))
        staged.rename(args.output)
    sizes = {f.stat().st_ino: f.stat().st_blocks * 512 for f in args.output.rglob("*") if f.is_file()}
    print(f"{args.output}: {sum(sizes.values()):,} bytes ({sum(sizes.values()) / 2**30:.3f} GiB)")


if __name__ == "__main__":
    main()
