import Darwin
import Foundation
import MediaServerKit
import Swifter

// MARK: - セキュリティヘッダ

/// すべての HTTP 応答に付けるセキュリティヘッダ．
/// 付与は `secured(_:)` に一本化し，HTML・API・メディア配信の各ルートで抜けが出ないようにする．
enum ServerSecurityHeaders {
    /// スクリプトは，内蔵 Web クライアントに埋め込んだ 1 つ（ハッシュで指定）だけを実行させる．
    /// `'unsafe-inline'` は許さないので，HTML に紛れ込んだ `<script>` やイベント属性（onerror= など）は実行されない．
    /// スタイルは，要素の style 属性を広く使っているため，まだ `'unsafe-inline'` を許している．
    static let contentSecurityPolicy = [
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

    /// `script-src` の値．ページのスクリプトのハッシュが取れないとき（読み込み失敗のページ）は，スクリプトを許さない．
    private static var scriptSource: String {
        guard let hash = WebClientHTML.scriptHash else { return "script-src 'self'" }
        return "script-src 'self' '\(hash)'"
    }

    static let headers: [String: String] = [
        "Content-Security-Policy": contentSecurityPolicy,
        "X-Content-Type-Options": "nosniff",
        "X-Frame-Options": "DENY",
        "Referrer-Policy": "no-referrer",
    ]

    /// 応答にセキュリティヘッダを足して返す．ルート側が同じヘッダを指定していればそちらを優先する．
    ///
    /// Swifter の `content()` は非公開で，`.ok` などの本文付き応答には直接ヘッダを足せない．
    /// そのため本文を取り出して `.raw` に作り直し，長さは `Content-Length` で明示する．
    static func secured(_ response: HttpResponse) -> HttpResponse {
        switch response {
        case .switchProtocols:
            return response
        case let .raw(code, phrase, headers, writer):
            return .raw(code, phrase, merge(headers ?? [:]), writer)
        case let .ok(body):
            return rebuild(response, body: body) ?? response
        case let .badRequest(body):
            guard let body else { return bodyless(response) }
            return rebuild(response, body: body) ?? response
        default:
            return bodyless(response)
        }
    }

    // MARK: 内部処理

    private static func merge(_ existing: [String: String]) -> [String: String] {
        var merged = existing
        let existingNames = Set(existing.keys.map { $0.lowercased() })
        for (name, value) in headers where !existingNames.contains(name.lowercased()) {
            merged[name] = value
        }
        return merged
    }

    /// 本文のある応答を `.raw` に作り直す．`.custom` のように本文を取り出せないものは nil（そのまま返す）．
    private static func rebuild(_ response: HttpResponse, body: HttpResponseBody) -> HttpResponse? {
        guard let (bytes, contentType) = materialize(body) else { return nil }
        var rebuilt = response.headers()
        if let contentType { rebuilt["Content-Type"] = contentType }
        rebuilt["Content-Length"] = String(bytes.count)
        return .raw(response.statusCode, response.reasonPhrase, merge(rebuilt), { try $0.write(bytes) })
    }

    /// 本文のない応答（404 や 401 など）．`Location` のようなヘッダは `headers()` から引き継ぐ．
    private static func bodyless(_ response: HttpResponse) -> HttpResponse {
        var rebuilt = response.headers()
        rebuilt["Content-Length"] = "0"
        return .raw(response.statusCode, response.reasonPhrase, merge(rebuilt), nil)
    }

    private static func materialize(_ body: HttpResponseBody) -> ([UInt8], String?)? {
        switch body {
        case let .json(object):
            guard let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
            return ([UInt8](data), "application/json")
        case let .text(text):
            return (Array(text.utf8), "text/plain; charset=utf-8")
        case let .html(html):
            return (Array(html.utf8), "text/html; charset=utf-8")
        case let .htmlBody(content):
            let page = "<html><meta charset=\"UTF-8\"><body>\(content)</body></html>"
            return (Array(page.utf8), "text/html; charset=utf-8")
        case let .data(data, contentType):
            return ([UInt8](data), contentType)
        case .custom:
            return nil
        }
    }
}

// MARK: - Host / Origin 検証とログイン

extension ServerViewModel {
    /// ユーザーが追加で許可するホスト名（カンマ区切り）を入れる UserDefaults のキー．
    /// 独自ドメインや Tailscale の名前などでアクセスするときに使う．
    static let extraAllowedHostsDefaultsKey = "extraAllowedHostNames"

    /// Host / Origin の検証を全ルートの手前に差し込む．
    /// - Host: IP アドレス・`localhost`・単一ラベル・`*.local` と，この Mac のホスト名だけ許可する（DNS Rebinding 対策）．
    /// - Origin: ヘッダーがあれば Host と同一オリジンのものだけ許可する（他サイトからの CSRF 対策）．
    func installRequestGuard() {
        let extraHosts = Self.extraAllowedHostNames()
        server.middleware.append { [weak self] request in
            let host = request.headers["host"]
            guard RequestGuard.isAllowedHost(host, extraAllowedHosts: extraHosts) else {
                return self?.rejectedRequest(request, error: "forbidden_host")
            }
            guard RequestGuard.isSameOrigin(request.headers["origin"], hostHeader: host) else {
                return self?.rejectedRequest(request, error: "forbidden_origin")
            }
            return nil
        }
        server.notFoundHandler = { request in
            ServerSecurityHeaders.secured(.notFound)
        }
    }

    private func rejectedRequest(_ request: HttpRequest, error: String) -> HttpResponse {
        logAccess(request, authorized: false)
        let body = Array(#"{"error":"\#(error)"}"#.utf8)
        return ServerSecurityHeaders.secured(.raw(403, "Forbidden", ["Content-Type": "application/json"], { try? $0.write(body) }))
    }

    /// この Mac のホスト名と，ユーザーが追加した名前．
    /// `ProcessInfo.hostName` / `Host.current().names` は逆引きで固まることがあるため，`gethostname` を使う．
    static func extraAllowedHostNames() -> Set<String> {
        var names = Set<String>()
        var buffer = [CChar](repeating: 0, count: 256)
        if gethostname(&buffer, buffer.count - 1) == 0 {
            names.insert(String(cString: buffer).lowercased())
        }
        if let configured = UserDefaults.standard.string(forKey: extraAllowedHostsDefaultsKey) {
            for name in configured.split(separator: ",") {
                let trimmed = name.trimmingCharacters(in: .whitespaces).lowercased()
                if !trimmed.isEmpty { names.insert(trimmed) }
            }
        }
        return names
    }

    // MARK: ログイン

    /// Web クライアントのログイン．PIN が正しければ `HttpOnly; SameSite=Strict` の Cookie を発行する．
    /// JavaScript から Cookie を作ると `HttpOnly` にできず，XSS で PIN を盗まれうるため，サーバーが発行する．
    /// ブルートフォース対策は通常の認証と同じ `PINLockoutTracker` を通る．
    func setupAuthRoutes() {
        server.post["/login"] = { [weak self] request -> HttpResponse in
            guard let self else { return .internalServerError }
            // 古い Cookie や ?pin= ではなく，ログインフォームが送ったヘッダーの PIN だけを検証する．
            let pin = request.headers["x-auth-pin"] ?? ""
            let ok = self.verifyPIN(pin, for: request)
            self.logAccess(request, authorized: ok)
            if !ok {
                let body = Array(#"{"error":"auth_required"}"#.utf8)
                return ServerSecurityHeaders.secured(.raw(401, "Unauthorized",
                    ["Content-Type": "application/json", "WWW-Authenticate": "PIN"],
                    { try? $0.write(body) }))
            }
            let body = Array(#"{"ok":true}"#.utf8)
            return ServerSecurityHeaders.secured(.raw(200, "OK", [
                "Content-Type": "application/json",
                "Cache-Control": "no-store",
                "Set-Cookie": Self.authCookie(pin: pin),
            ], { try? $0.write(body) }))
        }
    }

    /// 認証 Cookie の値．属性は `HttpOnly; SameSite=Strict`（1 年間有効）．
    static func authCookie(pin: String) -> String {
        let encoded = pin.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return "pin=\(encoded); Path=/; Max-Age=31536000; HttpOnly; SameSite=Strict"
    }
}
