#!/usr/bin/env python3
"""Build a local, self-contained 48 kHz INT8 PDD2 pack from installed trial models."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import tempfile


def sha(path):
    with path.open("rb") as source:
        h = hashlib.sha256()
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            h.update(chunk)
        return h.hexdigest()


def stage(base, extension, dest):
    if os.path.lexists(dest):
        raise FileExistsError(dest)
    pdd = extension / "PDD2"
    data = json.loads((pdd / "manifest.json").read_text())
    if (data["pddSteps"], data["sampleRate"], data["weightFormat"]) != (2, 48000, "int8"):
        raise ValueError("Expected PDD2 INT8 at 48 kHz")
    if sha(pdd / "dit.mlmodelc/weights/weight.bin") != data["sharedDiTSHA256"]:
        raise ValueError("DiT weights do not match manifest")
    dest.parent.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=dest.parent) as tmp:
        out = Path(tmp) / "payload"
        out.mkdir()

        def copy(src, relative, shared=False):
            target = out / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            if src.is_symlink():
                raise ValueError("Unexpected symbolic link")
            if src.is_dir():
                for child in src.rglob("*"):
                    if child.is_symlink():
                        raise ValueError("Unexpected symbolic link")
                if src.suffix == ".mlmodelc":
                    for f in ["model.mil", "coremldata.bin"] + ([] if shared else ["weights/weight.bin"]):
                        if not (src / f).is_file():
                            raise FileNotFoundError(src / f)
                def skip(folder, names):
                    # Recreate these hard links in the destination filesystem on first use.
                    return {"weight.bin"} if shared and Path(folder) == src / "weights" else set()
                shutil.copytree(src, target, ignore=skip)
            else:
                shutil.copy2(src, target)

        for name in ("tokenizer.json", "text-embeddings.f2", "style-embeddings.f2",
                     "duration-weights.f32", "dacvae_encode_stats.mlmodelc"):
            copy(base / name, name)
        for name in ("manifest.json", "step-tables.f2", "dit.mlmodelc", "text-speed.mlmodelc",
                     "style-condition.mlmodelc", "speaker-condition.mlmodelc", "duration-speed.mlmodelc"):
            copy(pdd / name, name)
        for name in ("dit-f64k96.mlmodelc", "dit-f128k256.mlmodelc", "dit-f256k256.mlmodelc"):
            copy(pdd / name, name, shared=True)
        for name in ("wave384.mlmodelc", "exact384.mlmodelc"):
            copy(extension / name, name, shared=name.startswith("exact"))
        for width in (32, 48, 56, 64, 80, 120):
            name = f"PhasePads/pad384f{width}.mlmodelc"
            copy(extension / name, name, shared=width != 48)
        for item in extension.glob("*.txt"):
            if item.name == "NOTICE.txt" or "LICENSE" in item.name:
                copy(item, item.name)
        repo = Path(__file__).resolve().parents[1]
        for name in ("LICENSES", "NOTICE", "THIRD_PARTY_NOTICES.md"):
            copy(repo / name, name)
        size = sum(f.stat().st_size for f in out.rglob("*") if f.is_file())
        out.rename(dest)
        return size


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base", type=Path, help="Models-INT8")
    parser.add_argument("extension", type=Path, help="DeNA with text-speed, duration-speed and PhasePads")
    parser.add_argument("dest", type=Path, help="New Models-PDD2 directory")
    args = parser.parse_args()
    print(f"{stage(args.base, args.extension, args.dest):,} bytes")
