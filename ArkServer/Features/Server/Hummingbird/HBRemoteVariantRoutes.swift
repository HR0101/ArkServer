import Foundation
import Hummingbird
import NIOCore

// MARK: - 差分切り替え再生のリモコンへの入口

/// Hummingbird 版のルートが，差分切り替え再生のリモコンで使う入口．
/// `HBLibraryServices` と同じく，スレッドセーフな値と関数だけを渡す．
nonisolated struct HBRemoteVariantServices: Sendable {
    var snapshot: @Sendable () -> RemoteVariantSnapshot
    var open: @Sendable ([VideoItem]) async -> Void
    var command: @Sendable (RemoteVariantCommandRequest) async -> Bool

    /// 再生画面につながっていないときの入口（テストなどで使う）．何も再生していない扱いになる．
    static let unavailable = HBRemoteVariantServices(
        snapshot: { .idle },
        open: { _ in },
        command: { _ in false }
    )
}

// MARK: - ルート

extension HBRouterFactory {
    /// 差分のリモコンの本文の上限．どれも小さな JSON．
    private static let maxRemoteVariantBodyBytes = 16_384

    /// `/remote/variant` 系を足す．`group` は PIN 認証つきのグループ（Mac リモコンと同じ扱い）．
    static func addRemoteVariantRoutes(
        to group: RouterGroup<ArkRequestContext>,
        librarySnapshot: @escaping @Sendable () -> LibrarySnapshotData,
        services: HBRemoteVariantServices
    ) {
        let readBody: @Sendable (Request) async throws -> Data = { request in
            let buffer = try await request.body.collect(upTo: maxRemoteVariantBodyBytes)
            return Data(buffer.readableBytesView)
        }

        group.get("remote/variant") { _, _ in
            RemoteVariantAPI.state(services.snapshot()).hbResponse
        }

        group.post("remote/variant/open") { request, _ in
            let body = try await readBody(request)
            switch RemoteVariantAPI.prepareOpen(body: body, snapshot: librarySnapshot()) {
            case .respond(let response):
                return response.hbResponse
            case .run(let videos):
                await services.open(videos)
                return APIResponse.text("Opened").hbResponse
            }
        }

        group.post("remote/variant/command") { request, _ in
            let body = try await readBody(request)
            switch RemoteVariantAPI.prepareCommand(body: body) {
            case .respond(let response):
                return response.hbResponse
            case .run(let command):
                let handled = await services.command(command)
                return RemoteVariantAPI.commandResult(handled: handled, snapshot: services.snapshot()).hbResponse
            }
        }
    }
}
