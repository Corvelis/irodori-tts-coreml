# DeNA PDD2 を単体で使う

PDD2 の2ステップモデルと w384 デコーダーで48 kHzの音声を合成します。単体版では Small MF 本体や PDD4 をインストールする必要はありません。参照音声、話し方の指定、タグ、seed を引き続き利用できます。

## サンプルアプリ

初めてなら「モデル」で「PDD2 をダウンロード」を押してください。[初回起動から合成まで](V5.md)。以下は手動配置や設定変更の手順です。

- **すでに INT8 と DeNA の高速モデルがある場合**は「モデル」で「既存のモデルから単体版を作る」を選択します。端末内で同じ重みを共有し、完了すると単体版に切り替わります。追加のモデルダウンロードはありません。元のモデルは自動削除されません。
- **単体版を配置する場合**は、初回起動前に内容を展開した `Models-PDD2` フォルダを iPhone の「このiPhone内」→「Irodori V5」、または Mac のサンプルアプリと同じフォルダに置きます。既存のモデルから切り替えるときは「モデル」で「手動配置モデルを使う」を選択します。
- **詳細設定** で **省メモリ**をオンにすると、本文は64トークン幅のモデル1つ、音声生成は2つの入力幅、波形復元は48・80フレームの2つの幅を使います。長い音声は重なりを設けて処理します。オフでは短文専用の処理も事前ロードします。切り替え後は「事前ロード」を1回実行してください。入力・追加ロードを含む時間は「処理の内訳」で確認できます。

手動配置のモデルを他のアプリからも参照している場合、元のフォルダを削除するとそちらで使えなくなります。元のモデルと単体版の表示容量には共有分が含まれます。キャッシュの使用量は端末や実行したモデルによって変わります。

## Mac で単体版を作る

ローカルの INT8 モデルと、text-speed・duration-speed・PhasePads を含む DeNA 高速モデルが揃っている場合に使えます。出力先には未作成のフォルダを指定してください。

```sh
python3 Scripts/stage_pdd2.py Models-INT8 DeNA Models-PDD2
```

フォルダを別の端末に配る場合は初回実行前の出力を使います。共有する重みは初回のロード時にリンクされるので、フォルダへの書き込みが必要です。

## Swift

```swift
import Foundation
import IrodoriTTSV5

func speak(folder: URL) async throws -> IrodoriV5Result {
    guard let config = IrodoriV5Distillation.standalonePDD2(at: folder, compactMemory: true) else {
        throw IrodoriV5Error.missingModels
    }
    let engine = IrodoriV5Engine(modelDirectory: folder, distillation: config)
    let request = IrodoriV5Request(text: "今日はいい天気です。", seed: 11)
    _ = try await engine.preloadFirstSegment(request) { _ in }
    return try await engine.synthesize(request)
}
```

繰り返し合成する場合は engine を保持して、次の文章からは `synthesize` を呼びます。参照音声や話し方を初めて使うときは、その処理に使うモデルのロードが発生することがあります。
