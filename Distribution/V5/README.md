---
license: other
license_name: mit-and-apache-2.0
license_link: https://huggingface.co/AILogDev/Irodori-TTS-v5-Small-MF-CoreML/blob/v0.1.0/NOTICE
base_model: Aratako/Irodori-TTS-v5-Small-MF
language: ja
library_name: coreml
pipeline_tag: text-to-speech
tags:
  - coreml
  - ios
  - macos
  - voice-cloning
  - meanflow
---

# Irodori TTS v5 Small MF Core ML

iPhone（iOS 18以降）とApple Silicon Mac（macOS 15以降）で、日本語の音声を端末内で生成するCore MLモデルです。

## 使い方

1. [GitHubのv5 Preview](https://github.com/Corvelis/irodori-tts-coreml/releases/tag/v0.3.0-beta.1)のサンプルアプリをXcodeで起動します。
2. **モデル** タブで **INT8** を選び、**Hugging Faceからダウンロード** を押します。
3. **合成** タブで日本語の文章を入力し、**合成** を押します。ささやきなどのタグや参照音声も使えます。

**事前ロード** で最初の区間を使って準備できます。初回は数十秒かかる場合があります。準備後は文章を変えてそのまま合成できます。

| モデル | ダウンロード容量 | 用途 |
| --- | ---: | --- |
| INT8 | 約1.46 GiB | 初めて使うとき |
| FP16 | 約2.23 GiB | INT8と聴き比べるとき |

[サンプルアプリの使い方](https://github.com/Corvelis/irodori-tts-coreml/blob/v0.3.0-beta.1/docs/V5.md) · [Swift Packageのコード例](https://github.com/Corvelis/irodori-tts-coreml/blob/v0.3.0-beta.1/docs/V5.md#swift-package)

## 速度の目安

iPhone 17 ProのINT8版で、事前ロード後に計測した例です。

| 入力 | RTF | ピークRAM |
| --- | ---: | ---: |
| 通常の読み上げ | 0.049 | 450 MiB |
| ささやき | 0.057 | 448 MiB |

RTFは合成時間を音声の長さで割った値です。速度とメモリ使用量は、端末や文章、参照音声によって変わります。

## バージョンとライセンス

モデルの配布版は `v0.1.0` です。対応するSwift Packageの製品は **IrodoriTTSV5** です。使用許可のある参照音声を使ってください。[モデルの出典](provenance.json) · [部品別ライセンス](NOTICE) · [元モデルの利用条件](https://huggingface.co/Aratako/Irodori-TTS-v5-Small-MF)

## English

A community Core ML conversion of Irodori TTS v5 Small MF for iPhone (iOS 18+) and Apple Silicon Mac (macOS 15+). In the sample app's **モデル** tab, download INT8 (about 1.46 GiB) or FP16 (about 2.23 GiB). Use **合成** to generate speech and **ダウンロード版を削除** to free storage. [Sample app and Swift Package setup](https://github.com/Corvelis/irodori-tts-coreml/blob/v0.3.0-beta.1/docs/V5.en.md)
