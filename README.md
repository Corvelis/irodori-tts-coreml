# Irodori TTS v5 Small MF Core ML

iPhoneとMacで、日本語の音声を端末内で生成できます。ささやきなどのタグ、話し方の指定、参照音声に対応しています。

**対応環境**　iOS 18以降のiPhone／macOS 15以降のApple Silicon Mac

[English](docs/V5.en.md) · [Hugging Face モデル](https://huggingface.co/AILogDev/Irodori-TTS-v5-Small-MF-CoreML)

<!-- v5-demo:ja -->
**iPhoneでの音声合成デモ（1分1秒・音声あり）**

https://github.com/user-attachments/assets/53433ba9-b82a-4567-9c21-b39d7910ffcd

機内モードのiPhoneで、通常の読み上げとささやきを聴き比べます。作った声で別の文章を読み上げる様子もご覧ください。
<!-- /v5-demo -->

## サンプルアプリを試す

1. [v5のソース（v0.3.1）](https://github.com/Corvelis/irodori-tts-coreml/releases/tag/v0.3.1)を入手し、Xcodeで `Examples/IrodoriV5Trial.xcodeproj` を開きます。`IrodoriV5Trial` を選び、Macまたは接続したiPhoneで実行します。iPhoneの署名設定は[起動手順](docs/V5.md#起動する)を参照してください。
2. アプリの **モデル** タブで **INT8** の **Hugging Faceからダウンロード** を押します。取得する容量は約1.46 GiBです。
3. **合成** タブで文章を入力して **合成** を押します。完成した音声は自動で再生され、RTFとピークRAMが表示されます。

[タグの使い方](docs/V5.md#合成する) · [参照音声を使う](docs/V5.md#参照音声を使う) · [モデルを切り替える・削除する](docs/V5.md#モデルを管理する)

## Swift Packageを使う

Xcodeの **File → Add Package Dependencies…** で `https://github.com/Corvelis/irodori-tts-coreml.git` を追加します。**Exact Version** に `0.3.1` を指定し、アプリのtargetに **IrodoriTTSV5** を追加します。

[モデル取得からWAV保存までのSwiftコード例](docs/V5.md#swift-package)

## ライセンス

このプロジェクトはコミュニティによるCore ML移植です。SDKとサンプルの新規部分はApache-2.0です。他の人の声を再現するには本人の明示的な同意が必要です。無断のなりすましや、人を欺く目的での利用、誤情報の拡散は禁止です。

**モデル** または **参照音声** タブから **利用条件とライセンス** を開くと、モデルの取得前でもオフラインで条文を読めます。

[部品ごとの条件](docs/LICENSE_REVIEW.md) · [コードのライセンス](LICENSE) · [モデルのライセンスと出典](Distribution/V5/NOTICE) · [元モデルの利用条件](https://huggingface.co/Aratako/Irodori-TTS-v5-Small-MF)

## v4.1を使う方へ

Irodori TTS v4.1 Small MFのサンプルとSwift SDKは、v0.2.0のガイドから使い始められます。[v4.1の使い方](https://github.com/Corvelis/irodori-tts-coreml/blob/v0.2.0/README.md) · [v4.1のモデル](https://huggingface.co/AILogDev/Irodori-TTS-v4.1-Small-MF-CoreML)
