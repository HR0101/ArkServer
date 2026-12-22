# 開発者向け情報

[← README に戻る](../README.md)

ビルドに必要な環境，テスト方法，データの保存場所，ソースコードの構成をまとめています．

## 目次

- [動作環境](#動作環境)
- [ビルドと起動](#ビルドと起動)
- [テストの実行](#テストの実行)
- [データの保存場所](#データの保存場所)
- [ログ](#ログ)
- [HTTP サーバーの実装（Hummingbird 2）](#http-サーバーの実装hummingbird-2)
- [ソース構成](#ソース構成)
- [本番のユーザーがいる状態での変更の出し方](#本番のユーザーがいる状態での変更の出し方)

## 動作環境

- macOS 15.5 以降
- Xcode（Swift / SwiftUI）
- 依存パッケージ:
  - 外部（SwiftPM）: [Hummingbird](https://github.com/hummingbird-project/hummingbird) 2.29.0（`Apache-2.0`，SwiftNIO など Swift Server 系のパッケージを含む），[GRDB.swift](https://github.com/groue/GRDB.swift) 7.12.1（`MIT`）．ライセンス全文は `ArkServer/Resources/THIRD_PARTY_LICENSES.txt`（`LicenseAttributionTests` が，`Package.resolved` の依存がすべて載っていることを確かめます）
  - ローカルパッケージ: `Packages/MediaServerKit`（セキュリティポリシー・リクエスト検証・サムネイル時刻パース），`Packages/VoiceSeparationKit`（倍音除去・成分分離・SoundAnalysis による発話区間検出）
- App Sandbox: **無効**（`launchctl` / `pmset` / LaunchAgent 書き込みのため）．`ArkServer/ArkServer.entitlements` の定義は現在空（`<dict/>`）です．

## ビルドと起動

1. `ArkServer.xcodeproj` を Xcode で開く
2. ターゲット `ArkServer` を実行（▶）
3. アプリ画面で **ポート番号**（既定 8080）を確認し「開始」を押す
4. 同じ Wi‑Fi 上の iPhone で VideoPlayer を開くと，サーバーが自動的に一覧に出ます

> スケジュール起動を使う場合は，ビルドしたアプリを `/Applications` など**固定の場所**へ配置してから設定画面で「適用」してください（LaunchAgent plist にアプリのパスを書き込むため）．

## テストの実行

Xcode から `ArkServer` スキームのテストを実行するか，ターミナルから `xcodebuild` / `swift test` を実行します．

```bash
# macOS アプリ本体と ArkServerTests を実行（CI 用環境変数付き）
TEST_RUNNER_CI=true xcodebuild test \
  -project ArkServer.xcodeproj \
  -scheme ArkServer \
  -destination 'platform=macOS' \
  -parallel-testing-enabled NO

# ローカル Swift パッケージの単体テスト
swift test --package-path Packages/MediaServerKit
swift test --package-path Packages/VoiceSeparationKit
```

### Web クライアントの型チェック（#56 の段階 2）

Web クライアントの型定義と境界バリデータ（`Tools/WebClientCheck/`）は，TypeScript の `strict` で型チェックします．
TypeScript のバージョンは `package.json` で固定し，`package-lock.json` を追加してあります．CI でも同じコマンドを実行し，失敗すれば CI も失敗します．
Node.js は開発と CI だけで使い，配布するアプリには含まれません（利用者の Mac に Node.js は要りません）．

```bash
cd Tools/WebClientCheck
npm ci --ignore-scripts   # ロックファイルの版をそのまま入れる。スクリプトは実行しない
npm run typecheck
```

今の対象は次の 2 つです．

- `src/api_contracts.ts` と `types.d.ts`: TypeScript の `strict`（`tsconfig.json`）．
- `client.js` 本体（約 4,100 行）: JavaScript のまま `checkJs` と `strict`（`tsconfig.client.json`）．型は JSDoc のコメントと，`el` の別名（`elInput` / `elSelect` / `elButton`）で付けています．画面の状態（`state`）と，サーバーが返す動画・アルバム（`MediaItem` / `AlbumInfo`）も，JSDoc の `@typedef` で型を付けています．どれも実行時の動作は同じです．

`el('x')` は `null` ではなく要素を返す型にしています．`el` に書いた id が `index.html` にあることは，`WebClientElementIDTests` が確かめます．
形が決まらない値は，`@ts-ignore` で隠さず，`unknown` にして，使う側で型を確かめてから使います（`client.js` に明示的な `any` は残っていません）．
サーバーから来る JSON（`/sync` と `/remote/playback`）は，`SyncDocWire` と `RemoteSnapshotWire` の `@typedef` で，形を主張します．これは検証済みではなく，使う側の `|| 0` などの防御は残してあります．
`client.js` を `.ts` へ移す作業は，次の段階です．

## データの保存場所

| 種類 | パス |
|---|---|
| ライブラリ DB | `~/Movies/MacVideoServerData/library.sqlite`（設定で JSON に戻すと `library.json`） |
| 取り込み動画 | `~/Movies/MacVideoServerData/Videos/` |
| サムネイル | `~/Movies/MacVideoServerData/Thumbnails/` |
| プロキシ（一時） | `~/Movies/MacVideoServerData/Proxies/` |
| HLS セグメント（一時・上限 1 GiB・サーバー起動時に消去） | `~/Movies/MacVideoServerData/HLS/` |
| 差分検出のフレーム指紋 | `~/Movies/MacVideoServerData/VariantSignatures.json`（作り直せるので消しても可） |
| 視聴位置・履歴・お気に入り（クライアント共有） | `~/Movies/MacVideoServerData/websync.sqlite`（1世代前は `websync.backup.sqlite`．JSON に戻すと `websync.json`） |
| ダウンロード取込先 | `~/Downloads/VideoServerForMac_Media/` |

### 保存先を変える（#174）

ライブラリの保存先（上表の `~/Movies` の部分）は，設定画面の「データ」→「ライブラリの保存先」から変えられます．
選んだ「親フォルダ」の下に `MacVideoServerData` を作って使います（外付けディスクなどに置けます）．
起動時に保存先を準備できないときのエラー画面にも，「保存先を選び直す…」があります．

- **次回の起動から**新しい場所を使います．選んだ場所は `UserDefaults` の `library.storageParentPath` に保存します．
- **既存のライブラリは，移動も削除もしません．** 元の場所のデータは，そのまま残ります．
  選んだ場所に既存の `MacVideoServerData/library.sqlite` か `library.json` があれば，それを開きます．無ければ，空のライブラリで始まります．
  これまでのライブラリを新しい場所へ移すときは，Finder で `MacVideoServerData` フォルダごとコピーしてから，保存先を変えてください．
- 優先順位は，テスト用の環境変数 `ARKSERVER_DATA_PARENT`（常に最優先）→ 利用者が選んだ保存先 → 標準の `~/Movies` です．
- 選んだ場所が使えない（外付けディスクが未接続など）ときは，空のライブラリで続けず，エラー画面で止まります（上の保護がそのまま働きます）．
- **ダウンロード取込先**（`~/Downloads/VideoServerForMac_Media/`）は，この設定では変わりません．
- 標準に戻すには，設定画面の「標準に戻す」を押します（`defaults delete <バンドル ID> library.storageParentPath` でも戻せます）．

起動時に上記の保存先を準備できない場合は，空のライブラリで処理を続けず，ライブラリ読み込みとHTTPサーバーを停止します．画面に表示される対象パスとエラー理由を確認し，フォルダの読み書き権限，ディスクの空き容量，保存先ボリュームの接続状態を解決してからアプリを再起動してください．

## ログ

ログ出力は `print` を使わず，`OSLog` の `Logger` に統一しています．`ArkServer/Common/Utilities/AppLog.swift` に用途別の `Logger`（`server`，`import`，`drop`，`export`，`duplicate`，`playback`，`library-persistence`，`websync`，`WebClient`，`access`）があるので，新しいログはここから出します．`print` を足すとテスト（`AccessLoggingTests`）が失敗します．

ログは Console.app，または次のコマンドで見られます．

```bash
log stream --level info --predicate 'subsystem == "hr.AllServerForMac"'
```

`Logger` の文字列は，リリースビルドでは既定で伏せ字（`<private>`）になります．ファイル名やパスは利用者のデータなので，既定のままにします．件数や状態のように，個人情報を含まない値だけ `privacy: .public` にしてください．

### アクセスログ（ファイル）

HTTP サーバーは，1 リクエスト 1 行で `~/Library/Logs/ArkServer/access.log` に追記します．

```text
2026-12-10T11:30:37.782Z 192.168.0.5 GET /thumbnail/0F3A… 200 12ms
```

| 項目 | 内容 |
|---|---|
| 残すもの | 時刻（UTC），接続元 IP，メソッド，パス，ステータス，所要時間（ハンドラが応答を返すまで） |
| 残さないもの | クエリ（`?pin=` を含む），`X-Auth-PIN` ヘッダー，Cookie |
| 上限 | 1 ファイル 5 MiB．超えると `access.log.1` へ回し，3 世代まで残す（合計で最大 20 MiB 程度） |
| 権限 | フォルダは 0700，ファイルは 0600（接続元 IP とパスが残るため） |

リクエストに改行などの制御文字を混ぜても，ログは 1 件 1 行のままです（偽のログ行を作られないようにしています）．書き込みに失敗しても，サーバーは止まらず，原因を `access` カテゴリの `OSLog` に残します．

置き場所は，環境変数 `ARKSERVER_LOG_DIR` で変えられます．`ARKSERVER_DATA_PARENT` を使っているとき（テストや確認用の隔離環境）は，その下の `Logs/` に置き，実際のログを汚しません．

### 診断バンドルと死活監視

- **診断バンドル**: メニュー「サーバー」→「診断バンドルを書き出す…」で ZIP を作ります．不具合の報告に添付するためのものです．中身は `report.txt`（アプリ・環境・ライブラリの件数・ストレージの使用量），`access.log`（直近 2,000 行），`update.log`（直近 500 行）だけです．IP の最後の 1 つ（IPv6 は全体），ホームのパス，`pin=` の値は伏せます．動画やアルバムの名前，PIN，接続先の URL は含めません．実装は `Features/Diagnostics/` と `MediaServerKit` の `Diagnostics.swift` です．
- **`GET /healthz`**: 監視ツール向けです．PIN なしでは `{"status":"ok"}`（`ok` / `degraded` / `error`）だけを返し，有効な PIN（認証オフなら無条件）があれば，稼働時間・ライブラリの状態・ディスクの空きも返します．ライブラリを使えない（`error`）ときだけ 503 です．

## HTTP サーバーの実装（Hummingbird 2）

ブラウザ UI と iPhone アプリ向けの HTTP サーバーは [Hummingbird 2](https://github.com/hummingbird-project/hummingbird)（SwiftNIO 上）で動きます（#119）．以前の Swifter 版は，v1.0.7 で既定を Hummingbird 版にして問題が出ないことを確かめたあと，削除しました（設定 `serverEngine` と起動引数 `-serverEngine` も無くなりました．以前の版へ戻すときは，v1.0.6 以前のアプリを使います）．

- **ルート**: `ArkServer/Features/Server/Hummingbird/` にあります（`HummingbirdServerEngine`: 土台・ログイン・認証なしのルート，`HBLibraryRoutes`: 軽い API，`HBMediaRoutes`: 動画・サムネイル・アップロード・削除）．セキュリティヘッダー，Host/Origin の検証，PIN 認証，アクセスログは `HBMiddleware`．
- **共有ロジック**: 認可・検証・応答の組み立ては `ServerAPI` / `MediaAPI` / `LibraryAPI`（アプリ側）と `MediaServerKit`（パッケージ）にあり，HTTP の実装に依存しません．
- **今どちらで動いているか**: 診断バンドルの `serverEngine` は，いつも `hummingbird` です（バンドルの形式を変えないために，項目は残してあります）．
- **API の仕様**: ルートの一覧は [api.md](api.md) にあり，`APIDocsDriftTests` が Hummingbird のルート登録と突き合わせて，書き漏れを検出します．

## ソース構成

macOS アプリは機能単位の MVVM 構成に加え，ドメイン固有の再利用ロジックを `Packages/` へ切り出しています．プロジェクトは Xcode の `PBXFileSystemSynchronizedRootGroup` を使用しているため，`ArkServer/` や `ArkServerTests/` 配下へ新規ファイルを追加した際に `project.pbxproj` の手動編集は通常不要です．

```text
.
├── ArkServer/
│   ├── App/
│   │   ├── Models/          # アプリ全体の画面選択など
│   │   ├── ViewModels/      # Feature間の依存を組み立てる AppViewModel
│   │   └── Views/           # ルート画面とウィンドウ設定
│   ├── Common/
│   │   ├── DesignSystem/    # 色，余白，共通ViewModifier，設定UI部品
│   │   ├── Utilities/       # 画像処理，排他制御などの汎用処理
│   │   └── Views/           # 複数Featureで使う共通View
│   └── Features/
│       ├── Dashboard/       # ホーム画面・接続情報カード
│       ├── Library/         # ライブラリ管理・取り込み・アルバム・グリッド表示
│       ├── MediaAnalysis/   # 差分動画検出・類似メディア探索・落書き整理
│       ├── MusicVideo/      # ミュージックビデオ生成・拍解析・音声分離書き出し
│       ├── Navigation/      # サイドバー遷移・レイアウト骨格
│       ├── Playback/        # 通常/分割/同時/差分/巡回プレイヤー・PiP・リモコン
│       ├── SceneExtraction/ # 動き・変化に基づくシーン抽出とクリップ書き出し
│       ├── Server/          # HTTP サーバー（Hummingbird）・ルート・セキュリティ・同期
│       ├── Settings/        # サイドバー式設定画面・リモートアクセス許可設定・ショートカット
│       ├── Storage/         # ストレージ統計・プロキシ/サムネイルキャッシュ整理
│       └── Updates/         # 自動アップデート・リリースノート表示
├── Packages/
│   ├── MediaServerKit/      # HTTP 認可判定・Host/Origin ガード・サムネイル時刻パース
│   └── VoiceSeparationKit/  # STFT/ピッチ追跡/倍音除去・音楽/効果音分離・発話区間検出
├── ArkServerTests/          # アプリ本体ユニット・結合テスト（Swift Testing / XCTest）
└── ArkServerUITests/        # UI テスト
```

各 Feature は，必要に応じて次のフォルダを持ちます．

| フォルダ | 役割 |
|---|---|
| `Models/` | 永続化データ，値オブジェクト，画面状態の型 |
| `ViewModels/` | 画面状態とユーザー操作を扱う `ObservableObject`（一部は `@Observable` に移行中．#109） |
| `Views/` | SwiftUI による表示と入力イベントの受け渡し |
| `Services/` | HTTP，ファイル I/O，メディア変換などの副作用 |
| `Components/` | Feature 内だけで共有する小さな View や再生部品 |

主要な依存関係は，`AppViewModel` が `LibraryViewModel`，`ServerViewModel`，`PlaybackCoordinator`，`AppSettings`，`WatchStateStore`，`PlaybackSettings` を生成し，`ContentView` から各 Feature へ渡す形です．View は表示とイベント通知を担当し，ライブラリ操作，サーバー制御，ストレージ集計などの状態変更は ViewModel または Service へ集約します．Feature 固有の型を `Common` へ置かず，`Common` から `Features` へは依存させない方針です．

| 主な実装 | 役割 |
|---|---|
| `App/ArkServerApp.swift` | アプリのエントリーポイント |
| `App/ViewModels/AppViewModel.swift` | アプリ全体の依存関係と画面選択の管理 |
| `Features/Library/ViewModels/LibraryViewModel.swift` | ライブラリ状態の基点 |
| `Features/Library/ViewModels/LibraryViewModel+*.swift` | 取り込み，リンクフォルダ，重複検出，保存などの責務別処理 |
| `Features/Server/ViewModels/ServerViewModel.swift` | HTTP サーバー，認証，Bonjour，起動・停止状態の管理 |
| `Features/Server/Services/WebServerRoutes.swift` | API・メディア配信・リモコン操作・ゴミ箱のルート定義 |
| `Features/Server/Services/WebServerSecurity.swift` | `Host` / `Origin` 検証，CSP ヘッダ，`/login` Cookie 認証 |
| `Features/Playback/ViewModels/` | 動画，写真，分割再生，スライドショー，差分切り替えの再生状態 |
| `Features/Playback/Services/SynchronizedPlayerGroup.swift` | 複数 `AVPlayer` の完全同期（同時再生と差分切り替え再生が共有） |
| `Features/Playback/Services/HoldBoostController.swift` | スペースキー長押し 2 倍速再生の状態機械とタイマー制御 |
| `Features/Playback/ViewModels/WatchStateStore.swift` | 視聴位置と再生履歴（実体は `WebSyncStore`＝ブラウザ / iOS / Android と共有） |
| `Features/MediaAnalysis/Models/VariantVideoDetector.swift` | 尺＋複数フレームの知覚ハッシュ＋ファイル名による差分動画の検出 |
| `Features/MusicVideo/` | 音楽の拍・構造解析と素材クリップの自動カット割り・書き出し |
| `Features/SceneExtraction/` | 映像フレーム間の動き変化検出とシーン候補の一括切り出し |
| `Features/Updates/` | GitHub Releases API を使った自動アップデート確認・適用 |
| `Features/Settings/` | 接続・外観・データ保全・サーバー保護・リモートアクセス設定画面 |
| `Features/Storage/ViewModels/StorageViewModel.swift` | 容量集計とストレージ整理操作 |
| `Packages/MediaServerKit/` | サーバーの純粋ロジック（`RequestGuard`, `ServerSecurityPolicy` 等） |
| `Packages/VoiceSeparationKit/` | 歌声/台詞除去と伴奏/効果音分離エンジン（Core Audio/SoundAnalysis 連携） |

## ライブラリと視聴状態の保存方式（#120）

ライブラリ（動画・画像・アルバム）は `library.sqlite`，視聴状態（視聴位置・お気に入り・履歴・タグ・評価・スマートアルバム）は `websync.sqlite` に保存します（SQLite，GRDB，WAL モード）．従来の `library.json`・`websync.json` に戻すこともできます．

```bash
# 従来の JSON に戻す（次の起動から．もとに戻すときはキーを消す）
defaults write hr.AllServerForMac libraryStore json
defaults delete hr.AllServerForMac libraryStore
```

起動引数 `-libraryStore json` でも切り替えられます．`json` 以外（未設定・書き間違い）は SQLite です．

- **初めて SQLite で起動すると，`library.json` と `websync.json` を SQLite へ移します**．一時ファイルに書き，中身が元と一致することを確かめてから本来の名前にします．元の JSON は消さず，書き換えません．移す直前に `library.pre-sqlite.json`・`websync.pre-sqlite.json` へ複製も残します（最初の 1 回だけ．上書きしません）．
- 壊れている `library.json` は，空の SQLite に置き換えず，読み込みを失敗にします．このアプリより新しい形式の `library.json` は，移さずに読み取り専用で開きます．`websync.json` を移せなかったときは，その回は `websync.json` のまま続けます．
- **移したあとの変更は SQLite にだけ保存され，JSON は移した時点のまま古くなります．** json に戻すと，その古い内容で開きます．
- **バックアップ**: ライブラリは，読み込みに成功するたびに `library.backup.sqlite`（`.2`，`.3` まで 3 世代）．視聴状態は，10 分に 1 回 `websync.backup.sqlite`（1 世代）．壊れていたら `〇〇.corrupted-〇〇.sqlite` に退避して，バックアップから戻します（視聴状態は，バックアップが無ければ移す前の `websync.json` から）．
- **バックアップから戻す画面**は，`.sqlite` と `.json` のどちらのバックアップも候補に出し，今の保存方式へ戻します．戻す前に，今の内容を `library.pre-restore-〇〇.sqlite`（JSON なら `.json`）に残します．
- 本物の規模（動画 1,042・画像 22,161・アルバム 514）の複製で試した結果：ライブラリの移行 約 1.4 秒，視聴状態の移行 約 0.07 秒，中身はすべて一致．

## 本番のユーザーがいる状態での変更の出し方

開発に使う Mac と，本番で使うユーザーの Mac は別です．`main` にマージすると，自動リリースが始まり，**本番のユーザーには自動アップデートでそのまま届きます**．段階的な配布や，止める手段はありません．

### 自動アップデートが守ること，守らないこと

| | 内容 |
|---|---|
| 守ること | 署名者（Team ID）とバンドル識別子の検証．置き換えに失敗したときの，アプリ本体の巻き戻し（`AppUpdater.swift`） |
| 守らないこと | ユーザーのデータ（`library.json`，`websync.json` など）の巻き戻し |
| 守らないこと | iPhone アプリ（VideoPlayer，別リポジトリ）との互換．iPhone アプリは，Mac のアップデートとは別に配られる |

開発側のデータと本番のデータは，ユーザーごとの別の保存先なので，混ざりません．影響が出るのは，**更新後の初回起動で，本番のデータに対して走る処理**です．

### 変更の種類と，戻しやすさ

| 種類 | 例 | 戻しやすさ |
|---|---|---|
| 見た目・内部の整理（データも通信も変えない） | `@Observable` への移行，画面の整理 | 直した版を出せば戻る．ただし，出た版は全員に届く |
| データの形式を変える | `library.json` から SQLite への移行，お気に入りの一本化（#100） | **戻りにくい**．古い版に戻すと，新しい版で増えた分が見えない |
| 通信の形を変える | `?pin=` の廃止（#95），iOS の同期（#132） | **相手側（iPhone アプリ）が古いままだと，つながらなくなる** |
| 戻す手段を消す | Swifter の削除（`serverEngine=swifter` が使えなくなった） | 戻せない |

### 出し方（データや通信の形式を変えるとき）

1. **新旧の両方を受け付ける版を先に出す**．古い形式も読める・書ける状態で，新しい形式を足します．古い版に戻しても，データが読める期間を作ります．
2. **新しい形式は，既定オフで出す**．設定で選べるようにして，試してもらってから，既定にします．#120 の SQLite は，この段階（設定 `libraryStore` で選べる．既定は `library.json`）です．
3. **相手のある変更は，受け付ける側を先に直す**．Mac と iPhone アプリの両方に関わるときは，Mac 側で新旧の両方を受け付ける → iPhone アプリを直す → 古い方を廃止する，の順にします．
4. **古い形式の廃止は，別のリリースにする**．新しい形式が行き渡って，戻す必要が無くなってから，古い方をなくします．

### 出す前に確かめること

- 移行は，元のデータを書き換えず，新しい場所に作って検証してから切り替えているか（SQLite への移行は，一時ファイルに書き，件数・ID・並びの一致を確かめてから切り替えます）．
- 移行が失敗したとき，空のデータで続けず，理由を表示して止まるか．
- 古い版が新しい形式のデータを読んだとき，上書きせず，読み取り専用で開くか（`schemaVersion` の比較があります）．
- 本番のユーザーに，更新の前にしてもらうこと（バックアップなど）を，Issue とリリースノートに書いたか．
- 実機で確かめられていないことを，PR とリリースノートに書いたか．

### 本番のユーザーへのお願い（データや通信の形式を変えるリリースの前）

- **更新の前に，`~/Movies/MacVideoServerData` を Finder でコピーして，別の場所に取っておいてください**（動画が大きいときは，`library.json`，`websync.json`，`library.backup*.json` だけでも構いません）．
- iPhone アプリの版を確認してください．通信の形が変わるリリースでは，Mac と iPhone アプリの両方を更新する必要があります．
- 更新後に，ライブラリの件数（動画・アルバム），お気に入り，視聴の履歴が，更新前と同じかを見てください．違うときは，更新を続けず，バックアップから戻して，Issue に知らせてください．
