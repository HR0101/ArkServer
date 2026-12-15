import Foundation

/// 認証まわりの設定（PIN・認証の有無・削除時のみ PIN）．
/// HTTP のワーカースレッドから読むため，値型にして丸ごと差し替える．
public struct ServerAuthSettings: Equatable, Sendable {
    public var authEnabled: Bool
    public var pin: String
    public var requirePINForDeletion: Bool

    public init(authEnabled: Bool, pin: String, requirePINForDeletion: Bool) {
        self.authEnabled = authEnabled
        self.pin = pin
        self.requirePINForDeletion = requirePINForDeletion
    }
}

/// ルートに求める認可の強さ．
public enum AuthLevel: Sendable {
    /// 通常のルート．PIN 認証がオンのときだけ PIN を求める．
    case standard
    /// 削除系のルート．PIN 認証がオフでも，「削除時のみ PIN」がオンなら PIN を求める．
    case destructive
}

/// HTTP サーバーの実装（Swifter / Hummingbird）に依存しない，PIN 認証の判定．
public enum ServerAuthPolicy {
    /// 認可レベルに対して，PIN の提示が必要か．
    public static func requiresPIN(_ level: AuthLevel, settings: ServerAuthSettings) -> Bool {
        switch level {
        case .standard:
            return settings.authEnabled
        case .destructive:
            return settings.authEnabled || (settings.requirePINForDeletion && !settings.pin.isEmpty)
        }
    }

    /// リクエストが認可されるか．PIN が不要なら常に true．
    /// PIN が必要なのに提示が無いリクエスト（ログイン前の初回アクセス等）は，失敗として数えずに false を返す．
    /// 提示された PIN は，総当たり対策の `PINLockoutTracker` を必ず通して検証する．
    public static func authorize(
        level: AuthLevel,
        settings: ServerAuthSettings,
        presentedPIN: String?,
        ip: String,
        lockout: PINLockoutTracker
    ) -> Bool {
        guard requiresPIN(level, settings: settings) else { return true }
        guard let presentedPIN else { return false }
        return lockout.verify(pin: presentedPIN, expected: settings.pin, ip: ip)
    }

    /// リクエストから PIN を取り出す．優先順位は `X-Auth-PIN` ヘッダ → `Authorization: Bearer <PIN>` → `?pin=`（メディア取得のみ）→ `HttpOnly` Cookie．
    /// `?pin=` は，配布済みの iPhone アプリとの互換のため，`RequestGuard.allowsPINInQuery` が許す経路だけで受け付ける（#95 の段階 1）．
    public static func extractPIN(
        headerValue: String?,
        authorizationHeader: String? = nil,
        cookieHeader: String?,
        queryValue: String? = nil,
        method: String,
        path: String
    ) -> String? {
        if let headerValue, !headerValue.isEmpty { return headerValue }
        if let bearerPIN = extractBearerToken(from: authorizationHeader) {
            return bearerPIN
        }
        if RequestGuard.allowsPINInQuery(method: method, path: path), let queryValue, !queryValue.isEmpty {
            return queryValue
        }
        if let cookieHeader {
            for part in cookieHeader.split(separator: ";") {
                let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if pair.count == 2, pair[0] == "pin", !pair[1].isEmpty {
                    return pair[1].removingPercentEncoding ?? pair[1]
                }
            }
        }
        return nil
    }

    private static func extractBearerToken(from authorizationHeader: String?) -> String? {
        guard let raw = authorizationHeader?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else {
            return nil
        }
        let prefix = "bearer "
        guard raw.lowercased().hasPrefix(prefix) else { return nil }
        let token = String(raw.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        return token.isEmpty ? nil : token
    }

    /// 認証 Cookie の値．属性は `HttpOnly; SameSite=Strict`（1 年間有効）．
    /// JavaScript から作る Cookie は `HttpOnly` にできず，XSS で PIN を読まれうるため，サーバーが発行する．
    public static func authCookie(pin: String) -> String {
        let encoded = pin.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return "pin=\(encoded); Path=/; Max-Age=31536000; HttpOnly; SameSite=Strict"
    }
}
