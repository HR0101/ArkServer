import Foundation
import MediaServerKit
import Security

/// 画面の QR コードから，iPhone アプリを PIN を打たずに接続するための使い捨ての合言葉．
///
/// - QR には iPhone アプリを開くリンク（`arkplayer://pair?…`）を入れる．カメラで読み取るとアプリが開き，
///   アプリが合言葉を `POST /pair` に送って PIN を受け取り，打ったのと同じに保存する．
/// - QR に PIN そのものは入れない（写真に撮られたら，いつまでも使えてしまう）．
///   代わりに，1 回だけ使え，5 分で切れる合言葉を入れる．
/// - 4 分たつと新しい合言葉に替える（画面の QR も替わる）．読み取っている途中で替わっても困らないよう，
///   前の合言葉も 5 分までは使える．
/// - PIN を替えたとき・認証を切り替えたとき・サーバーを止めたときは，すべて無効にする．
/// - HTTP のスレッドと画面の両方から触るので，ロックで守る．
/// - QR で端末をつなぐ仕組みはこれ 1 つにまとめた（#125 で作り，どこにもつながっていなかった
///   `DeviceSessionManager` は消した．端末ごとのセッションや閲覧専用の PIN は，必要になったら認証ごと作り直す）．
nonisolated final class PairingTokenStore: @unchecked Sendable {
    /// 合言葉が使える長さ．
    static let lifetime: TimeInterval = 5 * 60
    /// 画面に出す合言葉を替えるまでの長さ（使える長さより短くして，読み取り中に切れないようにする）．
    static let refreshAfter: TimeInterval = 4 * 60

    private struct Token {
        let value: String
        let issuedAt: Date
    }

    private let lock = NSLock()
    private var tokens: [Token] = []
    private let makeToken: @Sendable () -> String

    init(makeToken: @escaping @Sendable () -> String = PairingTokenStore.randomToken) {
        self.makeToken = makeToken
    }

    /// 画面の QR に入れる合言葉．古くなっていたら（使われていたら）新しく作る．
    func current(now: Date = Date()) -> String {
        lock.withLock {
            prune(now: now)
            if let newest = tokens.last, now.timeIntervalSince(newest.issuedAt) < Self.refreshAfter {
                return newest.value
            }
            let token = Token(value: makeToken(), issuedAt: now)
            tokens.append(token)
            return token.value
        }
    }

    /// 合言葉を使う．使えるものなら消して（2 回目は通さない）true を返す．
    func consume(_ value: String, now: Date = Date()) -> Bool {
        guard !value.isEmpty else { return false }
        return lock.withLock {
            prune(now: now)
            // どれと一致したかで時間が変わらないよう，すべてと比べてから決める．
            var matched: Int?
            for (index, token) in tokens.enumerated() where PINSecurity.constantTimeEquals(token.value, value) {
                matched = index
            }
            guard let matched else { return false }
            tokens.remove(at: matched)
            return true
        }
    }

    /// すべての合言葉を無効にする．
    func revokeAll() {
        lock.withLock { tokens.removeAll() }
    }

    private func prune(now: Date) {
        tokens.removeAll { now.timeIntervalSince($0.issuedAt) >= Self.lifetime || $0.issuedAt > now }
    }

    /// 推測できない 256 ビットの乱数を，URL にそのまま入れられる形（base64url）にする．
    static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "乱数を作れませんでした")
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// iPhone アプリを開くリンクのスキーム（アプリの Info.plist に登録してある）．
    static let appScheme = "arkplayer"

    /// QR に入れる，iPhone アプリを開くリンク．
    /// `url` は接続先，`name` は Bonjour で公開している名前（アプリが見つけたサーバーと突き合わせる）．
    /// PIN 認証がオンなら使い捨ての合言葉 `t` を付ける（オフなら付けない．アプリはそのまま接続する）．
    static func appLink(serverURL: String, serviceName: String?, authEnabled: Bool, pin: String, token: () -> String) -> String? {
        var components = URLComponents()
        components.scheme = appScheme
        components.host = "pair"
        var items = [URLQueryItem(name: "url", value: serverURL)]
        if let serviceName, !serviceName.isEmpty { items.append(URLQueryItem(name: "name", value: serviceName)) }
        if authEnabled, !pin.isEmpty { items.append(URLQueryItem(name: "t", value: token())) }
        components.queryItems = items
        return components.string
    }
}
