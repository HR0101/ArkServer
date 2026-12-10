# 更新履歴

[← README に戻る](../README.md)

大きな更新の記録です．各バージョンの変更点は [GitHub Releases](https://github.com/HR0101/ArkServer/releases) も参照してください．

## 目次

- [更新履歴](#更新履歴)
  - [2026-12-10 サーバーのセキュリティ強化（リリース前）](#2026-12-10-サーバーのセキュリティ強化リリース前)
  - [2026-12-02 v1.0.3・v1.0.4](#2026-12-02-v103v104)
  - [2026-11-16〜25 v1.0.1・v1.0.2](#2026-11-1625-v101v102)
  - [2026-11-03〜06 ミュージックビデオ](#2026-11-0306-ミュージックビデオ)
  - [2026-10-28〜29 v1.0.0 と ArkServer への改名](#2026-10-2829-v100-と-arkserver-への改名)
  - [2026-08〜09 リモコン・削除の統一・差分動画](#2026-0809-リモコン削除の統一差分動画)
  - [2026-07 ショートカット・デザイン刷新・構成の整理](#2026-07-ショートカットデザイン刷新構成の整理)
  - [2026-07-06 データ保護・堅牢化アップデート](#2026-07-06-データ保護堅牢化アップデート)

## 更新履歴

### 2026-12-10 サーバーのセキュリティ強化（リリース前）

`main` には入っていますが，まだリリースされていません（最新のリリースは v1.0.4）．

- **Host と Origin の検証**を追加（DNS Rebinding・CSRF 対策）．独自ドメインや Tailscale の名前で接続する場合は，許可する名前を設定する（[API](api.md#認証とセキュリティ)）[#154](https://github.com/HR0101/ArkServer/pull/154)
- 認証 Cookie をサーバーが `HttpOnly; SameSite=Strict` で発行するように変更．ブラウザの JavaScript から PIN を読めなくなった
- すべての応答に `Content-Security-Policy` などのセキュリティヘッダを付与
- **`?pin=` クエリ**を，サムネイルと動画の取得（`GET /thumbnail/:id`，`GET /video/:id`）だけに限定
- サムネイルの `time=` の不正値（`NaN`・負数・巨大な値）によるクラッシュと，ファイルの作り放題を防止．同時に処理する数とキャッシュの枚数にも上限を設けた
- 総当たり対策の記録に上限（1,024 件）と有効期間（1 時間）を設けた
- 動画のプロキシ削除と動画削除（`/deleteVideos`）を，削除系の認可に引き上げ

### 2026-12-02 v1.0.3・v1.0.4

- 通常再生で，**スペースキーの長押し**の間だけ 2 倍速で再生（音の高さは維持）[#73](https://github.com/HR0101/ArkServer/pull/73)
- アプリ内アップデートで，**ダウンロードの進み具合**が表示されない不具合を修正 [#71](https://github.com/HR0101/ArkServer/pull/71)
- README をスクリーンショット付きで作り直し，詳しい説明を `docs/` へ分割 [#74](https://github.com/HR0101/ArkServer/pull/74)

### 2026-11-16〜25 v1.0.1・v1.0.2

- 配布する DMG を **Developer ID で署名し，Apple の公証**を通すように変更 [#70](https://github.com/HR0101/ArkServer/pull/70)
- アプリ内アップデートが，ボタンを押すだけで **ダウンロード・検証・差し替え・再起動**まで行うように変更．リリースノートも整形して表示 [#72](https://github.com/HR0101/ArkServer/pull/72)

### 2026-11-03〜06 ミュージックビデオ

- **ミュージックビデオ**機能を追加．曲の拍と盛り上がりに合わせて，ライブラリの動画を自動で編集する [#60](https://github.com/HR0101/ArkServer/pull/60)
  - 曲の構造と，動画の動きの強いところを解析 [#64](https://github.com/HR0101/ArkServer/pull/64)．強い拍に，動画の動きを合わせてカットを選ぶ [#65](https://github.com/HR0101/ArkServer/pull/65)
  - 曲と素材を，画面全体で探せるブラウザーに変更 [#66](https://github.com/HR0101/ArkServer/pull/66)．プレビューと 3 つの操作パネルに画面を整理 [#67](https://github.com/HR0101/ArkServer/pull/67)．段階を調整できるパラメーターバーを導入 [#68](https://github.com/HR0101/ArkServer/pull/68)
  - 素材動画の音量調整と，声などの音の成分を残す・消す調整を追加 [#69](https://github.com/HR0101/ArkServer/pull/69)．この処理のため，`VoiceSeparationKit` パッケージを追加
  - 試聴，全画面のプレビュー，書き出し先のアルバム選択を追加 [#61](https://github.com/HR0101/ArkServer/pull/61)
- 設定画面を，サイドバーで切り替えるページ式に刷新．デザインシステムを統一 [#61](https://github.com/HR0101/ArkServer/pull/61)
- 認証をオフにして「削除時のみ PIN」を使っているときも，PIN の**総当たり制限**が効くように修正 [#58](https://github.com/HR0101/ArkServer/pull/58)
- ブラウザ UI のボタンの読みやすさと文字組み，再生状態の表示を改善 [#57](https://github.com/HR0101/ArkServer/pull/57)

### 2026-10-28〜29 v1.0.0 と ArkServer への改名

- アプリの名前を **ArkServer** に変更 [#43](https://github.com/HR0101/ArkServer/pull/43)
- **アプリ内アップデート**（GitHub Releases の確認とダウンロード）と，配布のワークフローを追加 [#41](https://github.com/HR0101/ArkServer/pull/41)
- 視聴状態の同期（`WebSyncStore`）と `WatchStateStore` の**デッドロック**を解消 [#42](https://github.com/HR0101/ArkServer/pull/42)
- 「続きを見る」アルバムの追加と，動画プレーヤーの機能の拡充 [#30](https://github.com/HR0101/ArkServer/pull/30)．ループ再生の冒頭・末尾の黒い画面を飛ばす機能 [#31](https://github.com/HR0101/ArkServer/pull/31)
- **プレビュー巡回・シーンシャッフル再生**と，表紙付きのアルバム一覧ページ [#33](https://github.com/HR0101/ArkServer/pull/33)
- **マイチャンネル・気分ミックス・時間指定再生・場面ストック** [#35](https://github.com/HR0101/ArkServer/pull/35)（[説明](scene-tools.md)）
- 画面の刷新：ガラス調マテリアルとライブラリ・ダッシュボードの操作性 [#32](https://github.com/HR0101/ArkServer/pull/32)，単色キャンバスと接続用の QR コード [#34](https://github.com/HR0101/ArkServer/pull/34)，主要な移動先を常設のレールに集約 [#36](https://github.com/HR0101/ArkServer/pull/36)，サイドバー上部の整理 [#37](https://github.com/HR0101/ArkServer/pull/37)，文字の階層（タイポグラフィ）の統一 [#38](https://github.com/HR0101/ArkServer/pull/38)

### 2026-08〜09 リモコン・削除の統一・差分動画

- Mac の再生画面を別の端末から操作する**リモコン**を追加（`/remote/playback`）[#16](https://github.com/HR0101/ArkServer/pull/16) [#21](https://github.com/HR0101/ArkServer/pull/21)（[API](api.md#リモコンリモート再生)）
- メディアの削除の操作を統一 [#23](https://github.com/HR0101/ArkServer/pull/23)
- ライブラリの保存先を準備できないときに，空のライブラリで続けず，安全に止まるように修正 [#20](https://github.com/HR0101/ArkServer/pull/20) [#22](https://github.com/HR0101/ArkServer/pull/22)
- **差分動画**（同じ動画の別版）の探索と，プレーヤー・ライブラリの改善 [#27](https://github.com/HR0101/ArkServer/pull/27)．差分の切り替えをすぐ切り替わる形に [#25](https://github.com/HR0101/ArkServer/pull/25)（クロスフェードは取りやめ [#24](https://github.com/HR0101/ArkServer/pull/24)）．差分再生に BGM の音量補正と拍に合わせた切り替えを追加 [#28](https://github.com/HR0101/ArkServer/pull/28)
- 動画のループ再生で黒い画面が出にくいように改善 [#29](https://github.com/HR0101/ArkServer/pull/29)
- macOS の CI（GitHub Actions）を追加 [#15](https://github.com/HR0101/ArkServer/pull/15)

### 2026-07 ショートカット・デザイン刷新・構成の整理

- プレーヤーの**ショートカットを自由に設定**できる機能 [#1](https://github.com/HR0101/ArkServer/pull/1)．数字キーとシークバーの連動の不具合を修正 [#3](https://github.com/HR0101/ArkServer/pull/3)
- ホーム画面のネオモーフィズム調への刷新 [#2](https://github.com/HR0101/ArkServer/pull/2) と，黒基調のテーマの切り替え [#5](https://github.com/HR0101/ArkServer/pull/5)
- **クイックルック・ラフ画の検出・類似メディアの整理**と，同時再生の強化 [#8](https://github.com/HR0101/ArkServer/pull/8)
- 動画の終了ショートカット [#11](https://github.com/HR0101/ArkServer/pull/11)，macOS のメニューバーからの操作 [#12](https://github.com/HR0101/ArkServer/pull/12)
- 再生から戻ったときに，一覧の状態を復元 [#13](https://github.com/HR0101/ArkServer/pull/13) [#14](https://github.com/HR0101/ArkServer/pull/14)
- アルバムの追跡で，同じアルバム同士が衝突する不具合を修正 [#4](https://github.com/HR0101/ArkServer/pull/4)
- ソースを機能単位の MVVM 構成に整理 [#9](https://github.com/HR0101/ArkServer/pull/9)．起動時の処理を後回しにして，起動を軽くした [#10](https://github.com/HR0101/ArkServer/pull/10)

### 2026-07-06 データ保護・堅牢化アップデート

公開品質を目指した集中的な監査で、データ消失につながる問題と「想定しにくいバグ」を修正。

**データ保護（クレームレベルの修正）**

- `library.json` 破損時に空のライブラリで上書きしてしまう問題を修正。壊れたファイルは `library.corrupted-<日時>.json` に必ず退避し、**3世代ローテーションのバックアップ**（`library.backup.json` / `.2` / `.3`）から自動復元する。空に近いデータや新しいスキーマのデータではバックアップを更新しない（汚染防止）
- ライブラリが空の状態で孤児ファイル整理（`cleanUpOrphanedFiles`）が走ると `Videos/` 内の実ファイルを全削除しうるカスケードをガードで遮断
- リモート（iOS/Web）から「すべての動画/画像から外す」を実行すると実ファイルまで完全削除されていた経路を**ゴミ箱行き**に変更。完全削除は明示的な「完全に削除」操作のみ
- ライブラリから削除したとき、**アプリ管理外の元ファイル（フォルダインポートの参照元）には一切触れない**よう変更（以前は Finder のゴミ箱へ移動していた）
- アプリ内の削除操作全般で「ゴミ箱に入れる / 完全に削除」を必ず確認ダイアログで選択させるよう統一
- **二重起動検出**（`flock`）: Xcode 実行と通常起動などが同じライブラリを同時に開いた場合、後から起動した側は保存を一切行わず警告して終了（後勝ち上書きによるサイレント消失防止）
- 保存書き込みを専用直列キュー＋世代番号で直列化し、デバウンス保存とフラッシュ保存の追い越しレース（古い内容が後から勝つ）を排除。完全削除の直後はデバウンスを待たず即時書き込み

**想定しにくいバグの修正**

- パス判定の `hasPrefix` 境界バグ（`VideoServerForMac_Media_backup` のような兄弟フォルダをアプリ管理と誤判定）を修正
- リンク切れシンボリックリンクが毎起動修復に失敗し続ける問題（`fileExists` がリンクを辿る仕様との非対称）を修正
- 変更系 API（アルバム作成/削除/移動/完全削除）が反映前に成功応答を返し、直後の取得に古い状態が返る問題を修正（反映完了を待って応答）
- HTTP ルートが videos / albums を別々のロックで読むことによる不整合応答を、単一スナップショットの原子的読み取りに統合
- サムネイル/プロキシのファイル名をパース済み UUID の正規形で統一（大文字小文字を区別するボリューム対策）
- `fileHash` に計算時点のファイル更新日時を持たせ、中身が変わったファイルの古いハッシュを使い続けない（重複チェックの誤判定防止）
- `getIPAddress` が Parallels/Docker 等の仮想ブリッジを拾う問題を修正（en 番号の小さい順を優先、リンクローカル除外）
- ゴミ箱の `trashedDate` が時計変更で未来になった場合に現在時刻へ丸めて自己修復
- アクセスログに PIN がクエリごと平文で残る問題を修正（`pin=****` にマスク）
- Bonjour 公開失敗・名前衝突リネームをステータス表示で可視化（`didNotPublish` 実装）
- `library.json` に `schemaVersion` を導入。新しい形式のデータを旧ビルドの書き戻しから守る
- 大量インポート中の進捗表示が1件ごとに全体再描画を起こしていた問題を修正（25件ごとに間引き）
- `/server/status` が `maxUploadBytes` を公開し、クライアントが送信前にサイズ超過を弾けるように（Swifter はボディを全てメモリ展開するため、サーバー側チェックだけではメモリ枯渇を防げない）

**新機能**

- **詳細設定シート**（サイドバーの歯車アイコン）: インポート時コピー/参照の切替、ゴミ箱自動削除期限（なし/30日/90日）、リンク切れ自動整理、認証オフ時も削除系 API に PIN 要求、サーバー表示名、アップロード上限、自動重複チェック間隔、インポート並列数、サムネイルキャッシュ上限、エクスポート形式
- **エクスポート機能**: 選択メディア/アルバム/フォルダ丸ごとを、アルバム階層とファイル名を再現して任意フォルダへコピー書き出し（元ファイル紛失に備える安全弁）
- サイドバー: アルバムの複数選択→新規フォルダにまとめる、フォルダへのドラッグ＆ドロップ移動、フォルダタイトルクリックで開閉、選択中アルバムの自動展開
