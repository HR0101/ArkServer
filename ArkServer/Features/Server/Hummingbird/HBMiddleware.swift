import Foundation
import HTTPTypes
import Hummingbird
import MediaServerKit
import NIOCore

/// アクセスログに残す 1 件分の情報．
nonisolated struct HBAccessRecord: Sendable {
    let ip: String
    let method: String
    let path: String
    let authorized: Bool
}

nonisolated enum HBHeaderName {
    static let authPIN = HTTPField.Name("X-Auth-PIN")!
    /// QR の使い捨ての合言葉（`POST /pair`）．
    static let pairToken = HTTPField.Name("X-Pair-Token")!
    static let origin = HTTPField.Name("Origin")!
    static let wwwAuthenticate = HTTPField.Name("WWW-Authenticate")!
}

nonisolated enum HBResponses {
    /// `{"error":"..."}` を返す JSON 応答．
    static func jsonError(_ error: String, status: HTTPResponse.Status, extraHeaders: HTTPFields = [:]) -> Response {
        var headers: HTTPFields = [.contentType: "application/json"]
        headers.append(contentsOf: extraHeaders)
        return Response(status: status, headers: headers, body: .init(byteBuffer: ByteBuffer(string: #"{"error":"\#(error)"}"#)))
    }

    static func json(_ data: Data, status: HTTPResponse.Status = .ok, extraHeaders: HTTPFields = [:]) -> Response {
        var headers: HTTPFields = [.contentType: "application/json"]
        headers.append(contentsOf: extraHeaders)
        return Response(status: status, headers: headers, body: .init(byteBuffer: ByteBuffer(bytes: data)))
    }
}

/// 全応答にセキュリティヘッダを付ける．最も外側に置き，ミドルウェアが返す 403 や 401 にも付ける．
/// ルーターが投げるエラー（404 など）も，ここで応答に直してから付ける．
nonisolated struct HBSecurityHeadersMiddleware: RouterMiddleware {
    typealias Context = ArkRequestContext

    /// 付けるヘッダー．CSP は，配信するページのスクリプトのハッシュで作る（Swifter 版と同じ定義）．
    let headers: [String: String]

    init(scriptHash: String?) {
        headers = SecurityHeaderPolicy.headers(scriptHash: scriptHash)
    }

    func handle(_ request: Request, context: Context, next: @concurrent (Request, Context) async throws -> Response) async throws -> Response {
        var response: Response
        do {
            response = try await next(request, context)
        } catch let error as any HTTPResponseError {
            response = try error.response(from: request, context: context)
        } catch {
            response = HBResponses.jsonError("internal_error", status: .internalServerError)
        }
        for (name, value) in headers {
            guard let field = HTTPField.Name(name), response.headers[field] == nil else { continue }
            response.headers[field] = value
        }
        return response
    }
}

/// 1 リクエストごとに，結果（ステータスと所要時間）を記録する．Swifter 版の `AccessLoggingHttpServer` と同じ内容．
/// ルーターが投げるエラー（404 など）も，ステータスを読み取ってから，そのまま投げ直す．
nonisolated struct HBAccessLogMiddleware: RouterMiddleware {
    typealias Context = ArkRequestContext

    let record: @Sendable (AccessLogRecord) -> Void

    func handle(_ request: Request, context: Context, next: @concurrent (Request, Context) async throws -> Response) async throws -> Response {
        let clock = ContinuousClock()
        let start = clock.now
        let status: Int
        do {
            let response = try await next(request, context)
            status = Int(response.status.code)
            log(request, context, status: status, since: start, clock: clock)
            return response
        } catch let error as any HTTPResponseError {
            log(request, context, status: Int(error.status.code), since: start, clock: clock)
            throw error
        } catch {
            log(request, context, status: 500, since: start, clock: clock)
            throw error
        }
    }

    private func log(_ request: Request, _ context: Context, status: Int, since start: ContinuousClock.Instant, clock: ContinuousClock) {
        let elapsed = start.duration(to: clock.now)
        let milliseconds = Int(elapsed.components.seconds * 1_000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
        record(AccessLogRecord(
            date: Date(),
            clientIP: context.clientIP,
            method: request.method.rawValue,
            target: request.uri.path,
            status: status,
            durationMilliseconds: milliseconds
        ))
    }
}

/// Host / Origin の検証（DNS Rebinding と CSRF の対策）．判定は MediaServerKit の `RequestGuard`．
nonisolated struct HBRequestGuardMiddleware: RouterMiddleware {
    typealias Context = ArkRequestContext

    let extraAllowedHosts: Set<String>
    let onRejected: @Sendable (HBAccessRecord) -> Void

    func handle(_ request: Request, context: Context, next: @concurrent (Request, Context) async throws -> Response) async throws -> Response {
        // HTTP/1.1 の Host ヘッダーは authority として保持される．
        let host = request.head.authority
        let rejection: String?
        if !RequestGuard.isAllowedHost(host, extraAllowedHosts: extraAllowedHosts) {
            rejection = "forbidden_host"
        } else if !RequestGuard.isSameOrigin(request.headers[HBHeaderName.origin], hostHeader: host) {
            rejection = "forbidden_origin"
        } else {
            rejection = nil
        }
        if let rejection {
            onRejected(HBAccessRecord(ip: context.clientIP, method: request.method.rawValue, path: request.uri.description, authorized: false))
            return HBResponses.jsonError(rejection, status: .forbidden)
        }
        return try await next(request, context)
    }
}

/// PIN 認証．認可レベル（通常 / 削除系）に応じて判定する．判定は MediaServerKit の `ServerAuthPolicy`．
nonisolated struct HBPINAuthMiddleware: RouterMiddleware {
    typealias Context = ArkRequestContext

    let level: AuthLevel
    let settings: LockedBox<ServerAuthSettings>
    let lockout: PINLockoutTracker
    let onAccess: @Sendable (HBAccessRecord) -> Void

    func handle(_ request: Request, context: Context, next: @concurrent (Request, Context) async throws -> Response) async throws -> Response {
        let authorized = ServerAuthPolicy.authorize(
            level: level,
            settings: settings.value,
            presentedPIN: ServerAuthPolicy.extractPIN(
                headerValue: request.headers[HBHeaderName.authPIN],
                authorizationHeader: request.headers[.authorization],
                cookieHeader: request.headers[.cookie],
                queryValue: request.uri.queryParameters.get("pin"),
                method: request.method.rawValue,
                path: request.uri.path
            ),
            ip: context.clientIP,
            lockout: lockout
        )
        onAccess(HBAccessRecord(ip: context.clientIP, method: request.method.rawValue, path: request.uri.description, authorized: authorized))
        guard authorized else {
            return HBResponses.jsonError("auth_required", status: .unauthorized, extraHeaders: [HBHeaderName.wwwAuthenticate: "PIN"])
        }
        return try await next(request, context)
    }
}
