# HTTP API

[← README に戻る](../README.md)

iPhone アプリやブラウザ UI が使っている HTTP API の抜粋です．

## 目次

- [HTTP API（抜粋）](#http-api抜粋)
- [認証とセキュリティ](#認証とセキュリティ)

## HTTP API（抜粋）

すべて PIN 認証が有効なときは認可が必要です（`/` とサムネイルの一部を除く）。

| メソッド | パス | 説明 |
|---|---|---|
| GET | `/` | ブラウザ用 Web UI |
| GET | `/albums` | アルバム一覧（JSON） |
| GET | `/albums/:id/videos` | アルバム内のメディア一覧（JSON） |
| GET | `/video/:id?q=original\|1080p` | 動画ストリーム（プロキシがあれば配信、無ければオリジナル） |
| GET | `/video/:id/prepare?q=1080p` | 1080p プロキシをオンデマンド生成し、進捗を返す（`{state, progress}`） |
| DELETE | `/video/:id/proxy` | オンデマンドプロキシを全削除（視聴終了時のクリーンアップ）。削除系の認可（下記） |
| GET | `/thumbnail/:id` | サムネイル（JPEG）。`?time=秒` で動画の指定位置（1 秒単位に丸め，動画の長さまで） |
| POST | `/login` | Web UI のログイン。ヘッダ `X-Auth-PIN` が正しければ `HttpOnly` の認証 Cookie を発行 |
| GET | `/server/status` | 稼働時間（JSON） |
| POST | `/server/shutdown` | サーバーを完全終了 |
| POST | `/albums/create` | アルバム作成 |
| DELETE | `/albums/:id` | アルバム削除 |
| POST | `/move` | 動画をアルバム間で移動 |
| POST | `/deleteVideos` | 動画削除（ゴミ箱へ移動）。削除系の認可（下記） |

## 認証とセキュリティ

- **PIN の渡し方**：ヘッダ `X-Auth-PIN` を基本とします。Web UI は `POST /login` で発行される Cookie `pin`（`HttpOnly; SameSite=Strict`）を使います。
- **`?pin=` クエリ**：ヘッダを付けられない画像・動画の取得に限り，`GET /thumbnail/:id` と `GET /video/:id` でだけ受け付けます。その他の API では無効です（URL は履歴やログに残りうるため）。
- **削除系の認可**：`/server/shutdown`，`DELETE /albums/:id`，`POST /albums/delete`，`/deleteVideos`，`/deleteVideosCompletely`，`/moveVideosToSystemTrash`，`DELETE /trash`，`DELETE /video/:id/proxy` は，PIN 認証がオフでも，設定「削除時のみ PIN」がオンなら PIN を求めます。
- **Host の検証（DNS Rebinding 対策）**：Host ヘッダが IP アドレス，`localhost`，ドットを含まない名前，`*.local`，この Mac のホスト名のいずれかでないと `403` を返します。独自ドメインや Tailscale の名前で接続する場合は，ターミナルで次のように許可する名前を足します（カンマ区切り，アプリを起動し直すと有効）。

  ```bash
  defaults write hr.AllServerForMac extraAllowedHostNames "ark.example.net,mac.tailnet.ts.net"
  ```

- **Origin の検証（CSRF 対策）**：ブラウザが `Origin` を付けたリクエストは，Host と同じオリジンのものだけ通します。アプリ（Origin なし）には影響しません。
- **セキュリティヘッダ**：すべての応答に `Content-Security-Policy`，`X-Content-Type-Options: nosniff`，`X-Frame-Options: DENY`，`Referrer-Policy: no-referrer` を付けます。
- **総当たり対策**：IP ごとに失敗を数えて指数的にロックします。記録は最大 1,024 件で，最後の失敗から 1 時間たつと忘れます。
