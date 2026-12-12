"""Build a separate weight-only INT8 candidate for a v5 condition encoder."""

import argparse
from pathlib import Path

import coremltools as ct


def quantize(source: Path, destination: Path, *, mlp_only: bool) -> None:
    model = ct.models.MLModel(str(source), skip_model_load=True)
    optimize = ct.optimize.coreml
    weights = optimize.OpLinearQuantizerConfig(
        mode="linear_symmetric",
        dtype="int8",
        granularity="per_block",
        block_size=16 if mlp_only else 64,
        weight_threshold=4096,
    )
    if mlp_only:
        config = optimize.OptimizationConfig()
        names = [
            name for name in optimize.get_weights_metadata(model, weight_threshold=100_000)
            if name.startswith("layers_") and "_mlp_" in name
        ]
        if not names:
            raise ValueError("No ModernBERT MLP weights found in the input model")
        for name in names:
            config.set_op_name(name, weights)
    else:
        config = optimize.OptimizationConfig(global_config=weights)
    optimize.linear_quantize_weights(model, config).save(str(destination))


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("source", type=Path)
    cli.add_argument("destination", type=Path)
    cli.add_argument("--mlp-only", action="store_true")
    options = cli.parse_args()
    if options.destination.exists():
        cli.error("destination already exists")
    quantize(options.source, options.destination, mlp_only=options.mlp_only)
