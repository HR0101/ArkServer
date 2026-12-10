import Foundation
import MediaServerKit
import Swifter

/// すべてのリクエストの結果（ステータスと所要時間）を `AccessLogFile` に残す Swifter のサーバー．
///
/// `dispatch` が返すハンドラを包むので，ミドルウェアで返す 401 / 403 や，ルートが無いときの 404 も記録される．
/// 所要時間はハンドラが応答を返すまでの時間（本文の送信は含まない）．
nonisolated final class AccessLoggingHttpServer: HttpServer {
    private let record: @Sendable (AccessLogRecord) -> Void

    /// - Parameter record: 記録先．既定ではアクセスログのファイル．テストでは差し替える．
    init(record: @escaping @Sendable (AccessLogRecord) -> Void = { AccessLogFile.record($0) }) {
        self.record = record
        super.init()
    }

    override func dispatch(_ request: HttpRequest) -> ([String: String], (HttpRequest) -> HttpResponse) {
        let (parameters, handler) = super.dispatch(request)
        let record = self.record
        return (parameters, { request in
            let start = DispatchTime.now().uptimeNanoseconds
            let response = handler(request)
            let elapsedMilliseconds = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            record(AccessLogRecord(
                date: Date(),
                clientIP: request.address ?? "unknown",
                method: request.method,
                target: request.path,
                status: response.statusCode,
                durationMilliseconds: elapsedMilliseconds
            ))
            return response
        })
    }
}
