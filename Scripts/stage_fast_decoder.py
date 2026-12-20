"""Stage a standalone decoder repository from the two compiled ANE graphs. No network access."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil

ROOT = Path(__file__).resolve().parents[1]
GRAPHS = {"ane": ("ANE64", "ANE128")}
FILES = ("coremldata.bin", "model.mil", "metadata.json", "weights/weight.bin")
LICENSES = ("FastDecoder-NOTICE.txt", "MIT.txt", "Apache-2.0.txt", "Descript-MIT.txt")


def stage(source, output):
    output.mkdir(parents=True, exist_ok=False)
    index = {}
    for variant, names in GRAPHS.items():
        entries = []
        for name in names:
            for item in FILES:
                rel = f"{name}.mlmodelc/{item}"
                src = source / rel
                if not src.is_file() or src.is_symlink():
                    raise ValueError(rel)
                dest = output / variant / rel
                dest.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(src, dest)
                entries.append(dict(path=rel, bytes=dest.stat().st_size,
                                    sha256=hashlib.sha256(dest.read_bytes()).hexdigest()))
        for name in LICENSES:
            rel = "LICENSES/" + name
            dest = output / variant / rel
            dest.parent.mkdir(exist_ok=True)
            shutil.copyfile(ROOT / rel, dest)
            entries.append(dict(path=rel, bytes=dest.stat().st_size,
                                sha256=hashlib.sha256(dest.read_bytes()).hexdigest()))
        index[variant] = entries
        print(variant, sum(e["bytes"] for e in entries))
    for name in LICENSES:
        dest = output / "LICENSES" / name
        dest.parent.mkdir(exist_ok=True)
        shutil.copyfile(ROOT / "LICENSES" / name, dest)
    shutil.copyfile(output / "LICENSES/FastDecoder-NOTICE.txt", output / "NOTICE")
    shutil.copyfile(output / "LICENSES/MIT.txt", output / "LICENSE")
    (output / "DecoderFiles.json").write_text(json.dumps(index, indent=2, sort_keys=True) + "\n")
    (output / "provenance.json").write_text(json.dumps(dict(
        model="Aratako/Semantic-DACVAE-Japanese-32dim-Fast-Decoder",
        revision="07a777cadedefe89c69a542abf3299b9f90e98c0",
        weights_sha256="32a47bc08975f17a62d1b706f55b1d1971d0cd8df23670a16d12c76c07bce032",
        license="MIT", sample_rate=24000, conversion={"ane": "scaled FP16"},
        manifest="DecoderFiles.json"), indent=2) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiled", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    stage(args.compiled, args.output)
    pinned = ROOT / "Sources/IrodoriTTSV5/DecoderFiles.json"
    if (args.output / "DecoderFiles.json").read_bytes() != pinned.read_bytes():
        raise SystemExit("Files differ from the package index. Review the staged files before updating the pin.")
