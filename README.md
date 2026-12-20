# Irodori TTS v5 for Core ML

iPhoneとApple Silicon Macで日本語の音声を合成できます。モデルを一度ダウンロードすれば、オフラインで使えます。声や話し方は、文章に付けるタグ、話し方の指示、参照音声、seedで指定できます。

**対応環境**　iOS 18以降のiPhone／macOS 15以降のApple Silicon Mac

[English](docs/V5.en.md) · [使い方ガイド](docs/V5.md) · [PDD2の実測値](#pdd2の実測値) · [Swift Package](#swift-packageを使う)

> **v0.5.0の新機能**　Small MFとPDD2で、従来の48 kHzに加えて、Aratakoさんの **Fast Decoder（24 kHz）** を選べます。[18秒の実機デモと使い方を見る](#fast-decoder)

## 基本機能のデモ

<!-- v5-demo:ja -->
機内モードのiPhoneで、Small MFの通常の読み上げとささやきを聴き比べます。続いて、生成した声を参照音声にして、別の文章を読み上げます。

**1分1秒・音声あり**

https://github.com/user-attachments/assets/53433ba9-b82a-4567-9c21-b39d7910ffcd

<!-- /v5-demo -->

## サンプルアプリを試す

1. ソースを展開し、Xcodeで `Examples/IrodoriV5Trial.xcodeproj` を開きます。`IrodoriV5Trial` を選び、Macまたは接続したiPhoneで実行します。iPhoneの署名設定は[起動手順](docs/V5.md#起動する)を参照してください。
2. **モデル** タブで、使いたいモデルを1つ選んでダウンロードします。初回の準備には追加の空き容量が必要です。
3. **合成** タブで **MF** または **PDD2** を選びます。MFでは **INT8** と **FP16** を切り替えられます。文章を入力し、**事前ロード** を一度実行してから **合成** を押すと、音声が自動で流れます。**WAV** から保存や共有もできます。

[タグの使い方](docs/V5.md#合成する) · [参照音声を使う](docs/V5.md#参照音声を使う) · [モデルを切り替える・削除する](docs/V5.md#モデルを管理する)

## モデルの比較

| モデル | 合成ステップ数 | 標準出力 | 初回ダウンロード |
|:---|---:|---:|---:|
| [Small MF INT8](https://huggingface.co/AILogDev/Irodori-TTS-v5-Small-MF-CoreML) | 4 | 48 kHz | 約1.57 GB |
| [Small MF FP16](https://huggingface.co/AILogDev/Irodori-TTS-v5-Small-MF-CoreML) | 4 | 48 kHz | 約2.39 GB |
| [DeNA PDD2](https://huggingface.co/AILogDev/Irodori-TTS-v5-Small-PDD-CoreML) | 2 | 48 kHz | 約1.46 GB |

アプリで取得したSmall MF INT8と共通のファイルをすべて再利用できる場合、PDD2の追加ダウンロードは約940 MBです。

## Fast Decoder

[AratakoさんのFast Decoder](https://huggingface.co/Aratako/Semantic-DACVAE-Japanese-32dim-Fast-Decoder) は、音声の特徴量から波形を作る処理を軽くします。出力は **24 kHz** で、標準の **48 kHz** よりも高音域が狭くなります。

1. **モデル** タブで **Fast Decoder をダウンロード** を押します。約38 MBの追加で、Small MF INT8・FP16とPDD2のすべてに使えます。
2. **合成** タブの **デコーダー** で **Fast Decoder · 24 kHz** を選び、**事前ロード** → **合成** の順に押します。いつでも **標準 · 48 kHz** に戻せます。

### iPhone 17 Proでの実機デモ

機内モードでPDD2とFast Decoderを使い、通常の声とささやきで別々の文章を読み上げます。開発版での収録のため、動画の **Fast ANE** は配布版の **Fast Decoder · 24 kHz** にあたります。

**18秒・音声あり**

https://github.com/user-attachments/assets/3bede01f-0136-4b66-9045-a64d419a5084

| 読み方 | 生成音声 | 合成時間 | 合成RTF | ピークRAM | タップから再生要求まで |
|:---|---:|---:|---:|---:|---:|
| 通常 | 7.44秒 | 66 ms | 0.0089 | 418 MiB | 133 ms |
| ささやき | 6.40秒 | 63 ms | 0.0099 | 438 MiB | 134 ms |

合成RTFは合成時間を生成音声の長さで割った値です。事前ロードや再生は含みません。ピークRAMはアプリ全体のフットプリントです。表は動画の各1回の結果です。

### 文章を変えながら合成したときの速度

PDD2（省メモリオン）とFast Decoder（24 kHz）を事前ロードし、通常の読み上げとささやきを含む16文を4通りのタイミングで合成しました。各端末で参照音声を指定し、seedは11に固定しました。どちらも64回の合成中にモデルの追加ロードはありませんでした。

| 端末 | 平均合成時間 | 平均合成RTF | 入力準備込みの平均RTF | 合成RTFが0.01未満 |
|---|---:|---:|---:|---:|
| iPhone 17 Pro | 43.0 ms | **0.01345** | 0.01906 | 20/64回 |
| M2 MacBook Air | 42.8 ms | **0.01327** | 0.01763 | 21/64回 |

各文を「入力中の準備なし」「編集の200 ms後」「編集の1秒後」「入力準備の完了直後」の4条件で測定しました。RTFは発話ごとに計算してから平均しています。入力準備込みのRTFには、入力準備と合成呼び出しにかかった時間を使い、操作の待ち時間、初回ロード、保存、再生は含めていません。

[Core MLモデル](https://huggingface.co/AILogDev/Semantic-DACVAE-Japanese-32dim-Fast-Decoder-CoreML) · [Swiftで24 kHzのWAVを保存する](docs/V5.md#pdd2でwavを作る) · [Fast Decoderの出典](LICENSES/FastDecoder-NOTICE.txt)

## DeNA PDD2の実機デモ（標準48 kHz）

PDD2の標準設定では、DeNAの2ステップ蒸留モデルと軽量デコーダー（w384）を使います。PDD2単体で、Small MFと同じように参照音声やタグを使えます。

iPhoneで通常の読み上げとささやきを合成し、それぞれの合成時間、RTF、ピークRAMを画面で確認できます。

**約26秒・音声あり**

https://github.com/user-attachments/assets/fdc5b2f6-9c9d-44ed-8721-55f110e3ca35

## PDD2の実測値

### iPhone 17 Pro

機内モードで省メモリをオンにし、PDD2を事前ロードしました。参照音声とseed 11は共通です。

| 読み方 | 生成音声 | 合成時間 | 合成RTF | ピークRAM | タップから再生要求まで |
|:---|---:|---:|---:|---:|---:|
| 通常 | 12.84秒 | 232 ms | 0.0181 | 757 MiB | 285 ms |
| ささやき | 6.40秒 | 105 ms | 0.0164 | 760 MiB | 195 ms |

短い文章では合成RTFが0.02を超えることもあります。Fast Decoderの動画とは文章や設定が異なるため、デコーダー単体の効果は比較できません。

### M2 MacBook Air

Swift PackageでPDD2を事前ロードし、通常とささやきの2文を交互に各10回合成しました。表の合成時間は平均値です。どちらの設定でも追加ロードはありませんでした。

| 省メモリ | 通常（12.76秒） | ささやき（6.36秒） | 合算RTF | 合成中のピークRSS |
|:---|---:|---:|---:|---:|
| オフ | 304.0 ms | 151.8 ms | 0.0238 | 796 MiB |
| オン | 342.3 ms | 170.5 ms | 0.0268 | 735 MiB |

合算RTFは合成時間の合計を生成音声の総秒数で割った値です。ピークRSSは別の測定で記録した、画面を持たない計測用プロセスの常駐メモリです。iPhoneのピークRAMとは測定対象も指標も異なります。

[Macの測定条件と結果](docs/PDD2-local.md#macでの測定例) · [iPhoneでの連続合成](docs/PDD2-local.md#測定例) · [PDD2の出典](LICENSES/PDD2-NOTICE.txt)

## Swift Packageを使う

Xcodeの **File → Add Package Dependencies…** から追加し、アプリのターゲットに **IrodoriTTSV5** を選びます。

- **GitHubから追加**　`https://github.com/Corvelis/irodori-tts-coreml.git` を入力し、**Exact Version** に `0.5.0` を指定します。
- **ソースZIPから追加**　**Add Local…** で展開先の `Package.swift` があるフォルダーを選びます。

モデルは別途取得します。既存のアプリは設定を変えずに48 kHzで合成できます。

[導入手順とPackage.swift](docs/V5.md#swift-package) · [Fast DecoderとWAV保存のコード例](docs/V5.md#pdd2でwavを作る) · [変更点](docs/RELEASE.md)

## ライセンス

このプロジェクトはコミュニティによるCore ML移植です。SDKとサンプルの新規部分はApache-2.0です。

| モデル | 提供元 | ライセンス |
|---|---|---|
| [Irodori TTS v5 Small MF](https://huggingface.co/Aratako/Irodori-TTS-v5-Small-MF) | Aratakoさん | MIT |
| [Irodori TTS v5 Small PDD2](https://huggingface.co/dena-ai/Irodori-TTS-v5-Small-PDD-2step) | DeNA | MIT |
| [蒸留デコーダー（w384・48 kHz）](https://huggingface.co/dena-ai/Semantic-DACVAE-Japanese-32dim-Distilled-Decoder) | DeNA | MIT / Apache-2.0 |
| [Fast Decoder（24 kHz）](https://huggingface.co/Aratako/Semantic-DACVAE-Japanese-32dim-Fast-Decoder) | Aratakoさん | [MIT・変換時の表記](LICENSES/FastDecoder-NOTICE.txt) |

他の人の声を再現するには本人の明示的な同意が必要です。無断のなりすましや、人を欺く目的での利用、誤情報の拡散は禁止です。

**モデル** または **参照音声** タブから **利用条件とライセンス** を開くと、モデルの取得前でもオフラインで条文を読めます。

[部品ごとの条件](docs/LICENSE_REVIEW.md) · [コードのライセンス](LICENSE) · [第三者の権利表示](THIRD_PARTY_NOTICES.md)

## v4.1を使う方へ

Irodori TTS v4.1 Small MFのサンプルとSwift SDKは、v0.2.0のガイドで紹介しています。

[v4.1の使い方](https://github.com/Corvelis/irodori-tts-coreml/blob/v0.2.0/README.md) · [v4.1のモデル](https://huggingface.co/AILogDev/Irodori-TTS-v4.1-Small-MF-CoreML)
