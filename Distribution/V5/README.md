---
license: other
license_name: mit-and-apache-2.0
license_link: NOTICE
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

Irodori TTS v5 Small MFをCore MLに変換したコミュニティ版です。iOS 18以降のiPhoneとmacOS 15以降のApple Silicon Macで動作するSwift Packageとサンプルアプリを用意しています。

| フォルダー | 内容 | 目安 |
| --- | --- | --- |
| int8/ | DiTと本文・話し方・参照音声の条件エンコーダーを重みのみINT8で圧縮 | 約1.46 GiB |
| fp16/ | 比較用のFP16モデル | 約2.23 GiB |

[コードとサンプルアプリ](https://github.com/Corvelis/irodori-tts-coreml)の IrodoriTTSV5 製品に対応します。「モデル」で希望する版を取得してください。distribution.json はファイル単位の容量とSHA-256を記録します。アプリは各ファイルを検証し、同一の重みをハードリンクで共有してからモデルを利用可能にします。ダウンロードに必要な正確なバイト数は [release.json](release.json) に記載しています。

使用するモデルは v0.1.0 のリビジョンを指定します。日本語の読み上げ、タグによる部分的な話し方の変更、Style caption、参照音声が使えます。本文が処理枠を超える場合は区間ごとに合成して連結します。

iPhone 17 ProのINT8版で、事前ロード後の実測例は通常音声でRTF 0.049・ピーク450 MiB、ささやきでRTF 0.057・ピーク448 MiBでした。RTFは合成時間を音声の長さで割った値です。処理時間とメモリは入力、参照音声、実行するCore MLの形状、端末によって変わります。

出典と変換内容は [provenance.json](provenance.json)、部品別ライセンスは [NOTICE](NOTICE) と LICENSES/ に記載しています。利用許可のある参照音声を使用してください。[元モデルと利用条件](https://huggingface.co/Aratako/Irodori-TTS-v5-Small-MF)

## English

Community Core ML conversion of Irodori TTS v5 Small MF. Use the IrodoriTTSV5 Swift Package or the sample for iPhone (iOS 18+) and Apple Silicon Mac (macOS 15+). Select INT8 or FP16 from the app's Models tab. The installer verifies SHA-256 digests and reconstructs shared weights before the model can be used. See [provenance.json](provenance.json) and [NOTICE](NOTICE) for sources and component licenses.
