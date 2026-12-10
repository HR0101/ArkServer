import Foundation
import MediaServerKit
import OSLog

/// HTTP アクセスログのファイル出力．
///
/// `~/Library/Logs/ArkServer/access.log` に 1 リクエスト 1 行で追記する．サイズが上限を超えると
/// `access.log.1`，`access.log.2`，… へ世代を回し，古いものから削除する（現在 + 3 世代，合計で最大 20 MiB 程度）．
/// 不具合の調査や，外部からのアクセスの確認に使う．画面に出す直近の履歴（メモリ上）とは別のもの．
///
/// 残すのは時刻・接続元 IP・メソッド・パス・ステータス・所要時間だけ．クエリ（`?pin=` を含む）と
/// ヘッダー（`X-Auth-PIN`，Cookie）は残さない（`AccessLogFormatter` を参照）．
nonisolated enum AccessLogFile {
    static let baseName = "access.log"
    /// 1 ファイルの上限．これを超えると世代を回す．
    static let maxBytes = 5 * 1024 * 1024
    /// 現在のファイルのほかに残す世代の数．
    static let generations = 3

    /// ログの置き場所．`ARKSERVER_LOG_DIR` で上書きできる．`ARKSERVER_DATA_PARENT` を使っているとき
    /// （テストや確認用の隔離環境）は，その下の `Logs` に置いて，利用者の実際のログを汚さない．
    static var directory: URL {
        let environment = ProcessInfo.processInfo.environment
        if let override = environment["ARKSERVER_LOG_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        if let parent = environment["ARKSERVER_DATA_PARENT"], !parent.isEmpty {
            return URL(fileURLWithPath: parent, isDirectory: true).appendingPathComponent("Logs", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/ArkServer", isDirectory: true)
    }

    static let shared: RotatingLogFile = {
        let file = RotatingLogFile(directory: directory, baseName: baseName, maxBytes: maxBytes, generations: generations)
        file.onFailure = { error in
            // ログが書けなくても，サーバーは止めない．原因だけ OSLog に残す．
            AppLog.access.error("アクセスログを書き込めません: \(error.localizedDescription)")
        }
        return file
    }()

    /// 1 件を記録する．HTTP のスレッドから呼ばれるので，書き込みは別のキューで行う．
    static func record(_ record: AccessLogRecord) {
        shared.append(AccessLogFormatter.line(for: record))
    }

    /// 溜まっている分を書き終える．サーバーを止めるときに呼ぶ．
    static func flush() {
        shared.flush()
    }
}
