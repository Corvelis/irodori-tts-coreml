"""Export Irodori v5 conditions to Core ML and duration weights for Accelerate."""

import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile

import numpy as np


REFERENCE_PATCHES = 188


def trace(args):
    import torch
    from torch import nn
    from torch.nn import functional as F

    sys.path.insert(0, str(args.upstream))
    from irodori_tts.checkpoint import build_model, load_checkpoint, load_tokenizer
    from irodori_tts.layers import precompute_freqs_cis
    from irodori_tts.model import _prepend_masked_mean_token

    class Projections(nn.Module):
        def __init__(self, model, name):
            super().__init__()
            self.keys = nn.ModuleList([getattr(block.attention, "wk_" + name) for block in model.blocks])
            self.values = nn.ModuleList([getattr(block.attention, "wv_" + name) for block in model.blocks])
            self.norms = nn.ModuleList([block.attention.k_norm for block in model.blocks])

        def forward(self, state):
            keys, values = [], []
            for key, value, norm in zip(self.keys, self.values, self.norms):
                keys.append(norm(key(state).unflatten(-1, (20, 64))).transpose(1, 2))
                values.append(value(state).unflatten(-1, (20, 64)).transpose(1, 2))
            return torch.cat(keys), torch.cat(values)

    class TextCondition(nn.Module):
        def __init__(self, backbone, projector, norm, projections):
            super().__init__()
            self.input_norm = backbone.embeddings.norm
            self.layers = backbone.layers
            self.final_norm = backbone.final_norm
            self.projector = projector
            self.condition_norm = norm
            self.projections = projections
            positions = torch.arange(args.text_slots)[None, :]
            hidden = torch.zeros(1, args.text_slots, backbone.config.hidden_size)
            for kind in ("full_attention", "sliding_attention"):
                cos, sin = backbone.rotary_emb(hidden, positions, kind)
                self.register_buffer(kind + "_cos", cos)
                self.register_buffer(kind + "_sin", sin)
            assert backbone.config.sliding_window >= args.text_slots
            backbone.config._attn_implementation = "eager"

        def forward(self, embeddings, mask):
            hidden = self.input_norm(embeddings)
            attention_mask = (1 - mask[:, None, None, :]) * -10000
            for layer in self.layers:
                position = (getattr(self, layer.attention_type + "_cos"), getattr(self, layer.attention_type + "_sin"))
                hidden = layer(hidden, attention_mask=attention_mask, position_embeddings=position)
            mask = mask[:, :, None]
            hidden = self.final_norm(hidden) * mask
            project = self.projector
            residual = project.residual_down(F.silu(project.residual_up(project.residual_norm(hidden))))
            state = self.condition_norm((project.projector(hidden) + residual) * mask)
            keys, values = self.projections(state)
            return state, keys, values

    class SpeakerCondition(nn.Module):
        def __init__(self, model):
            super().__init__()
            self.encoder = model.speaker_encoder
            self.norm = model.speaker_norm
            self.projections = Projections(model, "speaker")
            frequency = precompute_freqs_cis(64, REFERENCE_PATCHES)
            self.register_buffer("cosine", frequency.real[None, :, None, :])
            self.register_buffer("sine", frequency.imag[None, :, None, :])

        def rotate(self, state):
            even, odd = state[..., 0::2], state[..., 1::2]
            return torch.stack((even * self.cosine - odd * self.sine,
                                even * self.sine + odd * self.cosine), dim=-1).flatten(-2)

        def forward(self, patches, mask):
            flags = mask[:, :, None]
            hidden = self.encoder.in_proj(patches) / 6 * flags
            bias = (1 - mask[:, None, None, :]) * -10000
            for block in self.encoder.blocks:
                h = block.attention_norm(hidden)
                attention = block.attention
                q = self.rotate(attention.q_norm(attention.wq(h).unflatten(-1, (12, 64)))).transpose(1, 2)
                k = self.rotate(attention.k_norm(attention.wk(h).unflatten(-1, (12, 64)))).transpose(1, 2)
                v = attention.wv(h).unflatten(-1, (12, 64)).transpose(1, 2)
                attended = (((q / 8) @ k.transpose(-1, -2) + bias).softmax(-1) @ v).transpose(1, 2).flatten(-2)
                hidden = hidden + attention.wo(attended * attention.gate(h).sigmoid())
                hidden = (hidden + block.mlp(block.mlp_norm(hidden))) * flags
            state = self.norm(hidden) * flags
            mean = state.sum(1, keepdim=True) / torch.maximum(flags.sum(1, keepdim=True), torch.ones_like(flags[:, :1]))
            keys, values = self.projections(torch.cat((mean, state), dim=1))
            return mean.squeeze(1), keys, values

    def save(name, module, inputs, labels):
        if args.component is not None and args.component != name:
            return
        arrays = {label: list(input_.shape) for label, input_ in zip(labels, inputs)}
        (args.intermediate / f"{name}.json").write_text(json.dumps(arrays) + "\n")
        torch.jit.trace(module.eval(), inputs, check_trace=False).save(str(args.intermediate / f"{name}.pt"))
        print(f"Traced {name}", flush=True)

    torch.manual_seed(19)
    torch.set_num_threads(4)
    args.intermediate.mkdir(parents=True, exist_ok=True)
    args.models.mkdir(parents=True, exist_ok=True)
    with torch.inference_mode():
        model = build_model(load_checkpoint(str(args.checkpoint))).eval()
        tokenizer = load_tokenizer(str(args.checkpoint), model.cfg)
        for name, backbone, projector, norm, prompt in (
            ("text", model.pretrained_text_backbone, model.text_encoder, model.text_norm, "こんにちは。今日は散歩に行きましょう。"),
            ("style", model.pretrained_caption_backbone, model.style_encoder, model.style_norm, "Style: 落ち着いた、やさしい話し方。"),
        ):
            if args.component not in (None, name + "-condition"):
                continue
            ids = tokenizer.encode(prompt)
            padded = F.pad(ids, (0, args.text_slots - ids.numel()), value=tokenizer.pad_token_id)[None, :]
            mask = torch.arange(args.text_slots)[None, :] < ids.numel()
            table = backbone.backbone.embeddings.tok_embeddings.weight
            table.detach().numpy().astype("<f2").tofile(args.models / f"{name}-embeddings.f2")
            embedding = table[padded].contiguous()
            reference = norm(model._encode_tokens(projector, backbone, padded, mask))
            projections = Projections(model, name)
            expected_k, expected_v = projections(reference)
            module = TextCondition(backbone.backbone, projector, norm, projections)
            for actual, expected in zip(module(embedding, mask.float()), (reference, expected_k, expected_v)):
                torch.testing.assert_close(actual, expected, rtol=0.001, atol=0.0002)
            save(name + "-condition", module, (embedding, mask.float()), ("embeddings", "mask"))

        if args.component in (None, "speaker-condition"):
            patches = torch.randn(1, REFERENCE_PATCHES, 128) * 0.25
            mask = torch.arange(REFERENCE_PATCHES)[None, :] < 19
            official_states, _ = _prepend_masked_mean_token(model.speaker_norm(model.speaker_encoder(patches, mask)), mask)
            speaker = SpeakerCondition(model)
            expected_k, expected_v = speaker.projections(official_states)
            for actual, expected in zip(speaker(patches, mask.float()), (official_states[:, 0], expected_k, expected_v)):
                torch.testing.assert_close(actual, expected, rtol=0.001, atol=0.0002)
            save("speaker-condition", speaker, (patches, mask.float()), ("patches", "mask"))


def convert(args):
    import coremltools as ct

    for name in ("text-condition", "style-condition", "speaker-condition"):
        if args.component is not None and args.component != name:
            continue
        trace_file = args.intermediate / f"{name}.pt"
        if not trace_file.exists() and (args.models / f"{name}.mlmodelc" / "coremldata.bin").is_file():
            continue
        shapes = json.loads((args.intermediate / f"{name}.json").read_text())
        # Core ML reserves the bare name "state" when compiling an ML Program.
        spec = ("state_workaround", "keys", "values")
        model = ct.convert(
            str(trace_file),
            inputs=[ct.TensorType(name=label, shape=shape, dtype=np.float16) for label, shape in shapes.items()],
            outputs=[ct.TensorType(name=label, dtype=np.float16) for label in spec],
            minimum_deployment_target=ct.target.iOS18,
            compute_precision=ct.precision.FLOAT16, compute_units=ct.ComputeUnit.CPU_AND_GPU,
            skip_model_load=True,
        )
        package = args.intermediate / f"{name}.mlpackage"
        model.save(str(package))
        subprocess.run(["xcrun", "coremlcompiler", "compile", str(package), str(args.models),
                        "--platform", "iOS", "--deployment-target", "18.0"], check=True)
        trace_file.unlink()


def merge_text(args):
    import coremltools as ct

    args.models.mkdir(parents=True, exist_ok=True)
    descriptor = ct.utils.MultiFunctionDescriptor()
    descriptor.add_function(str(args.package32), "main", "main")
    descriptor.add_function(str(args.package64), "main", "text64")
    descriptor.default_function_name = "main"
    with tempfile.TemporaryDirectory(prefix="text-shapes-", dir=args.models.parent) as temporary:
        combined = Path(temporary) / "text-condition.mlpackage"
        ct.utils.save_multifunction(descriptor, str(combined))
        subprocess.run(["xcrun", "coremlcompiler", "compile", str(combined), str(args.models),
                        "--platform", "iOS", "--deployment-target", "18.0"], check=True)
    manifest = args.models / "manifest.json"
    if manifest.is_file():
        metadata = json.loads(manifest.read_text())
        metadata["textTokenCapacity"] = 64
        temp = manifest.with_suffix(".json.tmp")
        temp.write_text(json.dumps(metadata, indent=2) + "\n")
        temp.replace(manifest)


def export_duration(args):
    from safetensors import safe_open

    tensors = [("null_speaker", (768,)), ("token_input_proj.weight", (1024, 512)), ("token_input_proj.bias", (1024,))]
    for block in range(3):
        prefix = f"token_blocks.{block}."
        tensors.extend((prefix + name, shape) for name, shape in (
            ("norm.weight", (1024,)), ("modulation.weight", (3072, 768)), ("modulation.bias", (3072,)),
            ("style_modulation.weight", (3072, 512)), ("mlp.w1.weight", (1024, 1024)),
            ("mlp.w3.weight", (1024, 1024)), ("mlp.w2.weight", (1024, 1024)),
        ))
    tensors.extend((("token_out_norm.weight", (1024,)), ("token_out_proj.weight", (1, 1024)), ("token_out_proj.bias", (1,))))
    args.models.mkdir(parents=True, exist_ok=True)
    temporary = args.models / ".duration-weights.f32"
    try:
        with safe_open(str(args.checkpoint), framework="np") as checkpoint, temporary.open("wb") as output:
            for name, shape in tensors:
                values = checkpoint.get_tensor("duration_predictor." + name)
                if values.shape != shape:
                    raise ValueError(f"Unexpected duration tensor shape: {name} {values.shape}")
                values.astype("<f4", copy=False).tofile(output)
        temporary.replace(args.models / "duration-weights.f32")
    finally:
        temporary.unlink(missing_ok=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("phase", choices=("trace", "convert", "duration", "merge-text"))
    parser.add_argument("--upstream", type=Path)
    parser.add_argument("--checkpoint", type=Path)
    parser.add_argument("--component", choices=("text-condition", "style-condition", "speaker-condition"))
    parser.add_argument("--text-slots", type=int, choices=(32, 64), default=32)
    parser.add_argument("--package32", type=Path)
    parser.add_argument("--package64", type=Path)
    parser.add_argument("--intermediate", type=Path)
    parser.add_argument("--models", type=Path, required=True)
    options = parser.parse_args()
    if options.phase in ("trace", "convert") and options.intermediate is None:
        parser.error("--intermediate is required when tracing or converting")
    if options.phase in ("trace", "duration") and options.checkpoint is None:
        parser.error("--checkpoint is required when reading weights")
    if options.phase == "trace" and options.upstream is None:
        parser.error("--upstream is required when tracing")
    if options.phase == "trace" and options.text_slots == 64 and options.component != "text-condition":
        parser.error("--text-slots 64 requires --component text-condition")
    if options.phase == "merge-text" and (options.package32 is None or options.package64 is None):
        parser.error("--package32 and --package64 are required when merging")
    {"trace": trace, "convert": convert, "duration": export_duration, "merge-text": merge_text}[options.phase](options)
