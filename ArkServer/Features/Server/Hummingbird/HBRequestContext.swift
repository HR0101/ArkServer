import Hummingbird
import NIOCore

/// Hummingbird 版サーバーのリクエスト文脈．接続元の IP アドレスを持つ．
/// 総当たり対策（`PINLockoutTracker`）が IP ごとに失敗を数えるために使う．
nonisolated struct ArkRequestContext: RequestContext, RemoteAddressRequestContext {
    var coreContext: CoreRequestContextStorage
    let remoteAddress: SocketAddress?

    init(source: ApplicationRequestContextSource) {
        self.coreContext = .init(source: source)
        self.remoteAddress = source.channel.remoteAddress
    }

    /// 接続元の IP アドレス（取得できなければ "unknown"）．
    var clientIP: String {
        remoteAddress?.ipAddress ?? "unknown"
    }
}
