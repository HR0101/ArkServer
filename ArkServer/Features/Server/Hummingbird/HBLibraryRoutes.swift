import Foundation
import Hummingbird
import HTTPTypes
import MediaServerKit
import NIOCore

// MARK: - ライブラリへの入口

/// Hummingbird 版のルートがライブラリや再生状態へ触るための入口．
/// アプリの状態そのものではなく，スレッドセーフな値と関数だけを渡す（NIO のスレッドから安全に動き，
/// テストでは差し替えられる）．メインスレッドでの変更は，関数の側で `MainActor` に移して行う．
nonisolated struct HBLibraryServices: Sendable {
    var snapshot: @Sendable () -> LibrarySnapshotData
    var fileMetadata: @Sendable (VideoItem) -> VideoFileMetadata
    var storageURLs: @Sendable () -> (video: URL, download: URL)
    var variantsResult: @Sendable (UUID, [VariantScanService.Target], VariantsAPI.Tuning) -> RemoteVariantScanResult
    var createAlbum: @Sendable (LibraryAPI.CreateAlbum) async -> Void
    var renameAlbum: @Sendable (LibraryAPI.RenameAlbum) async -> Void
    var moveVideos: @Sendable (LibraryAPI.MoveVideos) async -> Void
    var restoreFromTrash: @Sendable ([UUID]) async -> Void
    var deleteAlbum: @Sendable (UUID) async -> Void
    var deleteAlbums: @Sendable ([UUID], LibraryAPI.ContentDisposal) async -> Void
    var moveMediaFilesToSystemTrash: @Sendable ([UUID]) async -> SystemTrashResult
    var removeVideosFromAlbum: @Sendable ([UUID], UUID) async -> Void
    var deleteVideos: @Sendable ([UUID]) async -> Void
    var emptyTrash: @Sendable () async -> Void
    var syncStore: WebSyncStore
    var remoteSnapshot: @Sendable () -> RemotePlaybackSnapshot
    var remoteOpen: @Sendable (RemotePlaybackAPI.Open) async -> Void
    var remoteCommand: @Sendable (RemotePlaybackCommandRequest) async -> Bool
    /// 差分切り替え再生のリモコン．つながっていなければ，何も再生していない扱いになる．
    var remoteVariant: HBRemoteVariantServices = .unavailable
    /// 派生メディアの系譜（#136）。ローカル MCP（`POST /mcp` #137）が読む。
    var lineage: @Sendable () -> [MediaLineageRecord] = { [] }
    /// 手元の端末との連携（#147・#152・#153）．つながっていなければ，何も再生していない扱いになる．
    var companion: HBCompanionServices = .unavailable
}

// MARK: - 応答の写し

extension APIResponse {
    /// Hummingbird の応答に写す．
    nonisolated var hbResponse: Response {
        switch self {
        case .json(let data, let noStore):
            var headers: HTTPFields = [.contentType: "application/json"]
            if noStore { headers[.cacheControl] = "no-store" }
            return Response(status: .ok, headers: headers, body: .init(byteBuffer: ByteBuffer(bytes: data)))
        case .text(let message):
            return Self.plain(.ok, message)
        case .webVTT(let vtt):
            return Response(
                status: .ok,
                headers: [.contentType: "text/vtt; charset=utf-8"],
                body: .init(byteBuffer: ByteBuffer(string: vtt))
            )
        case .badRequest(let message):
            return Self.plain(.badRequest, message)
        case .notFound:
            return Self.plain(.notFound, "Not Found")
        case .conflict(let message):
            return Self.plain(.conflict, message)
        case .payloadTooLarge(let message):
            return Self.plain(.contentTooLarge, message)
        case .serviceUnavailable(let data):
            return Response(
                status: .serviceUnavailable,
                headers: [.contentType: "application/json", .cacheControl: "no-store"],
                body: .init(byteBuffer: ByteBuffer(bytes: data))
            )
        case .internalError:
            return Self.plain(.internalServerError, "Internal Server Error")
        }
    }

    private nonisolated static func plain(_ status: HTTPResponse.Status, _ message: String) -> Response {
        Response(
            status: status,
            headers: [.contentType: "text/plain; charset=utf-8"],
            body: .init(byteBuffer: ByteBuffer(string: message))
        )
    }
}

// MARK: - ルート

extension HBRouterFactory {
    /// JSON の要求本文の上限．Swifter 版は本文を全部メモリに載せるので，ここでも大きすぎるものは断る．
    private static let maxJSONBodyBytes = 1_048_576

    private static func readBody(_ request: Request, limit: Int) async throws -> Data {
        let buffer = try await request.body.collect(upTo: limit)
        return Data(buffer.readableBytesView)
    }

    /// 軽い API（アルバム・一覧・ゴミ箱・同期・リモート再生）を足す．`group` は PIN 認証つきのグループ．
    static func addLibraryRoutes(to group: RouterGroup<ArkRequestContext>, services: HBLibraryServices) {

        // --- 読み取り ---
        group.get("albums") { _, _ in
            LibraryAPI.albums(snapshot: services.snapshot()).hbResponse
        }

        group.get("albums/:id/videos") { _, context in
            LibraryAPI.albumVideos(
                snapshot: services.snapshot(),
                albumIDString: context.parameters.get("id"),
                fileMetadata: services.fileMetadata
            ).hbResponse
        }

        group.get("albums/:id/variants") { request, context in
            guard let albumIDString = context.parameters.get("id"), let albumID = UUID(uuidString: albumIDString) else {
                return APIResponse.badRequest("Invalid album ID").hbResponse
            }
            let snapshot = services.snapshot()
            guard let album = snapshot.albums.first(where: { $0.id == albumID }) else {
                return APIResponse.notFound.hbResponse
            }
            let urls = services.storageURLs()
            let targets = VariantsAPI.targets(
                album: album,
                snapshot: snapshot,
                videoStorageURL: urls.video,
                downloadStorageURL: urls.download,
                fileMetadata: services.fileMetadata
            )
            let tuning = VariantsAPI.Tuning(query: { request.uri.queryParameters.get($0) })
            let result = services.variantsResult(albumID, targets, tuning)
            return APIJSON.encode(result, iso8601Dates: true).hbResponse
        }

        group.get("trash") { _, _ in
            LibraryAPI.trash(snapshot: services.snapshot(), fileMetadata: services.fileMetadata).hbResponse
        }

        // --- アルバムと動画の変更（削除系は段階 3） ---
        group.post("albums/create") { request, _ in
            let body = try await readBody(request, limit: maxJSONBodyBytes)
            switch LibraryAPI.prepareCreateAlbum(body: body) {
            case .respond(let response):
                return response.hbResponse
            case .run(let create):
                // 反映が済んでから応答する（直後の一覧取得に，反映前の状態を返さないため）
                await services.createAlbum(create)
                return APIResponse.text("Created").hbResponse
            }
        }

        group.post("albums/:id/rename") { request, context in
            let body = try await readBody(request, limit: maxJSONBodyBytes)
            switch LibraryAPI.prepareRenameAlbum(
                albumIDString: context.parameters.get("id"),
                body: body,
                snapshot: services.snapshot()
            ) {
            case .respond(let response):
                return response.hbResponse
            case .run(let rename):
                await services.renameAlbum(rename)
                return APIResponse.text("Renamed").hbResponse
            }
        }

        group.post("move") { request, _ in
            let body = try await readBody(request, limit: maxJSONBodyBytes)
            switch LibraryAPI.prepareMoveVideos(body: body) {
            case .respond(let response):
                return response.hbResponse
            case .run(let move):
                await services.moveVideos(move)
                return APIResponse.text("Moved successfully").hbResponse
            }
        }

        group.post("trash/restore") { request, _ in
            let body = try await readBody(request, limit: maxJSONBodyBytes)
            switch LibraryAPI.prepareRestoreFromTrash(body: body) {
            case .respond(let response):
                return response.hbResponse
            case .run(let videoIDs):
                await services.restoreFromTrash(videoIDs)
                return APIResponse.text("Restored").hbResponse
            }
        }

        // --- 視聴位置・お気に入り・履歴の同期 ---
        group.get("sync") { _, _ in
            SyncAPI.get(store: services.syncStore).hbResponse
        }

        // `navigator.sendBeacon` は必ず POST になるので，PUT と同じ処理を POST にも置く．
        let syncWrite: @Sendable (Request, ArkRequestContext) async throws -> Response = { request, _ in
            // 上限ちょうどを超えたかを `SyncAPI` に判定させるため，1 バイト多く読む
            let body = try await readBody(request, limit: SyncAPI.maxBodyBytes + 1)
            return SyncAPI.put(store: services.syncStore, body: body).hbResponse
        }
        group.put("sync", use: syncWrite)
        group.post("sync", use: syncWrite)

        // --- リモート再生 ---
        group.get("remote/playback") { _, _ in
            RemotePlaybackAPI.state(services.remoteSnapshot()).hbResponse
        }

        group.post("remote/playback/open") { request, _ in
            let body = try await readBody(request, limit: maxJSONBodyBytes)
            switch RemotePlaybackAPI.prepareOpen(body: body, snapshot: services.snapshot()) {
            case .respond(let response):
                return response.hbResponse
            case .run(let open):
                await services.remoteOpen(open)
                return APIResponse.text("Opened").hbResponse
            }
        }

        group.post("remote/playback/command") { request, _ in
            let body = try await readBody(request, limit: maxJSONBodyBytes)
            switch RemotePlaybackAPI.prepareCommand(body: body) {
            case .respond(let response):
                return response.hbResponse
            case .run(let command):
                let handled = await services.remoteCommand(command)
                return RemotePlaybackAPI.commandResult(handled: handled, snapshot: services.remoteSnapshot()).hbResponse
            }
        }

        // --- 差分切り替え再生のリモコン ---
        addRemoteVariantRoutes(to: group, librarySnapshot: services.snapshot, services: services.remoteVariant)

        // --- ローカル MCP（#137） ---
        // 外部の AI クライアント（Claude Code など）向けの MCP サーバー．Streamable HTTP の JSON 応答だけに対応する．
        // ほかの API と同じ PIN 認証（`X-Auth-PIN` か `Authorization: Bearer <PIN>`）と Host/Origin 検証を通る．
        // 公開するのは読み取りだけの道具（検索・アルバム一覧・系譜・タイムライン書き出し）で，ライブラリは書き換えない．
        let mcp = LocalMCPServer(librarySnapshot: services.snapshot, lineageSnapshot: services.lineage)
        group.post("mcp") { request, _ in
            let body = try await readBody(request, limit: maxJSONBodyBytes)
            guard let reply = mcp.handleJSON(body) else {
                // 通知（応答の要らないメッセージ）は，本文なしの 202 で受け付ける．
                return Response(status: .accepted)
            }
            return HBResponses.json(reply, extraHeaders: [.cacheControl: "no-store"])
        }

        // サーバーから送る通知の経路（SSE）は持たない．仕様どおり 405 で「無い」と伝える．
        group.get("mcp") { _, _ in
            Response(status: .methodNotAllowed, headers: [.allow: "POST"])
        }
    }
}
