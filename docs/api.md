# HTTP API

[← README に戻る](../README.md)

iPhone アプリやブラウザ UI が使っている HTTP API の抜粋です．

## 目次

- [HTTP API（抜粋）](#http-api抜粋)

## HTTP API（抜粋）

すべて PIN 認証が有効なときは認可が必要です（`/` とサムネイルの一部を除く）。

| メソッド | パス | 説明 |
|---|---|---|
| GET | `/` | ブラウザ用 Web UI |
| GET | `/albums` | アルバム一覧（JSON） |
| GET | `/album/:id/videos` | アルバム内のメディア一覧（JSON） |
| GET | `/video/:id?q=original\|1080p` | 動画ストリーム（プロキシがあれば配信、無ければオリジナル） |
| GET | `/video/:id/prepare?q=1080p` | 1080p プロキシをオンデマンド生成し、進捗を返す（`{state, progress}`） |
| DELETE | `/video/:id/proxy` | オンデマンドプロキシを全削除（視聴終了時のクリーンアップ） |
| GET | `/thumbnail/:id` | サムネイル（JPEG） |
| GET | `/server/status` | 稼働時間（JSON） |
| POST | `/server/shutdown` | サーバーを完全終了 |
| POST | `/albums/create` | アルバム作成 |
| DELETE | `/albums/:id` | アルバム削除 |
| POST | `/move` | 動画をアルバム間で移動 |
| POST | `/deleteVideos` | 動画削除 |
