# サンプルアプリのアイコン

## Irodori V5

[v5の使い方](V5.md)

![Irodori V5のアイコン](../Examples/IrodoriV5Trial/Assets.xcassets/AppIcon-macOS.appiconset/Icon-128.png)

藍色の背景に5色の波形を描いたアイコンです。Xcodeで `IrodoriV5Trial` をビルドすると、実行先に応じて次のアセットが使われます。

| 対象 | 原稿 | アセット名 |
|---|---|---|
| iPhone・iPad | [1024 px PNG](../Examples/IrodoriV5Trial/Assets.xcassets/AppIcon-iOS.appiconset/Icon-1024.png) | `AppIcon-iOS` |
| Mac | [1024 px PNG](../Examples/IrodoriV5Trial/Assets.xcassets/AppIcon-macOS.appiconset/Icon-1024.png) | `AppIcon-macOS` |

## Irodori v4.1

[v4.1の使い方](SAMPLES.md)

サンプルはミント色の波形とティール色の背景のアイコンを使います。両targetのアセットカタログに含まれるため、Xcodeからビルドすると適用されます。

## 差し替える

| 対象 | 原稿 | アセット名 |
|---|---|---|
| iPhone | [1024 px PNG](../Examples/Shared/Assets.xcassets/AppIcon-iOS.appiconset/Icon-1024.png) | `AppIcon-iOS` |
| Mac | [1024 px PNG](../Examples/Shared/Assets.xcassets/AppIcon-macOS.appiconset/Icon-1024.png) | `AppIcon-macOS` |

各 `.appiconset/Contents.json` の寸法とscaleに合わせてPNGを用意し、同名画像を置き換えます。iPhone用は透過を含めず四隅まで背景を埋めます。Mac用はタイル外周の透過を保持します。

Xcodeのtarget設定の **App Icon** に対象のアセット名を指定します。v4.1のアセット名を変える場合は、[generate_project.rb](../Scripts/generate_project.rb)の設定も更新してください。
