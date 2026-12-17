# Irodori TTS v5 for Core ML

iPhoneとApple Silicon Macで、日本語の音声を端末内で合成できます。最初にモデルを取得すると、機内モードでも使えます。ささやきなどのタグ、話し方の指定、参照音声、seedに対応しています。

**初めてなら DeNA PDD2（約1.46 GB）がおすすめです。** 2ステップで48 kHzの音声を生成します。Small MFを別途取得する必要はありません。従来のSmall MFも引き続き利用できます。

[サンプルアプリの使い方](docs/V5.md) · [English](docs/V5.en.md) · [PDD2 モデル](https://huggingface.co/AILogDev/Irodori-TTS-v5-Small-PDD-CoreML) · [Small MF モデル](https://huggingface.co/AILogDev/Irodori-TTS-v5-Small-MF-CoreML)

**対応環境**　iOS 18以降のiPhone／macOS 15以降のApple Silicon Mac

<!-- v5-demo:ja -->
**Small MFを使ったiPhoneでの音声合成デモ（1分1秒・音声あり）**

https://github.com/user-attachments/assets/53433ba9-b82a-4567-9c21-b39d7910ffcd

機内モードのiPhoneで、通常の読み上げとささやきを聴き比べます。作った声で別の文章を読み上げる様子もご覧ください。
<!-- /v5-demo -->

## サンプルアプリを試す

1. [v5のソース（v0.4.0）](https://github.com/Corvelis/irodori-tts-coreml/releases/tag/v0.4.0)を入手し、Xcodeで `Examples/IrodoriV5Trial.xcodeproj` を開きます。`IrodoriV5Trial` を選び、Macまたは接続したiPhoneで実行します。iPhoneの署名設定は[起動手順](docs/V5.md#起動する)を参照してください。
2. **モデル** タブで **PDD2 をダウンロード** を押します。初回準備用に、取得量とは別に空き容量を確保してください。Small MFは **その他のモデル** から選べます。
3. **合成** タブで文章を入力して **合成** を押します。完成した音声は自動で再生され、RTFとピークRAMが表示されます。

[タグの使い方](docs/V5.md#合成する) · [参照音声を使う](docs/V5.md#参照音声を使う) · [モデルを切り替える・削除する](docs/V5.md#モデルを管理する)

## iPhone 17 Pro での測定例

PDD2の省メモリ設定で、アプリ再起動後に文章を毎回変えて測定しました。

| 入力の仕方 | 平均合成時間 | 合算RTF |
|---|---:|---:|
| 短文中心、200 ms間隔 | 68.4 ms | 0.0256 |
| 同じ文セットを続けて合成 | 39.8 ms | 0.0149 |
| 長文と短文を混ぜて合成 | 134.6 ms | 0.0168 |

事前ロード後の計112回で、文章変更による追加ロードは0回でした。ピークRAMは約994 MiBです。参照音声と話し方は未指定です。RTFは合成時間の合計を生成音声の総秒数で割った値で、初回準備や保存、再生は含みません。初回は別途モデルの準備時間と空き容量が必要です。

[省メモリ設定と手動配置](docs/PDD2-local.md) · [PDD2の出典](LICENSES/PDD2-NOTICE.txt)

## Swift Packageを使う

Xcodeの **File → Add Package Dependencies…** で `https://github.com/Corvelis/irodori-tts-coreml.git` を追加します。**Exact Version** に `0.4.0` を指定し、アプリのtargetに **IrodoriTTSV5** を追加します。

[モデル取得からWAV保存までのSwiftコード例](docs/V5.md#swift-package)

## ライセンス

このプロジェクトはコミュニティによるCore ML移植です。SDKとサンプルの新規部分はApache-2.0です。他の人の声を再現するには本人の明示的な同意が必要です。無断のなりすましや、人を欺く目的での利用、誤情報の拡散は禁止です。

**モデル** または **参照音声** タブから **利用条件とライセンス** を開くと、モデルの取得前でもオフラインで条文を読めます。

[部品ごとの条件](docs/LICENSE_REVIEW.md) · [コードのライセンス](LICENSE) · [モデルのライセンスと出典](Distribution/V5/NOTICE) · [元モデルの利用条件](https://huggingface.co/Aratako/Irodori-TTS-v5-Small-MF)

## v4.1を使う方へ

Irodori TTS v4.1 Small MFのサンプルとSwift SDKは、v0.2.0のガイドから使い始められます。[v4.1の使い方](https://github.com/Corvelis/irodori-tts-coreml/blob/v0.2.0/README.md) · [v4.1のモデル](https://huggingface.co/AILogDev/Irodori-TTS-v4.1-Small-MF-CoreML)
