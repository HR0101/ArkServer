<p align="center">
  <img src="docs/images/app-icon.png" width="128" alt="Ark Server のアプリアイコン">
</p>

<h1 align="center">Ark Server</h1>

<p align="center">
  自宅の Mac を，個人用のメディアサーバーにする macOS アプリ．<br>
  Mac に入れた動画や写真を，同じ Wi‑Fi の iPhone やブラウザから見られます．
</p>

<p align="center">
  <a href="https://github.com/HR0101/ArkServer/releases/latest"><img src="https://img.shields.io/github/v/release/HR0101/ArkServer?label=%E6%9C%80%E6%96%B0%E7%89%88" alt="最新版"></a>
  <a href="https://github.com/HR0101/ArkServer/actions/workflows/macos-ci.yml"><img src="https://github.com/HR0101/ArkServer/actions/workflows/macos-ci.yml/badge.svg" alt="CI の状態"></a>
  <img src="https://img.shields.io/badge/macOS-15.5%20%E4%BB%A5%E9%99%8D-black?logo=apple" alt="macOS 15.5 以降">
</p>

<p align="center">
  <a href="https://github.com/HR0101/ArkServer/releases/latest"><b>ダウンロード</b></a>
  &nbsp;·&nbsp;
  <a href="#はじめかた">はじめかた</a>
  &nbsp;·&nbsp;
  <a href="#もっと詳しく">機能の詳しい説明</a>
  &nbsp;·&nbsp;
  <a href="docs/development.md">開発者向け</a>
</p>

<p align="center">
  <img src="docs/images/mac-library.png" width="820" alt="Mac アプリの動画一覧．サムネイルと再生時間がグリッドで並んでいる">
</p>

---

## Ark Server でできること

- **Mac をそのままサーバーに**：「開始」を押すだけで，Mac のライブラリを同じ Wi‑Fi の端末へ配信します．iPhone アプリ [VideoPlayer](https://github.com/HR0101/VideoPlayer) は Bonjour でこの Mac を自動で見つけます．
- **ブラウザからも見られる**：サーバーにブラウザ版の画面を内蔵しています．PC では左のサイドバー，スマホでは下のタブバーに自動で切り替わります．
- **Mac 本体でも快適に再生**：続きから再生，再生履歴，お気に入り，ピクチャインピクチャ，メディアキー，シークバーのプレビューに対応します．スペースキーを押している間だけ2倍速（音の高さはそのまま）にもできます．
- **似た動画を見比べる**：同じ場面を含む動画どうしを自動で見つけ，内容の位置を合わせたまま切り替えて再生できます（差分切り替え再生）．
- **場面を探して切り出す**：音とフレームの変化から場面の切れ目を解析し，候補をクリップとして書き出せます．
- **安心して使える**：6桁の PIN で接続を守り，ライブラリは3世代のバックアップから自動で復元します．アップデートもアプリの中から行えます．

## スクリーンショット

<table>
  <tr>
    <td width="50%">
      <img src="docs/images/mac-home.png" alt="ホーム画面．サーバーが配信中で，接続先の URL と QR コードが表示されている">
      <p align="center"><b>ホーム</b>：配信の開始と停止，接続先の URL と QR コード</p>
    </td>
    <td width="50%">
      <img src="docs/images/mac-player.png" alt="再生画面．シークバーにカーソルを合わせると，その位置のサムネイルが出ている">
      <p align="center"><b>再生</b>：シークバーに合わせるとその位置のサムネイルを表示</p>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <img src="docs/images/web-desktop.png" alt="PC のブラウザで開いたブラウザ版のホームタブ">
      <p align="center"><b>ブラウザ版（PC）</b>：Mac と同じライブラリをブラウザで</p>
    </td>
    <td width="50%">
      <img src="docs/images/mac-settings.png" alt="設定画面のショートカットキーのページ">
      <p align="center"><b>設定</b>：ショートカットキーは自由に割り当て可能</p>
    </td>
  </tr>
</table>

<p align="center">
  <img src="docs/images/web-mobile.png" width="280" alt="スマホの幅で開いたブラウザ版．画面の下にタブバーがある"><br>
  <b>ブラウザ版（スマホ）</b>：ホーム，ショート，続きを見る，アルバムの4タブ
</p>

> スクリーンショットの動画は説明用に作った架空の素材です．接続先の IP アドレスと QR コードはぼかしています．

## しくみ

Mac の Ark Server が，同じ LAN の中にいる端末へ HTTP で配信します．インターネットへは公開しません．

```mermaid
flowchart LR
    subgraph Mac["Mac（Ark Server）"]
        Library[("ライブラリ<br>動画・写真・視聴位置")]
        Server["HTTP サーバー<br>既定のポート 8080"]
        Library --- Server
    end
    iPhone["iPhone<br>VideoPlayer アプリ"]
    Browser["ブラウザ<br>PC・スマホ"]
    Server -. "Bonjour で自動検出" .-> iPhone
    iPhone -- "HTTP + 6桁の PIN" --> Server
    Browser -- "HTTP + 6桁の PIN" --> Server
```

続きから再生する位置，再生履歴，お気に入りは Mac に保存され，Mac アプリ，iPhone，ブラウザのどこから見ても同じ記録を使います．

## はじめかた

1. **ダウンロード**：[最新のリリース](https://github.com/HR0101/ArkServer/releases/latest)から DMG を入手し，`ArkServer` を「アプリケーション」フォルダへ入れます．
2. **動画を追加**：アプリを開き，一覧画面のツールバーにある「インポート」から動画や写真，フォルダを選びます．フォルダを紐づけておくと，あとから増えたファイルも取り込めます．
3. **配信を開始**：サイドバーの「接続」画面で「開始」を押します．
4. **端末からつなぐ**：
   - **iPhone**：同じ Wi‑Fi で VideoPlayer を開くと，この Mac が一覧に出ます．「接続」画面の「iPhoneアプリで読み取る」の QR コードをカメラで読み取ると，PIN を入力せずに接続できます．
   - **ブラウザ**：「接続」画面に出る URL を開くか，「スマホのブラウザで開く」の QR コードをスマホのカメラで読み取ります．アプリは要りません．
5. **PIN を入力**：ブラウザ（と，QR を使わずにつないだ iPhone アプリ）では，「接続」画面の「PIN認証」に表示される 6 桁の PIN を入力します．ブラウザ用の QR コードには PIN を含めません．

アップデートは，アプリケーションメニューの「アップデートを確認…」から行えます．ダウンロードからアプリの差し替え，再起動までを自動で行います．

## もっと詳しく

| ページ | 内容 |
|---|---|
| [Mac アプリの機能](docs/features.md) | 機能の一覧，再生画面の操作，視聴位置と履歴，アップデートの仕組み |
| [ブラウザ UI](docs/browser-ui.md) | ブラウザ版の4タブ，スマホでの表示，削除やアップロード，キーボード操作 |
| [差分切り替え再生](docs/variant-playback.md) | 似た動画の探し方，位置合わせ，見比べて消す削除モード |
| [チャンネル・巡回・シーン抽出](docs/scene-tools.md) | 気分ミックス，プレビュー巡回，動画解析とシーンの書き出し |
| [HTTP API](docs/api.md) | クライアントが使う API の抜粋 |
| [アクセシビリティの確認手順](docs/accessibility.md) | VoiceOver・スイッチコントロール・「視差効果を減らす」への対応を，手で確かめる手順 |
| [リモートアクセス](docs/remote-access.md) | ポート開放不要の Tailscale / Cloudflare Tunnel 連携手順と Host / Origin 設定 |
| [開発者向け情報](docs/development.md) | 動作環境，ビルド，データの保存場所，ソース構成 |
| [更新履歴](docs/CHANGELOG.md) | 大きな更新の記録 |
| [アップデート配信ルール](RELEASING.md) | リリース担当者向けの手順，タグとバージョン番号のルール |

## 開発者向け

Xcode で `ArkServer.xcodeproj` を開き，ターゲット `ArkServer` を実行します．必要な環境やソースの構成は[開発者向け情報](docs/development.md)を，リリースの手順は[アップデート配信ルール](RELEASING.md)を参照してください．

## セキュリティ / 注意点

- **ローカル LAN 専用**を想定しています（通信は平文 HTTP）。インターネットへ直接公開しないでください。
- 接続は Host / Origin ヘッダーで検証し、LAN 内の名前（IP アドレス、`*.local` など）以外の宛先は拒否します。独自ドメインで使う場合は[認証とセキュリティ](docs/api.md#認証とセキュリティ)を参照してください。
- PIN はアプリ画面に表示され、再生成も可能です。クライアント側はキーチェーン/設定に PIN を保持します。
- スケジュール起動で `pmset repeat cancel` を使うと、**他に設定済みの繰り返し起床スケジュールも消えます**（個人利用なら通常問題ありません）。
- スリープ起床は電源接続が前提です（ノートのバッテリー駆動では起床しません）。

## ライセンス / クレジット

- **ArkServer**: [MIT License](LICENSE)（Copyright (c) 2024-2026 HR0101）
- **サードパーティライセンス**: HTTP サーバーに [Hummingbird 2](https://github.com/hummingbird-project/hummingbird) と SwiftNIO など（Apache-2.0），ライブラリの保存に [GRDB.swift](https://github.com/groue/GRDB.swift)（MIT）を利用しています．ライセンス全文は [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) およびアプリ内「設定 ＞ ライセンス」に収録しています．

---

## テストの実行

CI 環境と同等のテストはターミナルから以下で実行できます．手順や環境構成の詳細は [docs/development.md](docs/development.md) を参照してください．

```bash
# macOS アプリ（ArkServerTests）
TEST_RUNNER_CI=true xcodebuild test \
  -project ArkServer.xcodeproj \
  -scheme ArkServer \
  -destination 'platform=macOS' \
  -parallel-testing-enabled NO

# 共有コアパッケージ（MediaServerKit）
swift test --package-path Packages/MediaServerKit
```
