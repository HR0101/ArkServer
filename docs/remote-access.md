# リモートアクセスガイド（Tailscale / Cloudflare Tunnel）

[← README に戻る](../README.md)

ルーターのポート開放（UPnP / ポートフォワーディング）や平文 HTTP のインターネット直接公開を行わずに，外出先から安全に ArkServer へ接続するための手順です．

## 目次

- [安全に使うための前提設定](#安全に使うための前提設定)
- [方法 1：Tailscale を使う（推奨）](#方法-1tailscale-を使う推奨)
  - [1-A. Tailscale IP でそのまま接続する（最も簡単）](#1-a-tailscale-ip-でそのまま接続する最も簡単)
  - [1-B. MagicDNS + `tailscale serve` で HTTPS 接続する](#1-b-magicdns--tailscale-serve-で-https-接続する)
- [方法 2：Cloudflare Tunnel（`cloudflared`）を使う](#方法-2cloudflare-tunnelcloudflaredを使う)
- [許可ホスト設定と `Host` / `Origin` トラブルシューティング](#許可ホスト設定と-host--origin-トラブルシューティング)

---

## 安全に使うための前提設定

リモート接続を有効にする前に，Mac 側の ArkServer で必ず次の設定を確認してください：

1. **PIN 認証をオン**（`設定 ＞ 接続・認証 ＞ PIN認証を必須にする`）
2. **削除保護をオン**（`設定 ＞ サーバー保護 ＞ 認証オフでも削除操作にはPINを要求`）
3. 平文のままルーターで `8080` 番ポートを外部へ開放しない（必ず Tailscale または Cloudflare Tunnel の暗号化トンネル経由でアクセスします）

---

## 方法 1：Tailscale を使う（推奨）

Tailscale はデバイス間を WireGuard で結ぶメッシュ VPN です．外部に公開 URL を出さず，同一アカウント（Tailnet）の端末からだけ接続できるため個人利用に最適です．

### 1-A. Tailscale IP でそのまま接続する（最も簡単）

1. Mac と外出先で使う iPhone / iPad / PC に [Tailscale](https://tailscale.com/) をインストールし，同じアカウントでサインインします．
2. Mac の Tailscale IP（例 `100.64.0.12`）を確認します．
3. 外出先端末のブラウザまたはアプリで `http://100.64.0.12:8080` へアクセスします．
   - **補足**：IP アドレスは ArkServer の `Host` 検証で既定許可されているため，追加設定なしで利用できます（通信自体は Tailscale の WireGuard トンネルにより暗号化されます）．

### 1-B. MagicDNS + `tailscale serve` で HTTPS 接続する

ブラウザの PWA や動画再生で `https://` オリジンを使いたい場合は，Tailscale Serve（Tailnet 内部限定 HTTPS 終端）を併用します．

1. Tailscale 管理画面で **MagicDNS** と **HTTPS Certificates** を有効化します．
2. Mac のターミナルで ArkServer（既定ポート `8080`）をバックグラウンド転送します：

   ```bash
   tailscale serve --bg http://127.0.0.1:8080
   ```

   > 注意：`tailscale funnel` はインターネット全体へ公開してしまうため使用しないでください．必ず Tailnet 内限定の `tailscale serve` を使ってください．
3. 発行されたホスト名（例 `macbook.tailnet-name.ts.net`）を ArkServer の許可リストへ登録します：
   - **アプリ設定から**：`設定 ＞ サーバー保護 ＞ リモートアクセス ＞ 追加で許可するホスト名` に `macbook.tailnet-name.ts.net` を入力
   - **または CLI から**：

     ```bash
     defaults write hr.AllServerForMac extraAllowedHostNames "macbook.tailnet-name.ts.net"
     ```
4. **ArkServer の HTTP サーバーを一度停止して再起動**します（設定変更はサーバー起動時に読み込まれます）．
5. 同一 Tailnet 上の端末から `https://macbook.tailnet-name.ts.net` へ接続します．

---

## 方法 2：Cloudflare Tunnel（`cloudflared`）を使う

独自ドメイン経由で接続したい場合は Cloudflare Tunnel を使用します．インターネット上にホスト名が出ることになるため，**Cloudflare Access（事前認証）との併用を強く推奨**します．

1. Mac に `cloudflared` を導入してトンネルを作成します：

   ```bash
   brew install cloudflared
   cloudflared tunnel login
   cloudflared tunnel create arkserver
   ```

2. Cloudflare Zero Trust ダッシュボードの **Networks ＞ Tunnels** から Public Hostname を追加します：
   - **Subdomain / Domain**: 例 `ark.example.net`
   - **Service**: `HTTP` / `http://127.0.0.1:8080`
   - **HTTP Settings**: 既定のとおり **元の `Host` ヘッダを保持**（`noTLSVerify` はローカル HTTP のため不要）
3. **Access Policy の追加（強く推奨）**：
   - Cloudflare Zero Trust ＞ **Access ＞ Applications** で `ark.example.net` を保護対象に登録し，メール OTP や GitHub/Google IdP 等で自分のアカウントのみを通過させます．
   - これにより「Cloudflare Access 認証 ＋ ArkServer の 6 桁 PIN 認証」の 2 段階保護になります．
4. ArkServer の `設定 ＞ サーバー保護 ＞ リモートアクセス`（または `defaults write`）で `ark.example.net` を追加し，**サーバーを再起動**します．
5. ブラウザ等から `https://ark.example.net` へ接続します．

---

## 許可ホスト設定と `Host` / `Origin` トラブルシューティング

ArkServer は DNS Rebinding 攻撃および CSRF 攻撃を防ぐため，すべての HTTP リクエストで `Host` ヘッダと `Origin` ヘッダを検証しています（詳細は [HTTP API §認証とセキュリティ](api.md#認証とセキュリティ)）．

| エラー応答 | 原因と対処 |
|---|---|
| `403 {"error":"forbidden_host"}` | `Host` ヘッダのホスト名が許可リストに入っていません．`設定 ＞ サーバー保護 ＞ リモートアクセス` にホスト名（ポート番号は不要，複数時はカンマ区切り）を登録し，**サーバーを再起動**してください． |
| `403 {"error":"forbidden_origin"}` | リバースプロキシがバックエンドへ送る `Host` ヘッダを `127.0.0.1:8080` 等に書き換えてしまい，ブラウザの `Origin: https://ark.example.net` と不一致になっています．プロキシ設定でクライアント側の `Host` ヘッダをそのまま透過させてください（`tailscale serve` と標準的な `cloudflared` 設定では自動で透過されます）． |
| 許可したのに繋がらない | `extraAllowedHostNames` の読み込みはサーバー起動時に行われます．変更後は一度「停止 → 開始」でサーバーを再起動してください． |
