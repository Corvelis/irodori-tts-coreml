# Third-party notices and model provenance

This is a community Core ML conversion. The source-code license does not replace
the conditions of the checkpoint, tokenizer, audio codec or reference recordings.

| Component | Source and attribution | Declared license / included text |
|---|---|---|
| Irodori TTS v5 Small MF weights | [Aratako/Irodori-TTS-v5-Small-MF](https://huggingface.co/Aratako/Irodori-TTS-v5-Small-MF/tree/add78d8687cf8b99808ca79adf2212e1c3ee2aa6), revision `add78d8687cf8b99808ca79adf2212e1c3ee2aa6` | MIT, [text](LICENSES/MIT.txt) |
| Optional 24 kHz Fast Decoder | [Aratako/Semantic-DACVAE-Japanese-32dim-Fast-Decoder](https://huggingface.co/Aratako/Semantic-DACVAE-Japanese-32dim-Fast-Decoder/tree/07a777cadedefe89c69a542abf3299b9f90e98c0), Copyright (c) 2026 Aratako | [MIT](LICENSES/MIT.txt), [changes and attribution](LICENSES/FastDecoder-NOTICE.txt) |
| Irodori v5 implementation | [Aratako/Irodori-TTS](https://github.com/Aratako/Irodori-TTS/tree/8761685dfca6fa5fd56a4f1db0316f8254a4ee6a), Copyright (c) 2026 Aratako | MIT, [text](LICENSES/MIT.txt) |
| Irodori TTS v4.1 Small MF weights | [Aratako/Irodori-TTS-v4.1-Small-MF](https://huggingface.co/Aratako/Irodori-TTS-v4.1-Small-MF), revision `ccc78f5d480b6e51b69b2d5042a14c4da04fea6e` | MIT, [text](LICENSES/MIT.txt) |
| Irodori implementation and derived conversion modules | [Aratako/Irodori-TTS](https://github.com/Aratako/Irodori-TTS/tree/89f9d8fbd4d51ea019867ee1197725ede1df13c5), Copyright (c) 2026 Aratako | MIT, [text](LICENSES/MIT.txt) |
| Japanese ModernBERT encoder / tokenizer | [sbintuitions/modernbert-ja-310m](https://huggingface.co/sbintuitions/modernbert-ja-310m/tree/77675fc96a7e445e982e2ba90246b816efc74ec6), SB Intuitions and contributors | MIT, [text](LICENSES/ModernBERT-MIT.txt) |
| Japanese semantic DACVAE | [Aratako/Semantic-DACVAE-Japanese-32dim](https://huggingface.co/Aratako/Semantic-DACVAE-Japanese-32dim/tree/47376ee24834d7a05a48ebabfe3cde29b3c5e214), Aratako and contributors | Model card declares MIT; ancestry below still applies |
| v4.1 AudioSeal implementation and watermark generator/detector weights | [facebookresearch/audioseal](https://github.com/facebookresearch/audioseal), [facebook/audioseal](https://huggingface.co/facebook/audioseal/tree/3c19eba53390776cf2cc9ed5f6c9ac67ce72ecba); Copyright (c) Meta Platforms, Inc. and affiliates. | MIT, [text](LICENSES/AudioSeal-MIT.txt) |
| DACVAE implementation | [facebookresearch/dacvae](https://github.com/facebookresearch/dacvae), Copyright (c) Meta Platforms, Inc. and affiliates. All Rights Reserved. | Apache-2.0, [text](LICENSES/Apache-2.0.txt) |
| DACVAE base weights | [facebook/dacvae-watermarked](https://huggingface.co/facebook/dacvae-watermarked/tree/8680102d141858a21bd533543966a2eb2e569f92) | Apache-2.0, [Meta clarification for weights](https://huggingface.co/facebook/dacvae-watermarked/discussions/1); [text](LICENSES/Apache-2.0.txt) |
| Descript DAC architecture | [descriptinc/descript-audio-codec](https://github.com/descriptinc/descript-audio-codec), Copyright (c) 2023-present, Descript | MIT, [text](LICENSES/Descript-MIT.txt) |
| ONNX intermediate conversion | [raratu/Onsei-iOS-Models](https://huggingface.co/raratu/Onsei-iOS-Models/tree/158b33fdb7fe95753922586c76bc8640feafd897) | Inherits the component terms above; immutable input digests are in `Conversion/sources.lock.json` in the code repository |

## V5 sample and model conversion

The v5 sample bundles its license texts and notices independently of model downloads.
See [conversion notes](Distribution/V5/NOTICE) and [source revisions](Distribution/V5/provenance.json).
The Core ML conversion separates conditioning, duration, diffusion and tiled audio decoding.
INT8 applies weight-only quantization to DiT and the text, style and speaker conditioners.
The codec reuses the v4.1 conversion of the Japanese Semantic-DACVAE encoder and decoder.
The separate AudioSeal models listed for v4.1 are not distributed in the v5 model packs.

## V4.1 conversion

The v4.1 runtime uses the ModernBERT tokenizer. No upstream Python environment,
Apple SDK, ONNX Runtime binary, user recording or voice-feature cache is bundled.

The original FP16 conversion uses Core ML ML Programs for inference. DiT uses the
mixed-linear precision policy and four integration steps. Seven auxiliary models
use FP32. Decoder stages 1–3 use the existing FP16 policy with overlapping tiles;
stage 0 remains FP32. Reference statistics use the same Apple libc++ sampling
sequence. The conversion performs no additional quantization or retraining.

## Shared terms and voice use

Meta organization member Matt Le (`lematt1991`) explicitly confirmed on
2025-12-19 that the DACVAE model weights are also Apache-2.0 in the official
[license discussion](https://huggingface.co/facebook/dacvae-watermarked/discussions/1).
The model README still contains a SAM sentence; that stale sentence is recorded
alongside this explicit weights clarification, not silently treated as corrected.
See `docs/LICENSE_REVIEW.md` in the code repository. Preserve Apache-2.0 for the
Meta-derived portions, MIT for the other listed portions, their attribution,
and notices of the Core ML conversion.

Follow the upstream [v5 voice use restrictions](https://huggingface.co/Aratako/Irodori-TTS-v5-Small-MF#ethical-restrictions) or [v4.1 usage conditions and disclaimer](https://huggingface.co/Aratako/Irodori-TTS-v4.1-Small-MF).
Obtain explicit consent before replicating anyone’s voice and permission to use their recordings.
Do not use synthetic speech to deceive people or spread misinformation.
Samples identify their output as synthetic speech. Permission to run a model
does not establish permission to distribute another person's recordings.

Conversion-only dependencies are installed separately. Their licenses include
[coremltools BSD-3-Clause](https://github.com/apple/coremltools/blob/main/LICENSE.txt),
[onnx2torch Apache-2.0](https://github.com/ENOT-AutoDL/onnx2torch/blob/main/LICENSE)
and the respective PyTorch, NumPy, ONNX and Transformers licenses. Those tools
are not redistributed as vendored code or environments in this repository.

## DeNA PDD2

[PDD2](LICENSES/DeNA-PDD2.txt) carries the MIT notice. The [distilled decoder](LICENSES/DeNA-Decoder.txt) includes MIT and Apache-2.0 terms for inherited components. See the [standalone package notices](LICENSES/PDD2-NOTICE.txt), [revisions](LICENSES/PDD2-provenance.json) and [optional local extensions](LICENSES/DeNA-NOTICE.txt).
