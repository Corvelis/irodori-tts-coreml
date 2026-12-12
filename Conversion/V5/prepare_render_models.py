"""Assemble the DiT and DACVAE packages used by the trial app."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


STAGE1_WIDTHS = (13, 16, 24, 28, 32, 48, 64, 94, 96, 114, 128)
DIT_FUNCTIONS = ((128, 96, "dit"), (128, 256, "dit-f128k256"), (256, 256, "dit-f256k256"))


def trace(args):
    sys.path.insert(0, str(args.mac_benchmark.resolve()))
    import full_dit

    full_dit.DESTINATION = args.intermediate / f"dit-{args.frames}x256"
    full_dit.FRAME_SLOTS = args.frames
    full_dit.CONTEXT_SLOTS = 256
    full_dit.main()


def compile_package(package, models):
    subprocess.run(["xcrun", "coremlcompiler", "compile", str(package), str(models),
                    "--platform", "iOS", "--deployment-target", "18.0"], check=True)


def pack_dit(args):
    import coremltools as ct
    import numpy as np

    args.models.mkdir(parents=True, exist_ok=True)
    common_digest = None
    for frames, context, name in DIT_FUNCTIONS:
        if context == 96:
            package = args.mac_benchmark / "full-dit" / "dit-fp16.mlpackage"
        else:
            directory = args.intermediate / f"dit-{frames}x{context}"
            package = directory / "dit-fp16.mlpackage"
            trace_file = directory / "dit.pt"
            if trace_file.is_file() or not package.is_dir():
                shapes = json.loads((directory / "input-shapes.json").read_text())
                model = ct.convert(str(trace_file),
                    inputs=[ct.TensorType(name=label, shape=shape, dtype=np.float16) for label, shape in shapes.items()],
                    outputs=[ct.TensorType(name="velocity", dtype=np.float16)],
                    minimum_deployment_target=ct.target.iOS18, convert_to="mlprogram",
                    compute_precision=ct.precision.FLOAT16, compute_units=ct.ComputeUnit.CPU_AND_NE, skip_model_load=True)
                model.save(str(package))
                trace_file.unlink()
        with tempfile.TemporaryDirectory(prefix="dit-compile-", dir=args.intermediate) as temporary:
            compile_package(package, Path(temporary))
            product = Path(temporary) / (package.stem + ".mlmodelc")
            weights = product / "weights" / "weight.bin"
            with weights.open("rb") as stream:
                digest = hashlib.file_digest(stream, "sha256").digest()
            if common_digest is None:
                common_digest = digest
            else:
                if digest != common_digest:
                    raise RuntimeError(f"{name}: compiled weights differ from the shared DiT weights")
                # TrialModels links these paths to the common weights at startup.
                weights.unlink()
            destination = args.models / f"{name}.mlmodelc"
            if destination.is_dir():
                shutil.rmtree(destination)
            shutil.move(product, destination)
    np.load(args.mac_benchmark / "full-dit" / "step-tables.npy").astype("<f2").tofile(args.models / "step-tables.f2")


def pack(args):
    import coremltools as ct

    pack_dit(args)
    codec_sources = args.v41_models
    compile_package(codec_sources / "dacvae_encode_stats.mlpackage", args.models)
    compile_package(codec_sources / "decoder_stage_0.mlpackage", args.models)
    decoder_dir = args.iphone_benchmark / "decoder-conversion"
    for name in ("decoder_stage_2_2d_fixed_w336", "decoder_stage_2_2d_fixed_w768",
                 "decoder_stage_3_2d_fixed_w1536", "decoder_stage_3_2d_fixed_w3360"):
        compile_package(decoder_dir / (name + ".mlpackage"), args.models)
    compile_package(codec_sources / "decoder_stage_2_2d_fixed_w256.mlpackage", args.models)

    dynamic_stage1 = ct.models.MLModel(str(codec_sources / "decoder_stage_1_2d_w128.mlpackage"), skip_model_load=True)
    stage1_path = args.intermediate / "decoder-stage1.mlpackage"
    ct.utils.materialize_dynamic_shape_mlmodel(dynamic_stage1,
        {f"f{width}": {"stage_input": (1, 1536, 1, width)} for width in STAGE1_WIDTHS}, str(stage1_path))
    compile_package(stage1_path, args.models)

    compile_package(decoder_dir / "decoder_stage_2_2d_fixed_w128.mlpackage", args.models)

    tokenizer = args.mac_benchmark / "full-assets" / "tokenizer" / "tokenizer.json"
    shutil.copyfile(tokenizer, args.models / "tokenizer.json")
    write_manifest(args)


def write_manifest(args):
    metadata = {"version": 2, "sampleRate": 48000, "stage1Widths": STAGE1_WIDTHS,
                "ditFunctions": [{"frames": frames, "context": context, "name": name}
                                 for frames, context, name in DIT_FUNCTIONS]}
    (args.models / "manifest.json").write_text(json.dumps(metadata, indent=2) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("phase", choices=("trace", "pack", "dit"))
    parser.add_argument("--mac-benchmark", type=Path, required=True)
    parser.add_argument("--iphone-benchmark", type=Path)
    parser.add_argument("--v41-models", type=Path)
    parser.add_argument("--intermediate", type=Path, required=True)
    parser.add_argument("--models", type=Path)
    parser.add_argument("--frames", type=int, choices=(128, 256))
    options = parser.parse_args()
    if options.phase == "dit":
        pack_dit(options)
        write_manifest(options)
    else:
        (trace if options.phase == "trace" else pack)(options)
