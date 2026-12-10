# 外出先から使う（リモートアクセス）

[← README に戻る](../README.md)

ArkServer は，家の Wi‑Fi（LAN）の中で使うことを前提にしています．外出先から使いたいときに，ルーターのポートを開けずに接続する方法を説明します．

## 目次

- [先に知っておくこと](#先に知っておくこと)
- [方法の選び方](#方法の選び方)
- [Tailscale で使う](#tailscale-で使う)
- [Cloudflare Tunnel で使う](#cloudflare-tunnel-で使う)
- [許可する名前の設定](#許可する名前の設定)
- [うまくいかないとき](#うまくいかないとき)

## 先に知っておくこと

- ArkServer の通信は，平文の HTTP です．**ルーターのポートを開けて，インターネットへ直接公開することはおすすめしません**．
- 次の 2 つの方法は，どちらも，ルーターの設定を変えずに使えます．
- 動画の再生は，大きな通信量になります．外出先の回線で見るときは，`1080p` や `540p` のプロキシ（[API](api.md#動画画像の配信)）を使うと軽くなります．
- 公開する範囲を広げるほど，PIN の管理が大切になります．**PIN 認証を必ずオンに**し，推測されにくい PIN にしてください．

## 方法の選び方

| | Tailscale | Cloudflare Tunnel |
|---|---|---|
| 使える人 | 自分の端末だけ（同じ Tailscale のネットワークに入った端末） | URL を知っていれば，だれでもアクセスを試せる（Cloudflare Access などで絞れる） |
| 通信 | 端末同士で暗号化される | Cloudflare までは HTTPS |
| 準備 | Mac と，使う端末に Tailscale を入れる | Mac に `cloudflared` を入れる．Cloudflare のアカウントが要る場合がある |
| おすすめ | **自分や家族で使う（まずこちら）** | ほかの人にも見せたい，アプリを入れられない端末から使う |

迷ったら，Tailscale にしてください．

## Tailscale で使う

[Tailscale](https://tailscale.com/) は，自分の端末同士を，安全につなぐ仕組みです．

1. Mac と，使う端末（iPhone・Android・ほかの PC）に Tailscale を入れ，同じアカウントでログインします．
2. Mac の Tailscale の画面で，Mac の名前（例：`my-mac`）か，`100.` で始まる IP アドレスを確認します．
3. 外出先の端末から，`http://<Mac の名前または IP>:8080/` を開きます（ポートは，ArkServer の設定の番号です．既定は 8080）．

IP アドレスで接続する場合と，ドットを含まない短い名前（`my-mac`）で接続する場合は，**追加の設定なしで**使えます．ドットを含む長い名前（`my-mac.example-tailnet.ts.net`）で接続する場合は，[許可する名前の設定](#許可する名前の設定)が要ります．

> Tailscale の HTTPS 機能（`tailscale serve`）で，HTTPS の URL を作ることもできます．その場合は，Host が長い名前になるので，同じく[許可する名前の設定](#許可する名前の設定)が要ります．また，この方法では，ArkServer から見た接続元が `127.0.0.1` になります（[うまくいかないとき](#うまくいかないとき)）．コマンドの書き方は，バージョンによって違うので，Tailscale の公式ドキュメントを見てください．

## Cloudflare Tunnel で使う

[Cloudflare Tunnel](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/) は，Mac から Cloudflare へ外向きにつないで，外から届く通信を Mac へ流す仕組みです．

1. Mac に `cloudflared` を入れます（Homebrew なら `brew install cloudflared`）．
2. 試すだけなら，次のコマンドで，一時的な URL が作られます．

   ```bash
   cloudflared tunnel --url http://localhost:8080
   ```

   表示された `https://…trycloudflare.com` の名前を，[許可する名前の設定](#許可する名前の設定)に追加して，ArkServer を起動し直します．
3. 自分の独自ドメインで，いつも同じ URL にしたいときは，Cloudflare のダッシュボードで，名前付きのトンネルを作ります．手順は Cloudflare の公式ドキュメントを見てください．

**必ず守ること**

- この URL は，**インターネットのだれからでも届きます**．ArkServer の PIN 認証をオンにしてください．
- 可能なら，Cloudflare Access を使って，ログインした人だけが届くようにしてください．
- 一時的な URL は，使い終わったら，`cloudflared` を止めてください．

## 許可する名前の設定

ArkServer は，DNS Rebinding と CSRF を防ぐために，リクエストの `Host` を検査します．IP アドレス，`localhost`，ドットを含まない名前，`*.local`，この Mac のホスト名以外は，`403` で断ります（[詳しくは](api.md#認証とセキュリティ)）．

トンネルや独自ドメインの名前で接続するときは，その名前を許可します．ターミナルで，次のように書きます（カンマ区切りで，複数の名前を書けます）．

```bash
defaults write hr.AllServerForMac extraAllowedHostNames "my-mac.example-tailnet.ts.net,ark.example.com"
```

書いたあと，**ArkServer を起動し直す**と有効になります．元に戻すときは，次のコマンドです．

```bash
defaults delete hr.AllServerForMac extraAllowedHostNames
```

名前は，ドメイン名だけを書きます（`https://` やポート番号は付けません）．

## うまくいかないとき

| 症状 | 原因と対処 |
|---|---|
| ページが開かず，`403` が返る | 接続に使った名前が，許可されていません．[許可する名前の設定](#許可する名前の設定)に，その名前を書いて，ArkServer を起動し直してください |
| ログインできない（PIN が正しいのに通らない） | PIN を間違えた回数が多いと，一定時間ロックされます．しばらく待ってから，もう一度試してください |
| 自分は間違えていないのに，ロックされる | トンネルや `tailscale serve` の経由では，ArkServer から見た接続元が，すべて `127.0.0.1` になります．総当たり対策は，接続元ごとに数えるので，**だれかが PIN を間違えると，全員が同じロックに巻き込まれます**．トンネルの外側（Cloudflare Access など）でも守ってください |
| 動画が途中で止まる | 回線の速度が足りないかもしれません．`1080p` や `540p` のプロキシを使ってください |
| `http://` でつなげない | トンネルが出す URL は，`https://` です．Tailscale で IP や短い名前を使うときは，`http://` です |

> **補足**：この手順は，公式の仕様と，ArkServer の実装（Host / Origin の検査，接続元ごとの総当たり対策）から書いたものです．Tailscale と Cloudflare のアカウントでの通しの確認は，していません．画面や用語が，お使いのバージョンと違うときは，各社の公式ドキュメントを優先してください．
