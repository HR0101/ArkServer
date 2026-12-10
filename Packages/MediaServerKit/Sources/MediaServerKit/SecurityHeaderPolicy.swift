import Foundation

/// すべての HTTP 応答に付けるセキュリティヘッダ．HTTP サーバーの実装に依存しない．
public enum SecurityHeaderPolicy {
    /// Content-Security-Policy を組み立てる．
    ///
    /// スクリプトは，内蔵 Web クライアントに埋め込んだ 1 つ（ハッシュで指定）だけを実行させる．
    /// `'unsafe-inline'` は許さないので，HTML に紛れ込んだ `<script>` やイベント属性（onerror= など）は実行されない．
    /// ハッシュが取れないとき（読み込み失敗のページ）は，スクリプトを許さない．
    /// スタイルは，要素の style 属性を広く使っているため，まだ `'unsafe-inline'` を許している．
    ///
    /// - Parameter scriptHash: ページのスクリプトのハッシュ（`sha256-…` の形）．
    public static func contentSecurityPolicy(scriptHash: String?) -> String {
        let scriptSource = scriptHash.map { "script-src 'self' '\($0)'" } ?? "script-src 'self'"
        return [
            "default-src 'self'",
            scriptSource,
            "style-src 'self' 'unsafe-inline'",
            "img-src 'self' data: blob:",
            "media-src 'self' blob:",
            "connect-src 'self'",
            "object-src 'none'",
            "base-uri 'none'",
            "form-action 'self'",
            "frame-ancestors 'none'",
        ].joined(separator: "; ")
    }

    /// ヘッダー名と値．
    public static func headers(scriptHash: String?) -> [String: String] {
        [
            "Content-Security-Policy": contentSecurityPolicy(scriptHash: scriptHash),
            "X-Content-Type-Options": "nosniff",
            "X-Frame-Options": "DENY",
            "Referrer-Policy": "no-referrer",
        ]
    }
}
