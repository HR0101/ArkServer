# HTTP API

[← README に戻る](../README.md)

iPhone アプリやブラウザ UI が使っている HTTP API です．ここに載っているルートは，実装（`ArkServer/Features/Server/Services/`）と突き合わせるテスト（`APIDocsDriftTests`）で，書き漏れや書き間違いを検出しています．

## 目次

- [共通の決まり](#共通の決まり)
- [Web UI と公開ルート](#web-ui-と公開ルート)
- [ライブラリの閲覧](#ライブラリの閲覧)
- [動画・画像の配信](#動画画像の配信)
- [アルバムと動画の変更](#アルバムと動画の変更)
- [ゴミ箱](#ゴミ箱)
- [アップロード](#アップロード)
- [視聴状態の同期](#視聴状態の同期)
- [リモコン（リモート再生）](#リモコンリモート再生)
- [サーバーの状態と停止](#サーバーの状態と停止)
- [認証とセキュリティ](#認証とセキュリティ)

## 共通の決まり

- **認証が要るルート**：PIN 認証が有効なときは，次の「公開ルート」を除くすべてのルートで PIN が必要です．PIN が無い，または違うときは `401`（本文 `{"error":"auth_required"}`，ヘッダ `WWW-Authenticate: PIN`）を返します．サムネイルも認証が必要です．
- **削除系**：ゴミ箱の空にする操作やアルバム削除などは，PIN 認証がオフでも「削除時のみ PIN」の設定で PIN を求めることがあります（[削除系の認可](#認証とセキュリティ)）．表では「削除系」と書いています．
- **IDの形**：`:id` はすべて UUID です．UUID として読めない値は `400`（または `404`）になります．
- **本文**：リクエストの本文は JSON です（`/upload` を除く）．特に書いていない成功の応答は，短い文字列（`Created`，`Moved successfully` など）です．

## Web UI と公開ルート

PIN なしで呼べるルートです．

| メソッド | パス | 説明 |
|---|---|---|
| GET | `/` | ブラウザ用 Web UI |
| GET | `/manifest.webmanifest` | Web UI を「ホーム画面に追加」するときの定義 |
| GET | `/pwa-icon.png` | 同じときのアイコン（アイコンが無いときは `404`） |
| POST | `/login` | Web UI のログイン．ヘッダ `X-Auth-PIN` が正しければ，`HttpOnly` の認証 Cookie を発行 |

## ライブラリの閲覧

| メソッド | パス | 説明 |
|---|---|---|
| GET | `/albums` | アルバム一覧（JSON）．`id`，`name`，`videoCount`（ゴミ箱の分は数えない），`type`（`video` / `photo` / `mixed`），`coverVideoID` |
| GET | `/albums/:id/videos` | アルバム内のメディア一覧（JSON）．`id`，`filename`，`duration`，`importDate`，`creationDate`，`mediaType`，`parentAlbumID`，`fileSize`，`modificationDate`，`accessDate` |
| GET | `/albums/:id/variants?tolerance=0.2&distance=10&title=4` | アルバム内の差分動画（同じ動画の別版）を探す．`{state, scanned, total, groups}` を返す．`state` が `scanning` の間は，指紋を作っている途中なので，繰り返し問い合わせる．`groups` の各要素は `id`，`duration`，`videoIDs` と，まとまった根拠の実測値 |

## 動画・画像の配信

| メソッド | パス | 説明 |
|---|---|---|
| GET | `/video/:id?q=original\|1080p\|540p` | 動画のストリーム（`Range` 対応）．プロキシがあればそれを，無ければオリジナルを返す |
| GET | `/video/:id/prepare?q=1080p` | プロキシをオンデマンドで生成し，進み具合を返す．`{state, progress, message}`．`state` は `generating` / `ready` / `failed`．失敗したあとに `retry=true` を付けると，作り直す |
| DELETE | `/video/:id/proxy` | オンデマンドプロキシを削除（視聴終了時のクリーンアップ）．削除系 |
| GET | `/thumbnail/:id` | サムネイル（JPEG）．`?time=秒` で動画の指定位置（1 秒単位に丸め，動画の長さまで）．`?original=true` で元の大きさに近いもの，`&max=ピクセル` で長辺（400〜3000）を指定 |

## アルバムと動画の変更

| メソッド | パス | 説明 |
|---|---|---|
| POST | `/albums/create` | アルバム作成．`{name, type}`（`type` は `video` / `photo` / `mixed`．ほかの値は `video` 扱い） |
| POST | `/albums/:id/rename` | アルバム名の変更．`{name}`（前後の空白を除いて 1〜80 文字）．同じ名前が既にあれば `409`，システムのアルバムは `400` |
| DELETE | `/albums/:id` | アルバム削除．システムのアルバム（ALL VIDEOS / ALL PHOTOS）は `400`．削除系 |
| POST | `/albums/delete` | アルバムをまとめて削除．`{albumIds, contentDisposal}`．`contentDisposal` は `keep`（中身はライブラリに残す）/ `appTrash`（アプリのゴミ箱）/ `complete`（完全に削除）/ `systemTrash`（Mac のゴミ箱）．`{deletedAlbumIDs, systemTrashResult}` を返す．削除系 |
| POST | `/move` | 動画をアルバム間で移動．`{videoIds, sourceAlbumId, targetAlbumId}` |
| POST | `/deleteVideos` | 動画を指定のアルバムから外す．`{videoIds, albumId}`．ALL VIDEOS / ALL PHOTOS から外すと，ゴミ箱へ移動する．削除系 |
| POST | `/deleteVideosCompletely` | 動画を完全に削除．`{videoIds}`．削除系 |
| POST | `/moveVideosToSystemTrash` | 動画の実ファイルを Mac のゴミ箱へ移す．`{videoIds}`．`{movedVideoIDs, failures}` を返す．削除系 |

## ゴミ箱

| メソッド | パス | 説明 |
|---|---|---|
| GET | `/trash` | ゴミ箱の動画の一覧（`/albums/:id/videos` と同じ形） |
| POST | `/trash/restore` | ゴミ箱から戻す．`{videoIds}` |
| DELETE | `/trash` | ゴミ箱を空にする（完全に削除）．削除系 |

## アップロード

| メソッド | パス | 説明 |
|---|---|---|
| POST | `/upload` | ファイルの取り込み．本文はファイルそのもの．ヘッダ `X-Filename`（パーセントエンコードしたファイル名，必須），`X-Album-Id`（取り込み先のアルバム．省略すると ALL VIDEOS）．上限を超えると `413`．上限は `/server/status` の `maxUploadBytes` で分かる（設定で変更でき，既定は 20 GiB） |

## 視聴状態の同期

ブラウザ，iPhone，Android で，視聴位置・履歴・お気に入りを共有します．

| メソッド | パス | 説明 |
|---|---|---|
| GET | `/sync` | サーバーに保管している状態（JSON）．`schemaVersion`，`updatedAt`，`progress`，`favorites`，`history`，`historyRemoved`，`shortsFavs`．応答はキャッシュさせない（`Cache-Control: no-store`） |
| PUT | `/sync` | クライアントの状態を送る．サーバー側の保管分とマージして，マージ後の全体を返す（直後に `GET` し直す必要はない）．本文は 1 MiB まで（超えると `413`） |
| POST | `/sync` | `PUT /sync` と同じ．ページを閉じる直前に `navigator.sendBeacon` で送るための別名（`sendBeacon` は `POST` しか使えない） |

## リモコン（リモート再生）

Mac の通常再生画面を，別の端末から操作します．

| メソッド | パス | 説明 |
|---|---|---|
| GET | `/remote/playback` | 再生状態．`isAvailable`，`videoID`，`title`，`currentTime`，`duration`，`isPlaying`，`volume`，`isMuted`，`canPlayPrevious`，`canPlayNext`．プレイヤーが無いときは `isAvailable` が `false` |
| POST | `/remote/playback/open` | Mac で動画を再生し始める．`{videoID, albumID}`（`albumID` は省略可．省略すると ALL VIDEOS を再生リストにする）．動画が無い，ゴミ箱にある，または動画でないときは `404` |
| POST | `/remote/playback/command` | 再生中のプレイヤーを操作する．`{action, value}`．`action` は `play` / `pause` / `togglePlayback` / `seekTo`（`value` は秒）/ `seekBy`（`value` は秒．負なら戻る）/ `previous` / `next` / `setVolume`（`value` は 0〜1．範囲外は丸める）/ `toggleMute` / `close`．成功すると，操作後の再生状態を返す．プレイヤーが無いとき，`seekTo` / `seekBy` / `setVolume` で `value` が無い（または数でない）とき，前後の動画が無いのに `previous` / `next` を送ったときは `409` |

## サーバーの状態と停止

| メソッド | パス | 説明 |
|---|---|---|
| GET | `/server/status` | 稼働時間と，アップロードの上限（JSON）．`{uptime, maxUploadBytes}`．`uptime` は秒 |
| POST | `/server/shutdown` | サーバーを完全終了．削除系 |

## 認証とセキュリティ

- **PIN の渡し方**：ヘッダ `X-Auth-PIN` を基本とします。Web UI は `POST /login` で発行される Cookie `pin`（`HttpOnly; SameSite=Strict`）を使います。
- **`?pin=` クエリ**：ヘッダを付けられない画像・動画の取得に限り，`GET /thumbnail/:id` と `GET /video/:id` でだけ受け付けます。その他の API では無効です（URL は履歴やログに残りうるため）。
- **削除系の認可**：`/server/shutdown`，`DELETE /albums/:id`，`POST /albums/delete`，`/deleteVideos`，`/deleteVideosCompletely`，`/moveVideosToSystemTrash`，`DELETE /trash`，`DELETE /video/:id/proxy` は，PIN 認証がオフでも，設定「削除時のみ PIN」がオンなら PIN を求めます。
- **Host の検証（DNS Rebinding 対策）**：Host ヘッダが IP アドレス，`localhost`，ドットを含まない名前，`*.local`，この Mac のホスト名のいずれかでないと `403` を返します。独自ドメインや Tailscale の名前で接続する場合は，ターミナルで次のように許可する名前を足します（カンマ区切り，アプリを起動し直すと有効．[外出先から使う](remote-access.md)も参照）。

  ```bash
  defaults write hr.AllServerForMac extraAllowedHostNames "ark.example.net,mac.tailnet.ts.net"
  ```

- **Origin の検証（CSRF 対策）**：ブラウザが `Origin` を付けたリクエストは，Host と同じオリジンのものだけ通します。アプリ（Origin なし）には影響しません。
- **セキュリティヘッダ**：すべての応答に `Content-Security-Policy`，`X-Content-Type-Options: nosniff`，`X-Frame-Options: DENY`，`Referrer-Policy: no-referrer` を付けます。
- **総当たり対策**：IP ごとに失敗を数えて指数的にロックします。記録は最大 1,024 件で，最後の失敗から 1 時間たつと忘れます。
