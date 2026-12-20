# ライセンスと上流モデル

SDK・サンプルの新規部分はApache-2.0です。モデルと上流由来部分には、それぞれMIT / Apache-2.0の条件が適用されます。同梱の `LICENSES/`、`NOTICE`、`THIRD_PARTY_NOTICES.md` を保持してください。

## Irodori TTS v5 Small MF

iPhone・Macのサンプルアプリでは、**モデル** または **参照音声** タブの **利用条件とライセンス** から、ライセンス原文と変換内容をオフラインで読めます。アプリ本体に文書を同梱しているため、モデルを削除しても読めます。

配布版は [v0.1.0](https://huggingface.co/AILogDev/Irodori-TTS-v5-Small-MF-CoreML/tree/v0.1.0) です。[変換元と設定](../Distribution/V5/provenance.json) と [変更表示](../Distribution/V5/NOTICE) はINT8・FP16に共通です。INT8版ではDiTと、本文・話し方・話者を処理するモデルの重みを量子化しています。

## 部品別の条件

| 部品 | ライセンス・出典 |
|---|---|
| Irodori TTS v5 Small MFと上流由来の実装 | MIT。[モデル](https://huggingface.co/Aratako/Irodori-TTS-v5-Small-MF/tree/add78d8687cf8b99808ca79adf2212e1c3ee2aa6)、[実装LICENSE](https://github.com/Aratako/Irodori-TTS/blob/8761685dfca6fa5fd56a4f1db0316f8254a4ee6a/LICENSE) |
| Fast Decoder（24 kHz・任意） | [Aratakoさんの元モデル](https://huggingface.co/Aratako/Semantic-DACVAE-Japanese-32dim-Fast-Decoder/tree/07a777cadedefe89c69a542abf3299b9f90e98c0)は[MIT](../LICENSES/MIT.txt)。[Core ML版の変更点と帰属](#fast-decoder) |
| Irodori TTS v4.1 Small MFとIrodori由来の実装 | MIT。[モデル](https://huggingface.co/Aratako/Irodori-TTS-v4.1-Small-MF)、[実装LICENSE](https://github.com/Aratako/Irodori-TTS/blob/89f9d8fbd4d51ea019867ee1197725ede1df13c5/LICENSE) |
| ModernBERT Japaneseのエンコーダー・tokenizer | MIT。[LICENSE](https://huggingface.co/sbintuitions/modernbert-ja-310m/blob/77675fc96a7e445e982e2ba90246b816efc74ec6/LICENSE) |
| Japanese Semantic-DACVAEの追加・変更部分 | MIT。[モデル](https://huggingface.co/Aratako/Semantic-DACVAE-Japanese-32dim)。Meta由来部分の条件を保持 |
| AudioSeal実装・付与/検出の重み（v4.1用） | MIT。[公式実装](https://github.com/facebookresearch/audioseal)、[公式モデル](https://huggingface.co/facebook/audioseal)、[同梱LICENSE](https://github.com/Corvelis/irodori-tts-coreml/blob/v0.1.0/LICENSES/AudioSeal-MIT.txt) |
| Meta DACVAEの実装と元重み | Apache-2.0。[実装LICENSE](https://github.com/facebookresearch/dacvae/blob/main/LICENSE)、[重みのライセンスに関するMetaの回答](https://huggingface.co/facebook/dacvae-watermarked/discussions/1) |
| Descript DAC由来部分 | MIT。[LICENSE](https://github.com/descriptinc/descript-audio-codec/blob/main/LICENSE) |
| OnseiのONNX中間成果物 | 上記の部品別条件と帰属を保持。[配布元](https://huggingface.co/raratu/Onsei-iOS-Models) |

DACVAE元重みのREADMEにはSAMの記述がありますが、Metaは上の公式回答で重みもApache-2.0であると明示しています。元revisionと変換構成は `provenance.json` と部品別NOTICEに記載しています。

## 変更と再配布

Core ML変換には、cached attentionを使うDiT、精度設定、補助モデル分割、段階・タイル単位のデコード、Apple向けランタイム統合を含みます。変換後も各部品の著作権表示・ライセンス・NOTICE・変更表示を保持してください。[Apache-2.0](https://www.apache.org/licenses/LICENSE-2.0)と同梱のMIT条文を参照してください。

v5のモデル単体や独自アプリを配布する場合は、配布対象に応じて `LICENSE`、`LICENSES/`、`NOTICE`、`THIRD_PARTY_NOTICES.md`、`Distribution/V5/NOTICE` を含め、変更した部分を明示してください。Swift Packageを依存先に追加するだけでは、サンプルアプリのライセンス画面と同梱文書は組み込まれません。

コミュニティによる変換・実装で、上流作者やAppleとの提携・推薦を意味しません。コードのライセンスはモデル重みや個人の録音の権利を置き換えません。

## 声と生成音声の利用

[v5の利用条件](https://huggingface.co/Aratako/Irodori-TTS-v5-Small-MF#ethical-restrictions) と [v4.1の利用条件](https://huggingface.co/Aratako/Irodori-TTS-v4.1-Small-MF#ethical-restrictions) を参照してください。

- 他の人の声を再現する場合は本人の明示的な同意を得て、録音の利用・公開に必要な権利も確認してください。
- 無断で本人になりすますことや、他者を欺く目的または誤情報を広める目的で音声を生成することは禁止です。
- 参照音声がなくても実在の人物と偶然似た声が生成されることがあります。利用者の責任で、適用される法令と他者の権利を守ってください。

## 変換ツールの依存パッケージ

変換時の依存には [coremltools（BSD-3-Clause）](https://github.com/apple/coremltools/blob/main/LICENSE.txt)、[onnx2torch（Apache-2.0）](https://github.com/ENOT-AutoDL/onnx2torch/blob/main/LICENSE)、PyTorch、NumPy、ONNX、Transformers等を使います。それぞれのライセンスに従って別途インストールしてください。Python環境・依存パッケージ・Apple SDKはソース配布に同梱していません。

## Fast Decoder

Small MFとPDD2で共用できる24 kHzの追加デコーダーです。Core ML版では、Apple Neural Engine向けのFP16モデルで推論し、Accelerateで波形を復元します。[変換内容と出典](../LICENSES/FastDecoder-NOTICE.txt)に、元モデルのリビジョンと技術報告の書誌情報を記載しています。

再配布する場合は、Aratakoさんの[MITライセンス](../LICENSES/MIT.txt)の著作権表示と許諾文に加え、Meta DACVAE・Transformers由来の[Apache-2.0](../LICENSES/Apache-2.0.txt)、Descript由来の[MITライセンス](../LICENSES/Descript-MIT.txt)、[変更内容と帰属の表示](../LICENSES/FastDecoder-NOTICE.txt)を保持してください。これらの文書は追加デコーダーの配布ファイルにも含まれます。

## DeNA PDD2

[PDD2の利用条件](../LICENSES/DeNA-PDD2.txt)はMITです。[蒸留デコーダー](../LICENSES/DeNA-Decoder.txt)はMITと元のDACVAEに由来するApache-2.0の条文を含みます。[変換内容と帰属](../LICENSES/PDD2-NOTICE.txt)と[リビジョン](../LICENSES/PDD2-provenance.json)を参照してください。
