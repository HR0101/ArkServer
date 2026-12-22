import Foundation
import HTTPTypes
import Hummingbird
import MediaServerKit
import NIOCore

// MARK: - 依存の受け渡し

/// ブラウザ UI として返す静的な内容．
nonisolated struct HBServerContent: Sendable {
    let page: String
    let manifest: String
    let pwaIcon: Data
}

/// `GET /server/status` が返す内容（Swifter 版と同じ形）．
nonisolated struct HBServerStatus: Codable, Sendable {
    let uptime: Int
    let maxUploadBytes: Int
}

/// Hummingbird 版サーバーが外から受け取る依存．アプリの状態そのものは持たず，値と関数だけを受け取る．
/// これにより NIO のスレッドから安全に動き，アプリを起動せずに単体テストできる．
nonisolated struct HBServerDependencies: Sendable {
    let content: HBServerContent
    let authSettings: LockedBox<ServerAuthSettings>
    let lockout: PINLockoutTracker
    let extraAllowedHosts: Set<String>
    let status: @Sendable () -> HBServerStatus
    let library: HBLibraryServices
    let media: HBMediaServices
    let onAccess: @Sendable (HBAccessRecord) -> Void
    /// 1 リクエストごとの結果（ステータス・所要時間）の記録先．既定では何もしない．
    var accessLog: @Sendable (AccessLogRecord) -> Void = { _ in }
    /// `GET /healthz` の判定に使う，ライブラリの状態とディスクの空き．
    var health: @Sendable () -> HealthInputs = { .healthy }
    /// 画面の QR から PIN を打たずに接続するための，使い捨ての合言葉（`GET /pair`）．
    var pairing = PairingTokenStore()
}

// MARK: - ルーター

nonisolated enum HBRouterFactory {
    /// Swifter 版と同じ振る舞いのルーターを作る（土台，軽い API，削除系，動画配信・サムネイル・アップロード）．
    ///
    /// 外側から順に，セキュリティヘッダ → Host/Origin 検証 → （ルートごとに）PIN 認証 を通る．
    static func makeRouter(_ dependencies: HBServerDependencies) -> Router<ArkRequestContext> {
        // HEAD は GET と同じ経路で（本文なしで）答える．Swifter 版はメソッドを区別しなかったため，互換のため．
        let router = Router(context: ArkRequestContext.self, options: [.autoGenerateHeadEndpoints])
        router.add(middleware: HBSecurityHeadersMiddleware(scriptHash: WebClientResources.scriptHash(ofPage: dependencies.content.page)))
        // アクセスログは，Host/Origin 検証の外側に置く．403 や 401，404 も記録するため．
        router.add(middleware: HBAccessLogMiddleware(record: dependencies.accessLog))
        router.add(middleware: HBRequestGuardMiddleware(
            extraAllowedHosts: dependencies.extraAllowedHosts,
            onRejected: dependencies.onAccess
        ))

        // --- 認証なしのルート（ブラウザ UI の入口） ---
        router.get("/") { request, context in
            dependencies.onAccess(HBAccessRecord(ip: context.clientIP, method: "GET", path: request.uri.description, authorized: true))
            return Response(
                status: .ok,
                headers: [.contentType: "text/html; charset=utf-8"],
                body: .init(byteBuffer: ByteBuffer(string: dependencies.content.page))
            )
        }

        router.get("manifest.webmanifest") { request, context in
            dependencies.onAccess(HBAccessRecord(ip: context.clientIP, method: "GET", path: request.uri.description, authorized: true))
            return Response(
                status: .ok,
                headers: [.contentType: "application/manifest+json; charset=utf-8", .cacheControl: "no-cache"],
                body: .init(byteBuffer: ByteBuffer(string: dependencies.content.manifest))
            )
        }

        // 死活監視用．PIN なしでは状態の 1 値だけ，PIN が合う（認証オフを含む）と詳細を返す．
        // PIN を提示して間違えた場合も 401 にはせず，簡易な応答にする（監視ツールが止まらないように）．
        router.get("healthz") { request, context in
            dependencies.onAccess(HBAccessRecord(ip: context.clientIP, method: "GET", path: request.uri.description, authorized: true))
            let detailed = ServerAuthPolicy.authorize(
                level: .standard,
                settings: dependencies.authSettings.value,
                presentedPIN: ServerAuthPolicy.extractPIN(
                    headerValue: request.headers[HBHeaderName.authPIN],
                    authorizationHeader: request.headers[.authorization],
                    cookieHeader: request.headers[.cookie],
                    queryValue: request.uri.queryParameters.get("pin"),
                    method: request.method.rawValue,
                    path: request.uri.path
                ),
                ip: context.clientIP,
                lockout: dependencies.lockout
            )
            return HealthAPI.response(inputs: dependencies.health(), uptime: dependencies.status().uptime, detailed: detailed).hbResponse
        }

        router.get("pwa-icon.png") { request, context in
            guard !dependencies.content.pwaIcon.isEmpty else { throw HTTPError(.notFound) }
            dependencies.onAccess(HBAccessRecord(ip: context.clientIP, method: "GET", path: request.uri.description, authorized: true))
            return Response(
                status: .ok,
                headers: [.contentType: "image/png", .cacheControl: "public, max-age=86400"],
                body: .init(byteBuffer: ByteBuffer(bytes: dependencies.content.pwaIcon))
            )
        }

        // --- ログイン：PIN が正しければ HttpOnly の Cookie を発行する ---
        router.post("login") { request, context in
            let pin = request.headers[HBHeaderName.authPIN] ?? ""
            let authorized = !pin.isEmpty && dependencies.lockout.verify(
                pin: pin,
                expected: dependencies.authSettings.value.pin,
                ip: context.clientIP
            )
            dependencies.onAccess(HBAccessRecord(ip: context.clientIP, method: "POST", path: request.uri.description, authorized: authorized))
            guard authorized else {
                return HBResponses.jsonError("auth_required", status: .unauthorized, extraHeaders: [HBHeaderName.wwwAuthenticate: "PIN"])
            }
            return HBResponses.json(
                Data(#"{"ok":true}"#.utf8),
                extraHeaders: [.cacheControl: "no-store", .setCookie: ServerAuthPolicy.authCookie(pin: pin)]
            )
        }

        // --- QR から iPhone アプリを接続：使い捨ての合言葉が正しければ，PIN を返す（アプリが打ったのと同じに保存する） ---
        // 合言葉は `X-Pair-Token` で受け取る（URL に載せない）．PIN を受け取れるのは，Mac の画面の QR を読めた端末だけ．
        router.post("pair") { request, context in
            let settings = dependencies.authSettings.value
            let token = request.headers[HBHeaderName.pairToken] ?? ""
            let paired = settings.authEnabled && !settings.pin.isEmpty && dependencies.pairing.consume(token)
            dependencies.onAccess(HBAccessRecord(ip: context.clientIP, method: "POST", path: "/pair", authorized: paired))
            guard paired else {
                return HBResponses.jsonError("pair_invalid", status: .unauthorized)
            }
            let body = (try? JSONEncoder().encode(["pin": settings.pin])) ?? Data()
            return HBResponses.json(
                body,
                extraHeaders: [.cacheControl: "no-store", .setCookie: ServerAuthPolicy.authCookie(pin: settings.pin)]
            )
        }

        // --- 通常の認証が必要なルート ---
        let standard = router.group().add(middleware: HBPINAuthMiddleware(
            level: .standard,
            settings: dependencies.authSettings,
            lockout: dependencies.lockout,
            onAccess: dependencies.onAccess
        ))

        standard.get("server/status") { _, _ in
            let data = (try? JSONEncoder().encode(dependencies.status())) ?? Data()
            return HBResponses.json(data)
        }

        addLibraryRoutes(to: standard, services: dependencies.library)
        addCompanionRoutes(to: standard, services: dependencies.library.companion)
        addMediaRoutes(to: standard, library: dependencies.library, media: dependencies.media)

        // 削除系は，PIN 認証をオフにしていても「削除時のみ PIN」がオンなら PIN を求める．
        let destructive = router.group().add(middleware: HBPINAuthMiddleware(
            level: .destructive,
            settings: dependencies.authSettings,
            lockout: dependencies.lockout,
            onAccess: dependencies.onAccess
        ))
        addDestructiveRoutes(to: destructive, library: dependencies.library, media: dependencies.media)

        return router
    }
}

// MARK: - 起動と停止

/// Hummingbird 版サーバーの起動・停止．Swifter 版と同じく，待ち受けポートを返す．
nonisolated final class HummingbirdServerEngine: @unchecked Sendable {
    enum EngineError: Error {
        case stoppedBeforeListening
    }

    private let lock = NSLock()
    private var runTask: Task<Void, Never>?

    var isRunning: Bool {
        lock.withLock { runTask != nil }
    }

    /// 待ち受けを始め，実際のポート番号を返す．ポートが使えないときは例外を投げる．
    func start(port: Int, dependencies: HBServerDependencies) async throws -> Int {
        await stop()

        let signal = StartSignal()
        let app = Application(
            router: HBRouterFactory.makeRouter(dependencies),
            configuration: .init(address: .hostname("0.0.0.0", port: port), serverName: "ArkServer"),
            onServerRunning: { channel in
                signal.fulfill(.success(channel.localAddress?.port ?? port))
            }
        )

        let task = Task {
            do {
                try await app.run()
            } catch {
                signal.fulfill(.failure(error))
            }
            // 待ち受け開始前に終わった場合（停止の要求など）
            signal.fulfill(.failure(EngineError.stoppedBeforeListening))
        }
        lock.withLock { runTask = task }

        do {
            return try await signal.wait()
        } catch {
            lock.withLock { runTask = nil }
            task.cancel()
            throw error
        }
    }

    /// 停止して，ポートが解放されるまで待つ．
    func stop() async {
        let task = lock.withLock { () -> Task<Void, Never>? in
            let current = runTask
            runTask = nil
            return current
        }
        task?.cancel()
        await task?.value
    }

    /// 待ち受け開始（またはその失敗）を，ちょうど 1 回だけ待ち手へ伝える．
    private final class StartSignal: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Int, Error>?
        private var result: Result<Int, Error>?

        func wait() async throws -> Int {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if let result {
                    lock.unlock()
                    continuation.resume(with: result)
                } else {
                    self.continuation = continuation
                    lock.unlock()
                }
            }
        }

        func fulfill(_ newResult: Result<Int, Error>) {
            lock.lock()
            guard result == nil else {
                lock.unlock()
                return
            }
            result = newResult
            let waiting = continuation
            continuation = nil
            lock.unlock()
            waiting?.resume(with: newResult)
        }
    }
}
