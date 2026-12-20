# 配布内容と互換性

## Irodori TTS v5（v0.5.0）

### Fast Decoderで24 kHz出力を選べます

v0.4.1では音声出力は48 kHzのみでした。v0.5.0では、AratakoさんのFast Decoderを追加すると、同じモデルで24 kHzも選べます。Small MF INT8・FP16とDeNA PDD2で、Apple Neural Engine向けのFP16版を共用します。**標準の48 kHzを使い続ける場合は、追加のダウンロードもコードの変更も不要です。**

- **サンプルアプリ**　**モデル** → **Fast Decoder をダウンロード**（約38 MB）の後、**合成** → **デコーダー** で **Fast Decoder · 24 kHz** を選びます。削除すると標準に戻り、取得済みのモデルと参照音声は残ります。
- **Swift Package**　製品名は `IrodoriTTSV5` です。モデルと同じストアで `try await store.installDecoder(.fastANE)` を一度実行し、エンジンに `decoderStore: store` を渡します。合成ごとに `request.decoder = .fastANE` または `.standard` を選べます。
- **再生と保存**　24 kHzでは48 kHzより高音域が狭くなります。独自のプレーヤーやWAV出力を使う場合は、サンプルレートに `audio.sampleRate` を指定してください。

**合成速度**　PDD2（省メモリオン）とFast Decoder（24 kHz）を事前ロードし、文章を変えながら各端末で64回測定しました。平均合成RTFは **iPhone 17 Proで0.01345、M2 MacBook Airで0.01327** でした。入力準備を含めると、それぞれ0.01906、0.01763でした。

[実機デモと測定結果](../README.md#fast-decoder) · [Swiftのコード例](V5.md#pdd2でwavを作る) · [出典と変更点](../LICENSES/FastDecoder-NOTICE.txt)

### v0.5.0 in English

v0.4.1 supported 48 kHz output only. In v0.5.0, Fast Decoder adds optional **24 kHz** output for Small MF INT8, Small MF FP16 and DeNA PDD2. All three share one FP16 conversion of Aratako’s decoder for the Apple Neural Engine. **Existing apps keep 48 kHz output without code changes or extra downloads.**

- **Sample app** — In **Models (モデル)**, tap **Fast Decoder をダウンロード** (about 38 MB). In **Synthesis (合成)**, choose **Fast Decoder · 24 kHz** under **デコーダー**. Removing the decoder restores the default and keeps your models and reference recordings.
- **Swift Package** — The product remains `IrodoriTTSV5`. Run `try await store.installDecoder(.fastANE)` once on your model store and pass `decoderStore: store` to the engine. Set `request.decoder` to `.fastANE` or `.standard` for each request.
- **Playback and export** — The 24 kHz output has a narrower frequency range. Use `audio.sampleRate` in custom players and WAV writers.

**Synthesis speed** — With PDD2 in memory-saving mode and Fast Decoder at 24 kHz preloaded, we changed the text on every run. Across 64 runs per device, mean synthesis RTF was **0.01345 on iPhone 17 Pro and 0.01327 on M2 MacBook Air**. Including input preparation, the averages were 0.01906 and 0.01763, respectively.

[Demo and measurements](V5.en.md#fast-decoder) · [Swift example](V5.en.md#generate-wav-files-with-pdd2) · [Credits and conversion notes](../LICENSES/FastDecoder-NOTICE.txt)

## Irodori TTS v5（v0.4.1）

- [日本語](V5.md) · [English](V5.en.md) · [PDD2の構成](PDD2-local.md)
- サンプルとSwift PackageでPDD2単体に対応しました。ソースZIPにはモデルや署名済みアプリを含みません。
- PDD2とSmall MFは別の配布先で、それぞれモデル版 `v0.1.0` を使います。PDD2の配布一覧はSDK内のSHA-256で検証します。
- v0.3.1の `IrodoriV5ModelVariant` は `.int8` と `.fp16` の2種類を維持します。既存のswitch文、インストール処理、エンジンの初期化は変更不要です。
- PDD2は `try await store.install(.pdd2)` で取得できます。全モデルの判定には `IrodoriV5ModelBundle.kind(at:)` を使います。旧v0.4.0でモデル種別を明示したコードは、型を `IrodoriV5ModelKind` に変更し、`.pdd2`、`.mfInt8`、`.mfFP16` に分岐してください。この型で取得した結果は `IrodoriV5InstalledPack` です。
- 同じアプリを上書きすると、既存のSmall MFと参照音声を使えます。「合成」でMFとPDD2を切り替え、MFではINT8かFP16を選びます。PDD2を選んでからMFに戻ると、前回のMFの精度が選択されます。iPhoneの省メモリ設定は既定でオンです。
- 「モデル」では保存可能な目安と現在の空き容量を分けて表示します。モデルストアはユーザーが指定した保存向けの容量を優先して判定します。
- 配布データの動作検証は `python3 Scripts/test_pdd2_download.py <PDD2のpdd2フォルダ> <Small-MFのint8フォルダ>` で実行できます。両方の配布一覧とファイルをローカルに用意してください。テスト用の保存先は終了時に削除されます。

## Irodori TTS v5 Small MF（v0.3.1）

[GitHub Release](https://github.com/Corvelis/irodori-tts-coreml/releases/tag/v0.3.1) · [日本語ガイド](V5.md) · [English guide](V5.en.md)

- iOS 18以降のiPhoneとmacOS 15以降のApple Silicon Macで動作します。
- サンプルを試すには `irodori-tts-coreml-source-0.3.1.zip` を展開し、Xcodeで `Examples/IrodoriV5Trial.xcodeproj` を開きます。
- Swift Packageを使う場合は、Exact Versionに `0.3.1` を指定し、製品 `IrodoriTTSV5` を選びます。
- [モデル v0.1.0](https://huggingface.co/AILogDev/Irodori-TTS-v5-Small-MF-CoreML/tree/v0.1.0) は別配布です。アプリの「モデル」タブでINT8（約1.46 GiB）またはFP16（約2.23 GiB）をダウンロードできます。

ZIPと同じフォルダーにチェックサムを保存し、次のコマンドで照合できます。

```sh
shasum -a 256 -c irodori-tts-coreml-source-0.3.1.zip.sha256
```

### v0.3.1 の変更点

iPhone・Macのサンプルアプリにライセンス原文と権利表示を同梱しました。**モデル** と **参照音声** の各タブから **利用条件とライセンス** を開けます。モデルの再ダウンロードは不要です。合成処理とモデルの配布版は [v0.3.0](https://github.com/Corvelis/irodori-tts-coreml/releases/tag/v0.3.0) から変更していません。

## Irodori TTS v4.1 Small MF（v0.2.0）

Version **0.2.0** · [GitHub Release](https://github.com/Corvelis/irodori-tts-coreml/releases/tag/v0.2.0) · [モデル取得ガイド](https://github.com/Corvelis/irodori-tts-coreml/blob/v0.2.0/docs/HUGGINGFACE.md)

### ソース配布

`irodori-tts-coreml-source-0.2.0.zip` にSwift SDK、iPhone / Macサンプル、Mac CLI、変換の参考コード、ドキュメントとライセンスを含みます。モデルは別途取得してください。

ZIPを展開するとルートに `Package.swift` と `Examples/IrodoriSamples.xcodeproj` があります。SDKはXcodeのPackage DependenciesからExact Version `0.2.0`を指定して追加することもできます。

ZIPの照合にはReleaseにある `.zip.sha256` を同じフォルダへ保存し、次を実行します。

```sh
shasum -a 256 -c irodori-tts-coreml-source-0.2.0.zip.sha256
```

### モデル配布

[Hugging Faceのモデル一式](https://huggingface.co/AILogDev/Irodori-TTS-v4.1-Small-MF-CoreML)は、選択した版のCore MLパッケージ、tokenizer、config、補助metadata、manifestと部品別ライセンスを含みます。現行版は約2.99 GB / bundleVersion `0.1.0`、軽量INT8版は約1.96 GB / bundleVersion `0.2.0-int8`です。

Hugging Faceリポジトリのルートに現行版、`int8/` に軽量版を配置します。各manifestは自身のモデルだけを対象とし、SDK/CLIは選択した一式だけを取得します。モデルの種類はフォルダで分け、取得する版はタグ・固定commitで指定します。

SDK `0.2.0`は両方の一式を読み込めます。軽量版にはiOS 18 / macOS 15以降が必要です。取得URLと固定commitは[モデル取得ガイド](https://github.com/Corvelis/irodori-tts-coreml/blob/v0.2.0/docs/HUGGINGFACE.md)にあります。manifestの各ファイルサイズ・SHA-256はCLIの `verify` またはSDKの `ModelBundle.validate(at:verifyHashes: true)` で照合できます。

### 音声の透かし

AudioSeal付与・検出モデルを含み、SDKとサンプルは生成音声への付与を標準で有効にします。再生PCMと保存WAVには同じ透かしが含まれます。[透かしの利用](https://github.com/Corvelis/irodori-tts-coreml/blob/v0.2.0/docs/WATERMARK.md)を参照してください。

### 実行要件と制約

iOS 17以降 / macOS 14以降が対象です。開発にはApple Silicon MacとXcodeを使用します。実行時はAppleフレームワークを使用し、出力は48 kHz mono PCM16です。参照音声と日本語のVoice Design指示は任意です。

本文はBOSを含め256トークン、潜在系列は768フレームまでです。GUIサンプルは全文を一度に合成し、完成したWAVを再生します。上限を超える文章は短くしてください。SDKでは文分割とPCMチャンク通知を利用できます。

速度と使用メモリは実行環境・文章・参照音声によって変わります。初回準備と反復生成は分けて測定してください。[性能の測定と制約](https://github.com/Corvelis/irodori-tts-coreml/blob/v0.2.0/docs/VALIDATION.md)を参照してください。保存容量はモデル原本に加え、アプリ内コピーとコンパイルキャッシュ分も必要です。

変換コードは参考実装です。一般利用には配布済みモデルを使い、独自に再変換したモデルは生成音声と数値誤差を検証してください。

### 利用条件

SDK・サンプルの新規部分はApache-2.0です。モデルと上流由来部分にはMIT / Apache-2.0の部品別条件が適用されます。同梱の `LICENSES/`、`NOTICE`、`THIRD_PARTY_NOTICES.md` を保持してください。

使用許可のある声を使い、[上流モデルの使用条件](https://huggingface.co/Aratako/Irodori-TTS-v4.1-Small-MF)に従ってください。
