import Foundation
import Hummingbird
import HTTPTypes
import MediaServerKit
import NIOCore

// MARK: - メディアへの入口

/// Hummingbird 版のルートが，動画の配信・サムネイル・アップロード・プロキシ・終了へ触るための入口．
/// `HBLibraryServices` と同じく，値と関数だけを渡す（テストでは差し替えられる）．
nonisolated struct HBMediaServices: Sendable {
    var storage: @Sendable () -> MediaStorageURLs
    var maxUploadBytes: @Sendable () -> Int
    /// サムネイル生成を待たせる同時数の制限（上限を超えたら待たせずに仮画像を返す）．
    var thumbnailLimiter: InFlightLimiter
    /// サムネイルを作る．同じ画像の要求は呼び出し側（`ServerThumbnailGenerationCoordinator`）が 1 つにまとめる．
    var generateThumbnail: @Sendable (_ fileURL: URL, _ type: MediaType, _ isOriginal: Bool, _ time: Double?, _ maxPixelSize: Int?) async -> Data?
    var noteTimedThumbnailWritten: @Sendable (_ directory: URL) -> Void
    var placeholderThumbnail: @Sendable () -> Data
    var prepareProxy: @Sendable (_ videoID: UUID, _ quality: String, _ retry: Bool) async -> ProxyPrepareStatus
    /// 指定した動画のプロキシだけを消す（#86）．以前は ID を見ずに全動画のプロキシを消していた．
    var deleteProxies: @Sendable (_ videoID: String) async -> Void
    /// 受け取ったファイルの取り込みを予約する（取り込みの完了は待たない）．取り込み後に一時ファイルを消す．
    var importUpload: @Sendable (_ tempURL: URL, _ albumID: UUID, _ filename: String) -> Void
    /// アプリを終了する（応答を返したあとに行う）．
    var shutdown: @Sendable () -> Void
    /// オンデマンド HLS（#131）．nil なら `/hls/...` は 404．
    var hls: OnDemandHLSManager? = nil
    /// スマホの全画面スクラブ用のスプライトシート（JPEG）を作る（#146）．テストでは差し替える．
    var generateScrubberSprite: @Sendable (_ fileURL: URL, _ manifest: TactileScrubberSpriteManifest, _ sheetIndex: Int) async -> Data? = { fileURL, manifest, sheetIndex in
        await ScrubberSpriteRenderer.coordinatedRender(fileURL: fileURL, manifest: manifest, sheetIndex: sheetIndex)
    }
}

// MARK: - 補助

/// アップロードの受信バイト数を数え，上限を超えたら止める．
private final class UploadByteLimit: @unchecked Sendable {
    struct TooLarge: Error {}

    private let lock = NSLock()
    private let limit: Int
    private var total = 0
    private(set) var exceeded = false

    init(limit: Int) { self.limit = limit }

    func add(_ count: Int) throws {
        lock.lock()
        defer { lock.unlock() }
        total += count
        if total > limit {
            exceeded = true
            throw TooLarge()
        }
    }
}

private extension Response {
    static func jpeg(_ data: Data, status: HTTPResponse.Status = .ok, cacheControl: String) -> Response {
        Response(
            status: status,
            headers: [.contentType: "image/jpeg", .cacheControl: cacheControl],
            body: .init(byteBuffer: ByteBuffer(bytes: data))
        )
    }

    /// HLS のプレイリスト．中身は同じ URL でも変わりうる（段の選び方を変えたときなど）ので，キャッシュさせない．
    static func hlsPlaylist(_ text: String) -> Response {
        Response(
            status: .ok,
            headers: [.contentType: "application/vnd.apple.mpegurl", .cacheControl: "no-cache"],
            body: .init(byteBuffer: ByteBuffer(string: text))
        )
    }
}

// MARK: - ルート

extension HBRouterFactory {
    private static let fileIO = FileIO()
    /// 動画を読むチャンクの大きさ（Swifter 版と同じ 2MiB）．
    private static let videoChunkBytes = 2 * 1024 * 1024
    /// サムネイル生成を待つ最長時間．過ぎたら仮画像を返し，生成は裏で続ける．
    private static let thumbnailWait: Duration = .seconds(5)

    /// 動画の配信・prepare・サムネイル・アップロード（PIN 認証つきのグループ）．
    static func addMediaRoutes(to group: RouterGroup<ArkRequestContext>, library: HBLibraryServices, media: HBMediaServices) {

        group.get("video/:id") { request, context in
            guard let videoID = context.parameters.get("id").flatMap(UUID.init(uuidString:)) else {
                return APIResponse.notFound.hbResponse
            }
            let quality = request.uri.queryParameters.get("q") ?? "original"
            // スナップショットから解決する（メインスレッドを経由しない）．再生開始が Mac UI の状態に左右されない．
            guard let item = library.snapshot().videos.first(where: { $0.id == videoID }),
                  let url = MediaAPI.resolveVideoURL(
                    item: item,
                    quality: quality,
                    storage: media.storage(),
                    fileExists: { FileManager.default.fileExists(atPath: $0) }
                  ) else {
                return APIResponse.notFound.hbResponse
            }
            return try await serveFile(at: url, request: request, context: context)
        }

        group.get("video/:id/subtitle") { _, context in
            guard let videoID = context.parameters.get("id").flatMap(UUID.init(uuidString:)) else {
                return APIResponse.notFound.hbResponse
            }
            let item = library.snapshot().videos.first(where: { $0.id == videoID })
            return MediaAPI.subtitleResponse(
                item: item,
                listDirectory: { try? FileManager.default.contentsOfDirectory(atPath: $0.path) },
                readFile: MediaAPI.readSubtitleFile(at:)
            ).hbResponse
        }

        group.get("video/:id/prepare") { request, context in
            guard let videoID = context.parameters.get("id").flatMap(UUID.init(uuidString:)) else {
                return APIResponse.notFound.hbResponse
            }
            let quality = request.uri.queryParameters.get("q") ?? "1080p"
            let retry = request.uri.queryParameters.get("retry") == "true"
            let status = await media.prepareProxy(videoID, quality, retry)
            return APIJSON.encode(status).hbResponse
        }

        group.get("thumbnail/:id") { request, context in
            try await thumbnail(request: request, context: context, library: library, media: media)
        }

        // スマホの全画面スクラブ（#146）．目録と，格子状にコマを並べたシート画像．
        group.get("video/:id/scrubber") { _, context in
            scrubberManifest(context: context, library: library, media: media)
        }

        group.get("video/:id/scrubber/:sheet") { request, context in
            try await scrubberSheet(request: request, context: context, library: library, media: media)
        }

        group.post("upload") { request, context in
            try await upload(request: request, context: context, library: library, media: media)
        }

        // --- オンデマンド HLS（#131）．認証はほかのルートと同じ（ヘッダか Cookie）．
        // プレイリストの URI は相対なので，プレイヤーは同じオリジンへ Cookie を付けて取りに来る．
        group.get("hls/:id/master.m3u8") { _, context in
            guard let target = hlsTarget(context: context, library: library, media: media),
                  let text = await target.manager.masterPlaylist(mediaID: target.videoID, sourceURL: target.sourceURL) else {
                return APIResponse.notFound.hbResponse
            }
            return Response.hlsPlaylist(text)
        }

        group.get("hls/:id/:variant/:file") { request, context in
            guard let target = hlsTarget(context: context, library: library, media: media),
                  let variant = context.parameters.get("variant"),
                  let name = context.parameters.get("file").flatMap(HLSFileName.init) else {
                return APIResponse.notFound.hbResponse
            }
            if name == .mediaPlaylist {
                guard let text = await target.manager.mediaPlaylist(
                    mediaID: target.videoID, variant: variant, sourceURL: target.sourceURL
                ) else {
                    return APIResponse.notFound.hbResponse
                }
                return Response.hlsPlaylist(text)
            }
            switch await target.manager.file(mediaID: target.videoID, variant: variant, name: name, sourceURL: target.sourceURL) {
            case .file(let url):
                return try await serveFile(at: url, request: request, context: context, mimeType: "video/mp4")
            case .notFound:
                return APIResponse.notFound.hbResponse
            case .unavailable:
                // 変換が間に合わない．プレイヤーは少し待ってから取り直す．
                return HBResponses.jsonError("hls_unavailable", status: .serviceUnavailable, extraHeaders: [HTTPField.Name("Retry-After")!: "2"])
            }
        }
    }

    /// `/hls/:id/...` の対象（動画の ID と元ファイル）．写真・見つからない動画は nil．
    private static func hlsTarget(
        context: ArkRequestContext,
        library: HBLibraryServices,
        media: HBMediaServices
    ) -> (manager: OnDemandHLSManager, videoID: UUID, sourceURL: URL)? {
        guard let manager = media.hls,
              let videoID = context.parameters.get("id").flatMap(UUID.init(uuidString:)),
              let item = library.snapshot().videos.first(where: { $0.id == videoID }) else { return nil }
        guard case .video = item.mediaType else { return nil }
        let storage = media.storage()
        guard let url = LibraryViewModel.resolveFileURL(for: item, videoStorageURL: storage.video, downloadStorageURL: storage.download) else {
            return nil
        }
        return (manager, videoID, url)
    }

    /// 削除系・終了（削除系の PIN 認証つきのグループ）．
    static func addDestructiveRoutes(to group: RouterGroup<ArkRequestContext>, library: HBLibraryServices, media: HBMediaServices) {
        let maxBody = 1_048_576
        func body(_ request: Request) async throws -> Data {
            let buffer = try await request.body.collect(upTo: maxBody)
            return Data(buffer.readableBytesView)
        }

        group.delete("albums/:id") { _, context in
            switch LibraryAPI.prepareDeleteAlbum(albumIDString: context.parameters.get("id"), snapshot: library.snapshot()) {
            case .respond(let response): return response.hbResponse
            case .run(let albumID):
                await library.deleteAlbum(albumID)
                return APIResponse.text("Deleted").hbResponse
            }
        }

        group.post("albums/delete") { request, _ in
            switch LibraryAPI.prepareDeleteAlbums(body: try await body(request)) {
            case .respond(let response): return response.hbResponse
            case .run(let plan):
                let result: LibraryAPI.DeleteAlbumsResponse
                if plan.disposal == .systemTrash {
                    // 実ファイルを macOS のゴミ箱へ送る．1 つでも失敗したらアルバムは消さない．
                    let mediaIDs = LibraryAPI.mediaIDs(inAlbums: plan.albumIDs, snapshot: library.snapshot())
                    let trashResult = await library.moveMediaFilesToSystemTrash(mediaIDs)
                    if trashResult.failures.isEmpty {
                        await library.deleteAlbums(plan.albumIDs, .keep)
                    }
                    result = .init(
                        deletedAlbumIDs: trashResult.failures.isEmpty ? plan.albumIDs : [],
                        systemTrashResult: trashResult
                    )
                } else {
                    await library.deleteAlbums(plan.albumIDs, plan.disposal)
                    result = .init(deletedAlbumIDs: plan.albumIDs, systemTrashResult: nil)
                }
                return APIJSON.encode(result).hbResponse
            }
        }

        group.post("deleteVideos") { request, _ in
            switch LibraryAPI.prepareRemoveFromAlbum(body: try await body(request)) {
            case .respond(let response): return response.hbResponse
            case .run(let remove):
                await library.removeVideosFromAlbum(remove.videoIDs, remove.albumID)
                return APIResponse.text("Deleted successfully").hbResponse
            }
        }

        group.post("deleteVideosCompletely") { request, _ in
            switch LibraryAPI.prepareDeleteVideosCompletely(body: try await body(request)) {
            case .respond(let response): return response.hbResponse
            case .run(let videoIDs):
                await library.deleteVideos(videoIDs)
                return APIResponse.text("Deleted completely successfully").hbResponse
            }
        }

        group.post("moveVideosToSystemTrash") { request, _ in
            switch LibraryAPI.prepareMoveToSystemTrash(body: try await body(request)) {
            case .respond(let response): return response.hbResponse
            case .run(let videoIDs):
                return APIJSON.encode(await library.moveMediaFilesToSystemTrash(videoIDs)).hbResponse
            }
        }

        group.delete("trash") { _, _ in
            await library.emptyTrash()
            return APIResponse.text("Trash emptied").hbResponse
        }

        group.delete("video/:id/proxy") { _, context in
            // ID はファイル名の一部になるので，UUID として正しいものだけを受け付ける（Swifter 版と同じ）．
            guard let idString = context.parameters.get("id"), let videoID = UUID(uuidString: idString) else {
                return APIResponse.badRequest("Invalid video ID").hbResponse
            }
            await media.deleteProxies(videoID.uuidString)
            return APIResponse.text("Deleted").hbResponse
        }

        group.post("server/shutdown") { _, _ in
            media.shutdown()
            return APIResponse.text("Shutdown initiated").hbResponse
        }
    }

    // MARK: ファイル配信

    /// ファイルを配信する．`Range` があれば 206，無ければ全体を返す．中身は塊ごとに読んで流す（全体をメモリに載せない）．
    private static func serveFile(at url: URL, request: Request, context: ArkRequestContext, mimeType: String? = nil) async throws -> Response {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? UInt64 else {
            return APIResponse.internalError.hbResponse
        }
        let mime = mimeType ?? MimeType.forPath(url.path)

        if let rangeHeader = request.headers[.range], let (start, end) = RangeHeader.parse(rangeHeader, totalSize: size) {
            let body = try await fileIO.loadFile(
                path: url.path,
                range: Int(start)...Int(end),
                context: context,
                chunkLength: videoChunkBytes
            )
            return Response(
                status: .partialContent,
                headers: [
                    .contentType: mime,
                    .contentLength: String(end - start + 1),
                    .contentRange: "bytes \(start)-\(end)/\(size)",
                    .acceptRanges: "bytes",
                ],
                body: body
            )
        }

        let body = try await fileIO.loadFile(path: url.path, context: context, chunkLength: videoChunkBytes)
        return Response(
            status: .ok,
            headers: [.contentType: mime, .contentLength: String(size), .acceptRanges: "bytes"],
            body: body
        )
    }

    // MARK: サムネイル

    private static func thumbnail(
        request: Request,
        context: ArkRequestContext,
        library: HBLibraryServices,
        media: HBMediaServices
    ) async throws -> Response {
        guard let videoID = context.parameters.get("id").flatMap(UUID.init(uuidString:)) else {
            return APIResponse.notFound.hbResponse
        }
        let query = request.uri.queryParameters
        let isOriginal = query.get("original") == "true"
        let maxPixelSize = MediaAPI.thumbnailMaxPixelSize(isOriginal: isOriginal, query: query.get("max"))

        let snapshot = library.snapshot()
        let libraryItem = snapshot.videos.first(where: { $0.id == videoID })

        // time= は NaN・無限大・負数でクラッシュや無制限のファイル生成を招くため，
        // 有限・非負の値だけを受け付け，1 秒単位に丸めて動画の長さに収める．
        let timeParam: Double?
        switch MediaAPI.thumbnailTime(query.get("time"), item: libraryItem) {
        case .invalid: return APIResponse.badRequest("Invalid time").hbResponse
        case .none: timeParam = nil
        case .seconds(let seconds): timeParam = seconds
        }

        let storage = media.storage()
        let thumbnailURL = storage.thumbnail.appendingPathComponent(
            MediaAPI.thumbnailFileName(videoID: videoID, time: timeParam, isOriginal: isOriginal, maxPixelSize: maxPixelSize)
        )

        // サムネイルは ID 単位で実質不変なので，クライアント側のキャッシュを許可する．
        // これが無いと iOS はスクロールのたびに同じ画像を取り直す．
        let cacheable = "max-age=3600"
        if let cached = try? Data(contentsOf: thumbnailURL) {
            return .jpeg(cached, cacheControl: cacheable)
        }

        guard let item = libraryItem,
              let fileURL = LibraryViewModel.resolveFileURL(for: item, videoStorageURL: storage.video, downloadStorageURL: storage.download) else {
            return APIResponse.notFound.hbResponse
        }

        // 仮画像がキャッシュされると本物に置き換わらなくなるので，仮画像は no-store．
        let placeholder = { Response.jpeg(media.placeholderThumbnail(), status: .accepted, cacheControl: "no-store") }

        // 生成を待つあいだ接続を握るので，同時に待たせる数を制限する．上限を超えたら待たずに仮画像を返す．
        guard media.thumbnailLimiter.tryEnter() else { return placeholder() }
        defer { media.thumbnailLimiter.leave() }

        // 生成は同じ画像を要求する他のリクエストと共有される（重複排除）ため，待つのをやめても中断しない．
        // 書き込みは続行し，次の取得でキャッシュから返す．
        let generation = Task<Data?, Never> {
            guard let data = await media.generateThumbnail(fileURL, item.mediaType, isOriginal, timeParam, maxPixelSize) else { return nil }
            try? data.write(to: thumbnailURL, options: .atomic)
            if timeParam != nil { media.noteTimedThumbnailWritten(storage.thumbnail) }
            return data
        }
        guard let data = await firstResult(of: generation, within: thumbnailWait) else { return placeholder() }
        return .jpeg(data, cacheControl: cacheable)
    }

    // MARK: フィルムストリップ（#146）

    /// 動画と実ファイルを引き，目録を作る．写真・不明な ID・実ファイルが無いものは nil．
    private static func scrubberSource(
        context: ArkRequestContext,
        library: HBLibraryServices,
        media: HBMediaServices
    ) -> (manifest: TactileScrubberSpriteManifest, fileURL: URL)? {
        guard let videoID = context.parameters.get("id").flatMap(UUID.init(uuidString:)),
              let item = library.snapshot().videos.first(where: { $0.id == videoID }),
              item.mediaType == .video, !item.isInTrash else { return nil }
        let storage = media.storage()
        guard let fileURL = LibraryViewModel.resolveFileURL(
            for: item, videoStorageURL: storage.video, downloadStorageURL: storage.download
        ) else { return nil }
        return (ScrubberSpriteAPI.manifest(for: item, fileURL: fileURL), fileURL)
    }

    private static func scrubberManifest(
        context: ArkRequestContext,
        library: HBLibraryServices,
        media: HBMediaServices
    ) -> Response {
        guard let source = scrubberSource(context: context, library: library, media: media) else {
            return APIResponse.notFound.hbResponse
        }
        // 目録は軽いので毎回作る（ファイルを差し替えたら版が変わる）．
        return APIResponse.json(
            (try? JSONEncoder().encode(ScrubberSpriteAPI.response(for: source.manifest))) ?? Data(),
            noStore: true
        ).hbResponse
    }

    private static func scrubberSheet(
        request: Request,
        context: ArkRequestContext,
        library: HBLibraryServices,
        media: HBMediaServices
    ) async throws -> Response {
        guard let source = scrubberSource(context: context, library: library, media: media),
              let sheetIndex = ScrubberSpriteAPI.sheetIndex(context.parameters.get("sheet"), manifest: source.manifest) else {
            return APIResponse.notFound.hbResponse
        }
        let eTag = source.manifest.eTag(forSheetIndex: sheetIndex)
        // 版が変わらない限り中身は同じなので長く持たせ，再訪時は ETag で確かめる．
        let cacheControl = "max-age=86400"
        if ScrubberSpriteAPI.isNotModified(ifNoneMatch: request.headers[.ifNoneMatch], eTag: eTag) {
            return Response(status: .notModified, headers: [.eTag: eTag, .cacheControl: cacheControl])
        }

        let directory = media.storage().thumbnail.appendingPathComponent(ScrubberSpriteAPI.cacheDirectoryName, isDirectory: true)
        let cacheURL = directory.appendingPathComponent(ScrubberSpriteAPI.cacheFileName(manifest: source.manifest, sheetIndex: sheetIndex))
        func sheetResponse(_ data: Data) -> Response {
            var response = Response.jpeg(data, cacheControl: cacheControl)
            response.headers[.eTag] = eTag
            return response
        }
        if let cached = try? Data(contentsOf: cacheURL) {
            return sheetResponse(cached)
        }

        // 作り終わるまで接続を握るので，サムネイルと同じ同時数の制限に従う．混んでいたら 503 で後から取り直させる．
        guard media.thumbnailLimiter.tryEnter() else {
            return Response(status: .serviceUnavailable, headers: [.retryAfter: "1", .cacheControl: "no-store"])
        }
        defer { media.thumbnailLimiter.leave() }
        guard let data = await media.generateScrubberSprite(source.fileURL, source.manifest, sheetIndex) else {
            return APIResponse.internalError.hbResponse
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: cacheURL, options: .atomic)
        return sheetResponse(data)
    }

    /// `task` の結果か，`timeout` の経過（nil）の，早いほうを返す．`task` 自体は中断しない．
    private static func firstResult(of task: Task<Data?, Never>, within timeout: Duration) async -> Data? {
        await withTaskGroup(of: Data?.self) { group in
            group.addTask { await task.value }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    // MARK: アップロード

    private static func upload(
        request: Request,
        context: ArkRequestContext,
        library: HBLibraryServices,
        media: HBMediaServices
    ) async throws -> Response {
        let limit = media.maxUploadBytes()

        // 宣言された大きさが上限を超えていたら，読み始める前に断る．
        if let declared = request.headers[.contentLength].flatMap({ Int($0) }), declared > limit {
            return APIResponse.payloadTooLarge("File too large").hbResponse
        }

        // X-Filename をサニタイズ（パストラバーサル・不正拡張子を排除）
        let encodedFilename = request.headers[HTTPField.Name("X-Filename")!] ?? ""
        let rawFilename = encodedFilename.removingPercentEncoding ?? encodedFilename
        guard let filename = UploadFilename.sanitize(rawFilename) else {
            return APIResponse.badRequest("Invalid filename").hbResponse
        }

        let targetAlbumID: UUID
        if let albumID = request.headers[HTTPField.Name("X-Album-ID")!].flatMap(UUID.init(uuidString:)) {
            targetAlbumID = albumID
        } else if let allVideos = library.snapshot().albums.first(where: { $0.name == LibraryViewModel.allVideosAlbumName }) {
            targetAlbumID = allVideos.id
        } else {
            return APIResponse.internalError.hbResponse
        }

        // 本文は，メモリに全部載せずにディスクへ流し込む．宣言が嘘でも，実際に受け取った量で上限を守る．
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "_" + filename)
        let counter = UploadByteLimit(limit: limit)
        let counted = request.body.map { buffer -> ByteBuffer in
            try counter.add(buffer.readableBytes)
            return buffer
        }
        do {
            try await fileIO.writeFile(contents: counted, path: tempURL.path, context: context)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            return counter.exceeded
                ? APIResponse.payloadTooLarge("File too large").hbResponse
                : APIResponse.internalError.hbResponse
        }

        media.importUpload(tempURL, targetAlbumID, filename)
        return APIResponse.text("Upload successful").hbResponse
    }
}
