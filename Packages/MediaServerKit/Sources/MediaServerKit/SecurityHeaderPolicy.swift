import Foundation

/// すべての HTTP 応答に付けるセキュリティヘッダ．HTTP サーバーの実装に依存しない．
public enum SecurityHeaderPolicy {
    /// 内蔵 Web クライアントは，いまはインラインの script / style を使っているため 'unsafe-inline' を許している．
    /// innerHTML のエスケープ対応（外部 JS への分離）が済んだら，ここを厳しくする．
    public static let contentSecurityPolicy = [
        "default-src 'self'",
        "script-src 'self' 'unsafe-inline'",
        "style-src 'self' 'unsafe-inline'",
        "img-src 'self' data: blob:",
        "media-src 'self' blob:",
        "connect-src 'self'",
        "object-src 'none'",
        "base-uri 'none'",
        "form-action 'self'",
        "frame-ancestors 'none'",
    ].joined(separator: "; ")

    /// ヘッダー名と値．
    public static let headers: [String: String] = [
        "Content-Security-Policy": contentSecurityPolicy,
        "X-Content-Type-Options": "nosniff",
        "X-Frame-Options": "DENY",
        "Referrer-Policy": "no-referrer",
    ]
}
