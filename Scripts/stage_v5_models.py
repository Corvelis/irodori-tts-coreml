"""Stage the Hugging Face payload from the tested v5 Small MF model folders."""

import argparse
import ctypes
import hashlib
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]
CODE_RELEASE = "v0.3.0-beta.1"
MODEL_RELEASE = "0.1.0"


def write_json(path, value):
    path.write_text(json.dumps(value, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


def clone(source, target):
    target.parent.mkdir(parents=True, exist_ok=True)
    if sys.platform == "darwin":
        clonefile = ctypes.CDLL(None).clonefile
        if clonefile(os.fsencode(source), os.fsencode(target), 0) == 0:
            return
    shutil.copyfile(source, target)


def stage_variant(source, destination, variant):
    manifest = json.loads((source / "manifest.json").read_bytes())
    if (manifest.get("version"), manifest.get("textTokenCapacity"), manifest.get("weightFormat", "fp16")) != (2, 64, variant):
        raise ValueError(f"Wrong manifest or variant in {source}")
    files, links, digests, weights = [], [], {}, {}
    canonical = Path("dit.mlmodelc/weights/weight.bin")
    if not (source / canonical).is_file():
        raise FileNotFoundError(source / canonical)
    paths = sorted(source.rglob("*"), key=lambda path: (path.relative_to(source) != canonical, path.as_posix()))
    for path in paths:
        relative = path.relative_to(source)
        if any(part.startswith(".") for part in relative.parts):
            continue
        if path.is_symlink():
            raise ValueError(f"Symbolic link in input: {relative}")
        if not path.is_file():
            continue
        if len(relative.parts) == 1 and relative.name not in {
            "manifest.json", "tokenizer.json", "text-embeddings.f2", "style-embeddings.f2",
            "step-tables.f2", "duration-weights.f32",
        }:
            raise ValueError(f"Unexpected model file: {relative}")
        if len(relative.parts) > 1 and not relative.parts[0].endswith(".mlmodelc"):
            raise ValueError(f"Unexpected model directory: {relative}")
        info = path.stat()
        key = (info.st_dev, info.st_ino)
        if key not in digests:
            with path.open("rb") as stream:
                digests[key] = hashlib.file_digest(stream, "sha256").hexdigest()
        digest = digests[key]
        if relative == canonical and variant == "int8" and digest != manifest.get("sharedDiTSHA256"):
            raise ValueError("The INT8 DiT digest differs from the runtime manifest")
        name = relative.as_posix()
        if relative.parts[-2:] == ("weights", "weight.bin"):
            previous = weights.setdefault((digest, info.st_size), name)
            if previous != name:
                links.append({"path": name, "source": previous})
                continue
        clone(path, destination / relative)
        files.append({"path": name, "bytes": info.st_size, "sha256": digest})
    write_json(destination / "distribution.json", {
        "format": "irodori-v5-coreml-distribution-v1",
        "bundleVersion": MODEL_RELEASE,
        "variant": variant,
        "files": files,
        "links": links,
    })
    return {"bytes": sum(file["bytes"] for file in files), "files": len(files), "links": len(links)}


def stage(int8, fp16, output):
    if output.exists():
        raise FileExistsError(output)
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".v5-model-stage-", dir=output.parent) as folder:
        directory = Path(folder) / "payload"
        bundles = {variant: stage_variant(source, directory / variant, variant)
                   for variant, source in (("int8", int8), ("fp16", fp16))}
        notes = ROOT / "Distribution" / "V5"
        for name in ("README.md", "NOTICE", "provenance.json"):
            shutil.copyfile(notes / name, directory / name)
        licenses = directory / "LICENSES"
        licenses.mkdir()
        for name in ("MIT.txt", "ModernBERT-MIT.txt", "Apache-2.0.txt", "Descript-MIT.txt"):
            shutil.copyfile(ROOT / "LICENSES" / name, licenses / name)
        write_json(directory / "release.json", {"bundleVersion": MODEL_RELEASE, "codeRelease": CODE_RELEASE, "bundles": bundles})
        directory.rename(output)
    for variant, data in bundles.items():
        print(f'{variant}: {data["bytes"]:,} bytes, {data["files"]} files, {data["links"]} shared weights')


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--int8", type=Path, required=True)
    parser.add_argument("--fp16", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    stage(args.int8, args.fp16, args.output)
