# HTTP API

[← README に戻る](../README.md)

iPhone アプリやブラウザ UI が使っている HTTP API の一覧です．

## 目次

- [認証ポリシー](#認証ポリシー)
- [HTTP API 一覧](#http-api-一覧)
  - [Web UI・ログイン・死活監視（PIN 不要）](#web-uiログイン死活監視pin-不要)
  - [ライブラリ閲覧・メディア配信](#ライブラリ閲覧メディア配信)
  - [ライブラリ操作・削除](#ライブラリ操作削除)
  - [視聴状態同期](#視聴状態同期)
  - [Mac リモコン再生](#mac-リモコン再生)
  - [手元の端末との連携（Mac リモコンの拡張）](#手元の端末との連携mac-リモコンの拡張)
  - [サーバー制御](#サーバー制御)
  - [ローカル MCP（AI クライアント向け）](#ローカル-mcpai-クライアント向け)
  - [フィルムストリップ（`/video/:id/scrubber`）](#フィルムストリップvideoidscrubber)
- [認証とセキュリティ](#認証とセキュリティ)

## 認証ポリシー

PIN 認証が有効なときは，**次の 5 ルートを除く全エンドポイント**で認可（`X-Auth-PIN` ヘッダまたは `pin` Cookie）が必要です：

- `GET /`（ブラウザ用 Web UI のログイン画面／本体）
- `GET /manifest.webmanifest`
- `GET /pwa-icon.png`
- `POST /login`（フォーム送信された `X-Auth-PIN` を検証し，認証 Cookie を発行するルート）
- `GET /healthz`（死活監視用．PIN なしでは状態の 1 値だけを返す．詳細は後述）

> `GET /thumbnail/:id` と `GET /video/:id` も **PIN 認証の対象** です（免除されません）．`?pin=` クエリでの PIN 指定は受け付けません．ブラウザは `POST /login` の Cookie，iPhone アプリは `X-Auth-PIN` ヘッダーと Cookie で取得します．

---

## HTTP API 一覧

### Web UI・ログイン・死活監視（PIN 不要）

| メソッド | パス | 説明 |
|---|---|---|
| GET | `/` | ブラウザ用 Web UI（HTML） |
| GET | `/manifest.webmanifest` | PWA マニフェスト（JSON） |
| GET | `/pwa-icon.png` | PWA アプリアイコン（PNG） |
| POST | `/login` | Web UI ログイン．`X-Auth-PIN` ヘッダを検証し，正しければ `HttpOnly; SameSite=Strict` の Cookie（`pin`）を発行 |
| POST | `/pair` | Mac の画面の QR（`arkplayer://pair?url=…&name=…&t=…`）から iPhone アプリを接続する．`X-Pair-Token` の使い捨ての合言葉（1 回だけ・5 分で失効・PIN の変更や認証の切り替え，サーバーの停止で無効）が正しければ `{"pin": …}` と `/login` と同じ Cookie を返す．違えば 401 `pair_invalid` |
| GET | `/healthz` | 死活監視．PIN なしは `{"status":"ok"}`（`ok` / `degraded` / `error`）だけ．有効な PIN（認証オフなら無条件）があれば，`uptime`，`library`（`ready` / `readOnly` / `failed`），`freeDiskBytes`，`lowDisk` も返す．ライブラリを使えない（`error`）ときだけ **503**，ほかは 200 |

### ライブラリ閲覧・メディア配信

| メソッド | パス | 説明 |
|---|---|---|
| GET | `/albums` | アルバム一覧（JSON） |
| GET | `/albums/:id/videos` | アルバム内のメディア一覧（JSON） |
| GET | `/albums/:id/variants` | アルバム内の差分動画グループ一覧（JSON．`?tolerance=`, `?distance=`, `?title=` 指定可） |
| GET | `/trash` | ゴミ箱内のメディア一覧（JSON） |
| GET | `/video/:id` | 動画・画像ストリーム配信（Range 対応・`?q=original\|1080p`・プロキシがあれば優先） |
| GET | `/video/:id/subtitle` | 動画の隣の字幕ファイル（`.srt` / `.vtt`。`.ja.srt` など言語つきも）を WebVTT（`text/vtt`）にして返す。元のファイルを動かさずに取り込んだ動画だけが対象で，字幕が無い・読めないときは 404 |
| GET | `/video/:id/prepare` | 1080p プロキシのオンデマンド生成と進捗取得（`?q=1080p`・JSON `{state, progress}`） |
| GET | `/hls/:id/master.m3u8` | オンデマンド HLS（fMP4）のマスタープレイリスト（`application/vnd.apple.mpegurl`）．元の解像度を超えない段（`1080p` / `720p` / `480p`．H.264 + AAC）を並べる．URI は相対．写真・元ファイルが無い動画は 404．詳しくは[オンデマンド HLS](#オンデマンド-hls) |
| GET | `/hls/:id/:variant/:file` | 段ごとのファイル．`:file` は `playlist.m3u8`（VOD のメディアプレイリスト，4 秒ごと）／`init.mp4`（初期化セグメント）／`seg_N.m4s`（N 番目のセグメント．求められた時にその場で変換）．変換が間に合わなければ 503（`Retry-After: 2`），範囲外の番号や元より大きい段は 404．Range 対応 |
| GET | `/thumbnail/:id` | サムネイル JPEG（`?time=秒` で 1 秒単位丸め・`?original=true`・`?max=400..3000`） |
| GET | `/video/:id/scrubber` | スマホの全画面スクラブ用フィルムストリップの目録（JSON．下の「フィルムストリップ」を参照）．写真・ゴミ箱内・実ファイルが無い動画は 404 |
| GET | `/video/:id/scrubber/:sheet` | 目録の `sheet` 番目のスプライトシート（JPEG．コマを格子状に並べた 1 枚）．`ETag` 付きで，`If-None-Match` が一致すれば 304．範囲外の番号は 404，混んでいるときは 503（`Retry-After: 1`） |

### ライブラリ操作・削除

| メソッド | パス | 認可 | 説明 |
|---|---|---|---|
| POST | `/albums/create` | 通常保護 | アルバム作成 |
| POST | `/albums/:id/rename` | 通常保護 | アルバム名変更 |
| DELETE | `/albums/:id` | **削除系保護** | アルバム削除 |
| POST | `/albums/delete` | **削除系保護** | アルバム削除（POST 版） |
| POST | `/move` | 通常保護 | メディアのアルバム間移動 |
| POST | `/upload` | 通常保護 | メディアアップロード（上限は `/server/status` の `maxUploadBytes`） |
| POST | `/deleteVideos` | **削除系保護** | 選択メディアをアプリ内ゴミ箱へ移動 |
| POST | `/deleteVideosCompletely` | **削除系保護** | 選択メディアを完全削除 |
| POST | `/moveVideosToSystemTrash` | **削除系保護** | 選択メディアを macOS ゴミ箱へ移動 |
| POST | `/trash/restore` | 通常保護 | ゴミ箱からメディアを復元 |
| DELETE | `/trash` | **削除系保護** | ゴミ箱を空にする |
| DELETE | `/video/:id/proxy` | **削除系保護** | 指定した動画のオンデマンドプロキシの削除（視聴終了時のクリーンアップ．ほかの動画のプロキシには触れない） |

### 視聴状態同期

| メソッド | パス | 説明 |
|---|---|---|
| GET | `/sync` | 視聴位置・再生履歴・お気に入り等の同期状態を取得（JSON） |
| PUT | `/sync` | 同期状態の保存・更新（JSON） |
| POST | `/sync` | 同期状態の保存・更新（`PUT /sync` と同等．`navigator.sendBeacon` 等向け） |

### Mac リモコン再生

| メソッド | パス | 説明 |
|---|---|---|
| GET | `/remote/playback` | Mac 上の現在再生セッション状態を取得（JSON） |
| POST | `/remote/playback/open` | Mac 側プレイヤーで指定メディアを再生開始（JSON `{videoID, albumID?, startSeconds?}`．`startSeconds` を付けるとその位置から始める．省略時は前回の続きから） |
| POST | `/remote/playback/command` | 再生・一時停止・シーク・音量・前/次などの操作コマンドを送信し更新後の状態を返す |
| GET | `/remote/variant` | 差分切り替え再生の状態（JSON．差分の一覧 `variants`・表示中の番号 `activeIndex`・次の自動切り替えまでの残り秒 `secondsUntilSwitch` など）．再生していなければ `isAvailable` が `false` |
| POST | `/remote/variant/open` | 選んだ差分（2〜9 本）を Mac の全画面で切り替え再生（JSON `{videoIDs}`．先頭が最初に見える 1 本．10 本目からは使わない）．再生できる動画が 2 本に満たなければ 400 |
| POST | `/remote/variant/command` | 差分切り替え再生の操作（JSON `{action, value?}`）を送り，更新後の状態を返す．`action` は `play`・`pause`・`togglePlayback`・`seekTo`・`seekBy`（秒）・`showVariant`（0 始まりの番号）・`nextVariant`・`previousVariant`・`randomVariant`・`setAutoSwitching`・`setAvoidsImmediateRepeat`（0 で切る）・`setMinInterval`・`setMaxInterval`（秒）・`setVolume`（0〜1）・`toggleMute`・`close`．再生していない・値が正しくないときは 409 |

### 手元の端末との連携（Mac リモコンの拡張）

Mac で再生中の動画を，手元の端末（ブラウザ UI の「Mac リモコン」）と連携させる API です．どれも通常保護（PIN）で，Mac の再生画面が開いていないときは，状態の取得は `isAvailable: false`，操作は `409` を返します．

| メソッド | パス | 説明 |
|---|---|---|
| GET | `/remote/companion/state?listener=…` | 連携用の再生状態（JSON・`no-store`）．`mediaTime` は応答した時点まで進めた Mac の再生位置で，`rate`・`isPlaying`・`isMuted`・`abLoopStart`/`abLoopEnd`・`isSubtitleOverlayHidden`・`listenerCount`・`serverTime` を含む．「手元で聴く」中の端末は `listener` に端末 ID を付ける（便りとして数える） |
| POST | `/remote/companion/command` | A-B ループと Mac 側の字幕表示の操作（JSON `{action, start?, end?, hidden?}`．`action` は `setABLoop`（`start`〜`end` 秒）・`clearABLoop`・`setSubtitleOverlayHidden`（`hidden`））．値が不正なら `400`，できなければ `409`．成功時は連携用の状態を返す |
| GET | `/remote/companion/subtitles` | Mac で表示中の外部字幕（.srt / .vtt）を返す（JSON `{videoID?, primaryName?, secondaryName?, cues: [{index, start, end, primary, secondary?, loopStart, loopEnd}]}`）．同じフォルダに別の言語の字幕（`動画名.en.srt` など）があれば，時間の重なる行を `secondary` に添える．`loopStart`/`loopEnd` は，その行をタップしたときの A-B ループの区間（前後に 0.25 秒の余白） |
| POST | `/remote/companion/listen` | 「手元で聴く」を始める・やめる（JSON `{deviceID, active}`．`deviceID` は英数字と `-` `_` の 64 文字まで）．最初の 1 台で Mac を消音し，最後の 1 台がやめる（または 15 秒便りが無い）と，消音する前の状態へ戻す．同時に 16 台まで．応答は `{listenerCount, isMuted}` |
| GET | `/remote/companion/reactions` | 再生中の動画に届いたリアクションを再生位置の順に返す（JSON の配列．メモリだけに置き，アプリを終了すると消える） |
| POST | `/remote/companion/reactions` | リアクションを送る（JSON `{emoji, message?, author?}`）．`emoji` は 👍 😂 😮 😢 ❤️ 👏 🔥 ❓ のどれか（それ以外は `400`）．`message` は 80 文字，`author` は 24 文字で切る．受け取った時点の Mac の再生位置を付けて保存し，Mac の再生画面の右下に数秒浮かべる |

### サーバー制御

| メソッド | パス | 認可 | 説明 |
|---|---|---|---|
| GET | `/server/status` | 通常保護 | 稼働時間（`uptime`）やアップロード上限（`maxUploadBytes`）を取得（JSON） |
| POST | `/server/shutdown` | **削除系保護** | HTTP サーバーを完全終了 |

### フィルムストリップ（`/video/:id/scrubber`）

スマホの画面いっぱいにコマを並べて，なぞって探すための画像です（#146）．どちらも通常の PIN 認証の対象で，`?pin=` クエリは使えません（ヘッダか Cookie で送ります）．

目録の例（60 秒の動画）：

```json
{
  "videoID": "…", "duration": 60, "intervalSeconds": 2,
  "columns": 8, "rows": 4, "tileWidth": 160, "tileHeight": 90,
  "tilesPerSheet": 32, "tileCount": 31, "sheetCount": 1,
  "sheets": [
    { "index": 0, "url": "/video/…/scrubber/0", "etag": "\"sprite-…\"",
      "startSeconds": 0, "endSeconds": 60, "tileCount": 31 }
  ]
}
```

- コマは 0 秒から `intervalSeconds` ごと（最後のコマは動画の長さで止まる）．長い動画は 1 本あたり 640 コマまでに収まるよう間隔を広げます（2 秒より短くはしません）．
- 時刻 `t` のコマは，通し番号 `n = floor(t / intervalSeconds)` の，シート `n / tilesPerSheet` の中の `n % tilesPerSheet` 番目です．シートの中は左上から行ごとに並び，`column = i % columns`，`row = i / columns`，切り出し位置は `(column × tileWidth, row × tileHeight)` から `tileWidth × tileHeight`（画像の左上が原点）．縦横比が違う動画は黒い余白つきで枠に収めます．
- シート画像は初回の要求で作り，Mac のサムネイル置き場の下（`scrubber/`）に保存して次から使い回します．`ETag` には元ファイルの大きさと更新日時が入るので，ファイルを差し替えると変わります．
- 目録は `Cache-Control: no-store`，シート画像は `max-age=86400` です．

### ローカル MCP（AI クライアント向け）

| メソッド | パス | 認可 | 説明 |
|---|---|---|---|
| POST | `/mcp` | 通常保護 | [MCP](https://modelcontextprotocol.io/)（Model Context Protocol）の JSON-RPC 2.0 メッセージを 1 件受け取り，`application/json` で応答する（Streamable HTTP の JSON 応答のみ．セッション ID・SSE はなし）．通知（`id` なし）は本文なしの `202`．道具は読み取りだけ：`search_library`（ファイル名で検索），`list_albums`，`get_media_lineage`（派生メディアの元動画と区間），`export_timeline`（レシピを FCPXML / EDL で返す．素材はファイル名だけで，Mac のファイルの場所は含めない）．リソース：`arkserver://library/summary`，`arkserver://lineage/records` |
| GET | `/mcp` | 通常保護 | サーバーからの通知の経路（SSE）は持たないため，常に `405`（`Allow: POST`） |

PIN は `X-Auth-PIN` か `Authorization: Bearer <PIN>` で渡します．たとえば Claude Code からは次のように登録します（同じ Mac なら `localhost`，LAN の別の Mac からは Mac の IP アドレスか `<名前>.local`）．

```bash
claude mcp add --transport http ark http://localhost:8080/mcp --header "X-Auth-PIN: <PIN>"
```

ポート番号は Mac アプリのサーバー画面に出ているものを使います．ほかの API と同じく LAN 内・平文 HTTP 前提で，Host / Origin の検証も同じように効きます．

---

## オンデマンド HLS

ブラウザが再生できない形式（HEVC・ProRes・AVI など）や遅い回線でも見られるよう，動画を HLS（fMP4）でその場で変換して配信します（#131）．Safari（macOS・iPhone）は `<video src="/hls/:id/master.m3u8">` でそのまま再生できます．

- **変換は求められた分だけ**：セグメントを求められた時に，その位置から変換を始めます．プレイヤーが求めた位置の 4 本先まで作ったら止まり，30 秒求められなければ終わります．シークすると，その位置から変換し直します．同時に動かす変換は 3 本までで，超えたら最も長く求められていないものを止めます．
- **1080p プロキシとの違い**：プロキシ（`/video/:id/prepare`）はサーバー全体で 1 本しか持てず，ほかの端末が生成すると置き換わります．HLS は動画ごと・段ごとに別々に作るので，ほかの端末の再生を壊しません．
- **ストレージ**：セグメントは `~/Movies/MacVideoServerData/HLS/<動画ID>/<段>/` に置き，合計 1 GiB を超えたら最後に使ってから長いものから消します．サーバーを起動するたびに全部消します．
- **認証**：ほかのルートと同じく `X-Auth-PIN` ヘッダか `pin` Cookie で認可します（`?pin=` は受け付けません）．プレイリストの URI は相対なので，ブラウザはプレイリストと同じオリジンへ Cookie を付けてセグメントを取りに来ます．アプリから使うときは，プレイリスト・セグメントのすべての取得にヘッダか Cookie を付けてください．

---

## 認証とセキュリティ

- **PIN の渡し方**：ヘッダ `X-Auth-PIN` を基本とします．Web UI は `POST /login` で発行される Cookie `pin`（`HttpOnly; SameSite=Strict`）を使います．
- **`?pin=` クエリ**：受け付けません（URL は履歴・プロキシ・ログに残りうるため．#95）．付けて送っても，PIN を提示しなかったのと同じ扱いになり，PIN 認証がオンなら `401` です．
- **削除系の認可（`protectedDestructive`）**：`POST /server/shutdown`，`DELETE /albums/:id`，`POST /albums/delete`，`POST /deleteVideos`，`POST /deleteVideosCompletely`，`POST /moveVideosToSystemTrash`，`DELETE /trash`，`DELETE /video/:id/proxy` は，PIN 認証がオフでも，設定「認証オフでも削除操作にはPINを要求」がオンなら PIN を求めます．
- **Host の検証（DNS Rebinding 対策）**：`Host` ヘッダが IP アドレス，`localhost`，ドットを含まない名前，`*.local`，この Mac のホスト名のいずれかでないと `403`（`forbidden_host`）を返します．Tailscale（MagicDNS）や Cloudflare Tunnel などの独自ホスト名で接続する場合は，Mac アプリの「設定 ＞ サーバー保護 ＞ リモートアクセス」から追加するか，ターミナルで次のように登録します（カンマ区切り・設定後はサーバー再起動が必要）．詳しくは[リモートアクセスガイド](remote-access.md)を参照してください．

  ```bash
  defaults write hr.AllServerForMac extraAllowedHostNames "ark.example.net,mac.tailnet.ts.net"
  ```

- **Origin の検証（CSRF 対策）**：ブラウザが `Origin` を付けたリクエストは，`Host` と同じオリジンのものだけ通します（不一致時は `403` `forbidden_origin`）．アプリ（`Origin` なし）には影響しません．
- **セキュリティヘッダ**：すべての応答に `Content-Security-Policy`，`X-Content-Type-Options: nosniff`，`X-Frame-Options: DENY`，`Referrer-Policy: no-referrer` を付けます．
- **総当たり対策**：IP ごとに失敗を数えて指数的にロックします．記録は最大 1,024 件で，最後の失敗から 1 時間たつと忘れます．
