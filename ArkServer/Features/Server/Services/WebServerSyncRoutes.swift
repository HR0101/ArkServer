import Foundation
import Swifter

extension ServerViewModel {

    // MARK: - 視聴位置・お気に入り・履歴の同期ルート
    // 1600行級に育っている WebServerRoutes.swift をこれ以上太らせないため別ファイルに置く。
    // 本文の検証とマージは `SyncAPI`（Hummingbird 版と共通）に任せる。
    func setupSyncRoutes() {

        server.get["/sync"] = protected { [weak self] _ -> HttpResponse in
            guard let self = self else { return .internalServerError }
            return SyncAPI.get(store: self.syncStore).swifterResponse
        }

        // PUT はクライアントの「全体像」を受け取り、サーバー保管分とマージした結果を返す。
        // マージをサーバーの read-modify-write に閉じないと、
        // 「A が GET →（B が PUT）→ A が PUT」で B の書き込みが消える。
        // 応答にマージ結果を載せるので、クライアントは PUT 直後に追加の GET をしなくてよい。
        let syncWrite: (HttpRequest) -> HttpResponse = { [weak self] request -> HttpResponse in
            guard let self = self else { return .internalServerError }
            return SyncAPI.put(store: self.syncStore, body: Data(request.body)).swifterResponse
        }

        // 閲覧状態の更新にすぎずライブラリの実体は消さないので protected（protectedDestructive ではない）
        server.put["/sync"] = protected(syncWrite)
        // navigator.sendBeacon は必ず POST になる。ページ離脱時の最後の1回を受けるためのエイリアス。
        // 将来 POST /sync に別の意味を持たせないこと。
        server.post["/sync"] = protected(syncWrite)
    }
}
