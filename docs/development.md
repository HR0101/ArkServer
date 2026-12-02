# 開発者向け情報

[← README に戻る](../README.md)

ビルドに必要な環境，データの保存場所，ソースコードの構成をまとめています．

## 目次

- [動作環境](#動作環境)
- [ビルドと起動](#ビルドと起動)
- [データの保存場所](#データの保存場所)
- [ソース構成](#ソース構成)

## 動作環境

- macOS 15.5 以降
- Xcode（Swift / SwiftUI）
- 依存: Swifter（Swift Package Manager で導入済み）
- App Sandbox: **無効**（`launchctl` / `pmset` / LaunchAgent 書き込みのため）。エンタイトルメントは `com.apple.developer.networking.multicast` のみ。

## ビルドと起動

1. `ArkServer.xcodeproj` を Xcode で開く
2. ターゲット `ArkServer` を実行（▶）
3. アプリ画面で **ポート番号**（既定 8080）を確認し「開始」を押す
4. 同じ Wi‑Fi 上の iPhone で VideoPlayer を開くと、サーバーが自動的に一覧に出ます

> スケジュール起動を使う場合は、ビルドしたアプリを `/Applications` など**固定の場所**へ配置してから設定画面で「適用」してください（plist にアプリのパスを書き込むため）。

## データの保存場所

| 種類 | パス |
|---|---|
| ライブラリ DB | `~/Movies/MacVideoServerData/library.json` |
| 取り込み動画 | `~/Movies/MacVideoServerData/Videos/` |
| サムネイル | `~/Movies/MacVideoServerData/Thumbnails/` |
| プロキシ（一時） | `~/Movies/MacVideoServerData/Proxies/` |
| 差分検出のフレーム指紋 | `~/Movies/MacVideoServerData/VariantSignatures.json`（作り直せるので消しても可） |
| 視聴位置・履歴・お気に入り（クライアント共有） | `~/Movies/MacVideoServerData/websync.json`（1世代前は `websync.backup.json`） |
| ダウンロード取込先 | `~/Downloads/VideoServerForMac_Media/` |

起動時に上記の保存先を準備できない場合は，空のライブラリで処理を続けず，ライブラリ読み込みとHTTPサーバーを停止します．画面に表示される対象パスとエラー理由を確認し，フォルダの読み書き権限，ディスクの空き容量，保存先ボリュームの接続状態を解決してからアプリを再起動してください．

## ソース構成

macOSアプリは，機能単位のMVVM構成です．画面を追加・変更するときは，まず対象の`Features`配下を確認してください．複数機能から共有する実装だけを`Common`へ配置します．

```text
ArkServer/
├── App/
│   ├── Models/          # アプリ全体の画面選択など
│   ├── ViewModels/      # Feature間の依存を組み立てるAppViewModel
│   └── Views/           # ルート画面とウインドウ設定
├── Common/
│   ├── DesignSystem/    # 色，余白，共通ViewModifier
│   ├── Utilities/       # 画像処理，排他制御などの汎用処理
│   └── Views/           # 複数Featureで使う共通View
└── Features/
    ├── Dashboard/
    ├── Library/
    ├── MediaAnalysis/
    ├── Navigation/
    ├── Playback/
    ├── Server/
    ├── Settings/
    └── Storage/
```

各Featureは，必要に応じて次のフォルダを持ちます．

| フォルダ | 役割 |
|---|---|
| `Models/` | 永続化データ，値オブジェクト，画面状態の型 |
| `ViewModels/` | 画面状態とユーザー操作を扱う`ObservableObject` |
| `Views/` | SwiftUIによる表示と入力イベントの受け渡し |
| `Services/` | HTTP，ファイルI/O，メディア変換などの副作用 |
| `Components/` | Feature内だけで共有する小さなViewや再生部品 |

主要な依存関係は，`AppViewModel`が`LibraryViewModel`，`ServerViewModel`，`PlaybackCoordinator`，`AppSettings`，`WatchStateStore`，`PlaybackSettings`を生成し，`ContentView`から各Featureへ渡す形です．Viewは表示とイベント通知を担当し，ライブラリ操作，サーバー制御，ストレージ集計などの状態変更はViewModelまたはServiceへ集約します．Feature固有の型を`Common`へ置かず，`Common`から`Features`へは依存させない方針です．

| 主な実装 | 役割 |
|---|---|
| `App/ArkServerApp.swift` | アプリのエントリーポイント |
| `App/ViewModels/AppViewModel.swift` | アプリ全体の依存関係と画面選択の管理 |
| `Features/Library/ViewModels/LibraryViewModel.swift` | ライブラリ状態の基点 |
| `Features/Library/ViewModels/LibraryViewModel+*.swift` | 取り込み，リンクフォルダ，重複検出，保存などの責務別処理 |
| `Features/Server/ViewModels/ServerViewModel.swift` | HTTPサーバー，認証，Bonjour，起動・停止状態の管理 |
| `Features/Playback/ViewModels/` | 動画，写真，分割再生，スライドショー，差分切り替えの再生状態 |
| `Features/Playback/Services/SynchronizedPlayerGroup.swift` | 複数`AVPlayer`の完全同期（同時再生と差分切り替え再生が共有） |
| `Features/Playback/Components/PlayerChromeController.swift` | シークバー等の自動的な出し入れ（各プレイヤーが共有） |
| `Features/Playback/ViewModels/WatchStateStore.swift` | 視聴位置と再生履歴（実体は `WebSyncStore`＝ブラウザ / iOS / Android と共有） |
| `Features/Playback/Models/PlaybackSettings.swift` | 自動再生・リピート・シャッフル・再生速度（UserDefaults） |
| `Common/Utilities/ScreenSleepBlocker.swift` | 再生中のスリープ抑止（`PlaybackCoordinator` が持つ） |
| `Features/Playback/Components/PlayerLayerView.swift` | 通常再生の映像面（`AVPlayerLayer` 直載せ。PiP を繋ぐため） |
| `Features/Playback/Services/PictureInPictureCoordinator.swift` | ピクチャインピクチャの開始・終了 |
| `Features/Playback/Services/NowPlayingCenter.swift` | コントロールセンター表示とメディアキー |
| `Features/Playback/Services/ScrubPreviewGenerator.swift` | シークバーのホバープレビュー |
| `Features/MediaAnalysis/Models/VariantVideoDetector.swift` | 尺＋複数フレームの知覚ハッシュ＋ファイル名による差分動画の検出 |
| `Features/MediaAnalysis/Models/TitleSimilarity.swift` | ファイル名の近さ（最長共通部分文字列の Dice 正規化） |
| `Features/MediaAnalysis/Services/VariantSignatureStore.swift` | フレーム指紋のディスクキャッシュ（作り直しを避ける） |
| `Features/Storage/ViewModels/StorageViewModel.swift` | 容量集計とストレージ整理操作 |
