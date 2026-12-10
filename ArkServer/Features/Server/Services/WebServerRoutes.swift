import AppKit
import OSLog
import Foundation
import MediaServerKit
import Swifter

extension ServerViewModel {
    private nonisolated enum MainBridgeOutcome<Value> {
        case value(Value)
        case unavailable(HttpResponse)
    }

    private nonisolated func runOnMainValue<T: Sendable>(
        _ work: @escaping @Sendable @MainActor () -> T
    ) -> MainBridgeOutcome<T> {
        switch mainThreadBridge.run(work) {
        case .completed(let value):
            return .value(value)
        case .shuttingDown, .timedOut:
            let body = Array(#"{"error":"server_busy_or_stopping"}"#.utf8)
            return .unavailable(.raw(503, "Service Unavailable", ["Content-Type": "application/json"], { try? $0.write(body) }))
        }
    }

    private nonisolated func runOnMainOrUnavailable(
        _ work: @escaping @Sendable @MainActor () -> Void
    ) -> HttpResponse? {
        switch mainThreadBridge.run(work) {
        case .completed:
            return nil
        case .shuttingDown, .timedOut:
            let body = Array(#"{"error":"server_busy_or_stopping"}"#.utf8)
            return .raw(503, "Service Unavailable", ["Content-Type": "application/json"], { try? $0.write(body) })
        }
    }

    // MARK: - API Routes
    func setupRoutes() {
        // 起動時のライブラリの状態を，/healthz が読むスナップショットへ反映する
        dataManager?.refreshHealthSnapshot()

        // 全ルートより先に Host / Origin を検証し，ログイン用ルートを登録する（WebServerSecurity.swift）
        installRequestGuard()
        setupAuthRoutes()

        server["/"] = { [weak self] request -> HttpResponse in
            self?.logAccess(request, authorized: true)
            return ServerSecurityHeaders.secured(.ok(.html(WebClientHTML.page)))
        }

        server["/manifest.webmanifest"] = { [weak self] request -> HttpResponse in
            self?.logAccess(request, authorized: true)
            let headers = [
                "Content-Type": "application/manifest+json; charset=utf-8",
                "Cache-Control": "no-cache"
            ]
            return ServerSecurityHeaders.secured(.raw(200, "OK", headers, { writer in
                try? writer.write(Data(WebClientHTML.manifest.utf8))
            }))
        }

        server["/pwa-icon.png"] = { [weak self] request -> HttpResponse in
            guard let self, !self.pwaIconData.isEmpty else { return .notFound }
            self.logAccess(request, authorized: true)
            let headers = [
                "Content-Type": "image/png",
                "Cache-Control": "public, max-age=86400"
            ]
            return ServerSecurityHeaders.secured(.raw(200, "OK", headers, { writer in
                try? writer.write(self.pwaIconData)
            }))
        }

        // 死活監視用．PIN なしでは状態の 1 値だけ，PIN が合う（認証オフを含む）と詳細を返す。
        // PIN を提示して間違えた場合も 401 にはせず，簡易な応答にする（監視ツールが止まらないように）。
        server["/healthz"] = { [weak self] request -> HttpResponse in
            guard let self = self, let dataManager = self.dataManager else {
                return ServerSecurityHeaders.secured(APIResponse.serviceUnavailable(Data(#"{"status":"error"}"#.utf8)).swifterResponse)
            }
            self.logAccess(request, authorized: true)
            let detailed = self.isAuthorized(request, level: .standard)
            let uptime = self.snapshotServerStartTime.value.map { Int(Date().timeIntervalSince($0)) } ?? 0
            let inputs = HealthInputs(
                library: dataManager.snapshotHealth.value,
                freeDiskBytes: HealthAPI.freeDiskBytes(at: dataManager.videoStorageURL)
            )
            return ServerSecurityHeaders.secured(
                HealthAPI.response(inputs: inputs, uptime: uptime, detailed: detailed).swifterResponse)
        }

        server["/albums"] = protected { [weak self] _ -> HttpResponse in
            guard let self = self, let dataManager = self.dataManager else { return .internalServerError }
            // メインスレッドを経由せずスナップショットから応答する。
            // Mac UI が忙しくても応答が遅れず、リクエストラッシュが UI を乱すこともない。
            return LibraryAPI.albums(snapshot: dataManager.snapshotLibrary.value).swifterResponse
        }

        server["/albums/:id/videos"] = protected { [weak self] request -> HttpResponse in
            guard let self = self, let dataManager = self.dataManager else { return .internalServerError }
            // 並べ替え「サイズ/変更日/最後に開いた日」用の実ファイル属性は，Mac 側の一覧と同じ
            // キャッシュ（LibraryViewModel.fileMetadata）を共有するので，開くたびに全件を stat し直すことはない。
            return LibraryAPI.albumVideos(
                snapshot: dataManager.snapshotLibrary.value,
                albumIDString: request.params[":id"],
                fileMetadata: { dataManager.fileMetadata(for: $0) }
            ).swifterResponse
        }

        // 差分動画の探索。実ファイルを持っているのは Mac だけなので検出はここで行い、
        // クライアントには結果（どの動画が同じ束か）だけを渡す。
        // 指紋づくりに時間がかかるぶんは `/video/:id/prepare` と同じく、
        // 「いまわかっていること＋進み具合」を返して繰り返し尋ねてもらう。
        server["/albums/:id/variants"] = protected { [weak self] request -> HttpResponse in
            guard let self = self, let dataManager = self.dataManager,
                  let albumIDString = request.params[":id"], let albumID = UUID(uuidString: albumIDString) else {
                return .badRequest(.text("Invalid album ID"))
            }
            let snapshot = dataManager.snapshotLibrary.value
            guard let album = snapshot.albums.first(where: { $0.id == albumID }) else { return .notFound }
            let tuning = VariantsAPI.Tuning(query: { name in request.queryParams.first(where: { $0.0 == name })?.1 })
            let result = self.variantScanner.result(
                albumID: albumID,
                targets: VariantsAPI.targets(
                    album: album,
                    snapshot: snapshot,
                    videoStorageURL: dataManager.videoStorageURL,
                    downloadStorageURL: dataManager.downloadStorageURL,
                    fileMetadata: { dataManager.fileMetadata(for: $0) }
                ),
                tolerance: tuning.tolerance,
                maxAverageDistance: tuning.distance,
                titleInfluence: tuning.title
            )
            return APIJSON.encode(result, iso8601Dates: true).swifterResponse
        }

        server["/server/status"] = protected { [weak self] _ -> HttpResponse in
            var uptime = 0
            if let start = self?.snapshotServerStartTime.value {
                uptime = Int(Date().timeIntervalSince(start))
            }
            // Swifter はボディを全てメモリへ展開してからハンドラを呼ぶため、サーバー側の
            // サイズチェックはメモリ枯渇を防げない。クライアントがアップロード前に
            // 自分でサイズ判定できるよう、上限を公開しておく。
            struct StatusData: Codable { let uptime: Int; let maxUploadBytes: Int }
            let status = StatusData(uptime: uptime, maxUploadBytes: self?.maxUploadBytes ?? 0)
            if let data = try? JSONEncoder().encode(status) {
                return .ok(.data(data, contentType: "application/json"))
            }
            return .internalServerError
        }

        server["/remote/playback"] = protected { [weak self] _ -> HttpResponse in
            guard let self else { return .internalServerError }
            return RemotePlaybackAPI.state(self.remotePlaybackSession.snapshot.value).swifterResponse
        }

        server.post["/remote/playback/open"] = protected { [weak self] request -> HttpResponse in
            guard let self, let dataManager = self.dataManager else { return .internalServerError }
            switch RemotePlaybackAPI.prepareOpen(body: Data(request.body), snapshot: dataManager.snapshotLibrary.value) {
            case .respond(let response):
                return response.swifterResponse
            case .run(let open):
                if let unavailable = self.runOnMainOrUnavailable({
                    self.remotePlaybackSession.open(playlist: open.playlist, current: open.current)
                }) {
                    return unavailable
                }
                return APIResponse.text("Opened").swifterResponse
            }
        }

        server.post["/remote/playback/command"] = protected { [weak self] request -> HttpResponse in
            guard let self else { return .internalServerError }
            switch RemotePlaybackAPI.prepareCommand(body: Data(request.body)) {
            case .respond(let response):
                return response.swifterResponse
            case .run(let command):
                let handled: Bool
                switch self.runOnMainValue({
                    self.remotePlaybackSession.perform(command)
                }) {
                case .value(let value):
                    handled = value
                case .unavailable(let errorResponse):
                    return errorResponse
                }
                return RemotePlaybackAPI.commandResult(
                    handled: handled,
                    snapshot: self.remotePlaybackSession.snapshot.value
                ).swifterResponse
            }
        }

        server.post["/server/shutdown"] = protectedDestructive { [weak self] _ -> HttpResponse in
            DispatchQueue.main.async {
                self?.stopServerInternal()
                NSApplication.shared.terminate(nil)
            }
            return .ok(.text("Shutdown initiated"))
        }

        server.post["/albums/create"] = protected { [weak self] request -> HttpResponse in
            guard let self = self, let dataManager = self.dataManager else { return .internalServerError }
            switch LibraryAPI.prepareCreateAlbum(body: Data(request.body)) {
            case .respond(let response):
                return response.swifterResponse
            case .run(let create):
                // 予約(async)だけして即OKを返すと、直後の一覧取得に反映前の状態が返る。
                // 変更系は低頻度なので、ブリッジ経由でメインスレッドでの反映完了を待ってから応答する。
                if let unavailable = self.runOnMainOrUnavailable({
                    _ = dataManager.createAlbum(name: create.name, type: create.type)
                }) {
                    return unavailable
                }
                return APIResponse.text("Created").swifterResponse
            }
        }

        server.delete["/albums/:id"] = protectedDestructive { [weak self] request -> HttpResponse in
            guard let self = self, let dataManager = self.dataManager,
                  let idStr = request.params[":id"], let id = UUID(uuidString: idStr) else { return .badRequest(.text("Invalid ID")) }
            let snapshot = dataManager.snapshotLibrary.value
            guard let album = snapshot.albums.first(where: { $0.id == id }) else { return .notFound }
            guard album.name != LibraryViewModel.allVideosAlbumName,
                  album.name != LibraryViewModel.allPhotosAlbumName else {
                return .badRequest(.text("System albums cannot be deleted"))
            }
            if let unavailable = self.runOnMainOrUnavailable({ dataManager.deleteAlbum(albumID: id) }) {
                return unavailable
            }
            return .ok(.text("Deleted"))
        }

        server.post["/albums/delete"] = protectedDestructive { [weak self] request -> HttpResponse in
            guard let self, let dataManager = self.dataManager else {
                return .internalServerError
            }
            struct DeleteAlbumsRequest: Codable {
                let albumIds: [String]
                let contentDisposal: String
            }
            struct DeleteAlbumsResponse: Codable {
                let deletedAlbumIDs: [UUID]
                let systemTrashResult: SystemTrashResult?
            }
            guard let deleteRequest = try? JSONDecoder().decode(
                DeleteAlbumsRequest.self,
                from: Data(request.body)
            ) else {
                return .badRequest(.text("Invalid request body"))
            }
            let albumIDs = deleteRequest.albumIds.compactMap(UUID.init(uuidString:))
            guard !albumIDs.isEmpty else {
                return .badRequest(.text("No valid album IDs"))
            }
            let contentDisposal: LibraryViewModel.AlbumContentDisposal
            switch deleteRequest.contentDisposal {
            case "keep": contentDisposal = .keep
            case "appTrash": contentDisposal = .trash
            case "complete": contentDisposal = .delete
            case "systemTrash": contentDisposal = .systemTrash
            default:
                return .badRequest(.text("Invalid content disposal"))
            }
            let response: DeleteAlbumsResponse
            if case .systemTrash = contentDisposal {
                let snapshot = dataManager.snapshotLibrary.value
                let targetIDs = Set(albumIDs)
                let mediaIDs = Array(Set(
                    snapshot.albums
                        .filter { targetIDs.contains($0.id) }
                        .flatMap(\.videoIDs)
                ))
                let trashResult: SystemTrashResult
                switch self.runOnMainValue({
                    let result = dataManager.moveMediaFilesToSystemTrash(videoIDs: mediaIDs)
                    if result.failures.isEmpty {
                        dataManager.deleteAlbums(
                            albumIDs: albumIDs,
                            contentDisposal: .keep
                        )
                    }
                    return result
                }) {
                case .value(let result):
                    trashResult = result
                case .unavailable(let errorResponse):
                    return errorResponse
                }
                response = DeleteAlbumsResponse(
                    deletedAlbumIDs: trashResult.failures.isEmpty ? albumIDs : [],
                    systemTrashResult: trashResult
                )
            } else {
                if let unavailable = self.runOnMainOrUnavailable({
                    dataManager.deleteAlbums(
                        albumIDs: albumIDs,
                        contentDisposal: contentDisposal
                    )
                }) {
                    return unavailable
                }
                response = DeleteAlbumsResponse(
                    deletedAlbumIDs: albumIDs,
                    systemTrashResult: nil
                )
            }
            guard let responseData = try? JSONEncoder().encode(response) else {
                return .internalServerError
            }
            return .ok(.data(responseData, contentType: "application/json"))
        }

        server.post["/albums/:id/rename"] = protected { [weak self] request -> HttpResponse in
            guard let self = self, let dataManager = self.dataManager else { return .internalServerError }
            switch LibraryAPI.prepareRenameAlbum(
                albumIDString: request.params[":id"],
                body: Data(request.body),
                snapshot: dataManager.snapshotLibrary.value
            ) {
            case .respond(let response):
                return response.swifterResponse
            case .run(let rename):
                if let unavailable = self.runOnMainOrUnavailable({ dataManager.renameAlbums([rename.albumID: rename.name]) }) {
                    return unavailable
                }
                return APIResponse.text("Renamed").swifterResponse
            }
        }

        server.post["/move"] = protected { [weak self] request -> HttpResponse in
            guard let self = self, let dataManager = self.dataManager else { return .internalServerError }
            switch LibraryAPI.prepareMoveVideos(body: Data(request.body)) {
            case .respond(let response):
                return response.swifterResponse
            case .run(let move):
                if let unavailable = self.runOnMainOrUnavailable({
                    dataManager.moveVideos(videoIDs: move.videoIDs, from: move.sourceAlbumID, to: move.targetAlbumID)
                }) {
                    return unavailable
                }
                return APIResponse.text("Moved successfully").swifterResponse
            }
        }

        server.post["/deleteVideos"] = protectedDestructive { [weak self] request -> HttpResponse in
            guard let self = self, let dataManager = self.dataManager else { return .internalServerError }
            struct DelRequest: Codable { let videoIds: [String]; let albumId: String }
            do {
                let req = try JSONDecoder().decode(DelRequest.self, from: Data(request.body))
                let videoUUIDs = req.videoIds.compactMap { UUID(uuidString: $0) }
                guard let albumUUID = UUID(uuidString: req.albumId) else { return .badRequest(.text("Invalid Album ID")) }
                if let unavailable = self.runOnMainOrUnavailable({ dataManager.removeVideosFromAlbum(videoIDs: videoUUIDs, albumID: albumUUID) }) {
                    return unavailable
                }
                return .ok(.text("Deleted successfully"))
            } catch { return .badRequest(.text("Invalid request body")) }
        }

        server.post["/deleteVideosCompletely"] = protectedDestructive { [weak self] request -> HttpResponse in
            guard let self = self, let dataManager = self.dataManager else { return .internalServerError }
            struct DelRequest: Codable { let videoIds: [String] }
            do {
                let req = try JSONDecoder().decode(DelRequest.self, from: Data(request.body))
                let videoUUIDs = req.videoIds.compactMap { UUID(uuidString: $0) }
                if let unavailable = self.runOnMainOrUnavailable({ dataManager.deleteVideos(videoIDs: videoUUIDs) }) {
                    return unavailable
                }
                return .ok(.text("Deleted completely successfully"))
            } catch { return .badRequest(.text("Invalid request body")) }
        }

        server.post["/moveVideosToSystemTrash"] = protectedDestructive { [weak self] request -> HttpResponse in
            guard let self, let dataManager = self.dataManager else {
                return .internalServerError
            }
            struct MoveToSystemTrashRequest: Codable {
                let videoIds: [String]
            }
            guard let trashRequest = try? JSONDecoder().decode(
                MoveToSystemTrashRequest.self,
                from: Data(request.body)
            ) else {
                return .badRequest(.text("Invalid request body"))
            }
            let videoIDs = trashRequest.videoIds.compactMap(UUID.init(uuidString:))
            guard !videoIDs.isEmpty else {
                return .badRequest(.text("No valid video IDs"))
            }
            let result: SystemTrashResult
            switch self.runOnMainValue({
                dataManager.moveMediaFilesToSystemTrash(videoIDs: videoIDs)
            }) {
            case .value(let value):
                result = value
            case .unavailable(let errorResponse):
                return errorResponse
            }
            guard let responseData = try? JSONEncoder().encode(result) else {
                return .internalServerError
            }
            return .ok(.data(responseData, contentType: "application/json"))
        }

        server["/trash"] = protected { [weak self] _ -> HttpResponse in
            guard let self, let dataManager = self.dataManager else { return .internalServerError }
            return LibraryAPI.trash(
                snapshot: dataManager.snapshotLibrary.value,
                fileMetadata: { dataManager.fileMetadata(for: $0) }
            ).swifterResponse
        }

        server.post["/trash/restore"] = protected { [weak self] request -> HttpResponse in
            guard let self, let dataManager = self.dataManager else { return .internalServerError }
            switch LibraryAPI.prepareRestoreFromTrash(body: Data(request.body)) {
            case .respond(let response):
                return response.swifterResponse
            case .run(let videoIDs):
                if let unavailable = self.runOnMainOrUnavailable({ dataManager.restoreFromTrash(videoIDs: videoIDs) }) {
                    return unavailable
                }
                return APIResponse.text("Restored").swifterResponse
            }
        }

        server.delete["/trash"] = protectedDestructive { [weak self] _ -> HttpResponse in
            guard let self, let dataManager = self.dataManager else { return .internalServerError }
            if let unavailable = self.runOnMainOrUnavailable({ dataManager.emptyTrash() }) {
                return unavailable
            }
            return .ok(.text("Trash emptied"))
        }

        server.post["/upload"] = protected { [weak self] request -> HttpResponse in
            guard let self = self, let dataManager = self.dataManager else { return .internalServerError }

            // サイズ上限の確認（Swifter はボディを全展開済みなので、ここではディスク書き込みを防ぐ）
            guard request.body.count <= self.maxUploadBytes else {
                return .raw(413, "Payload Too Large", ["Content-Type": "text/plain"], { try? $0.write(Array("File too large".utf8)) })
            }

            // X-Filename をサニタイズ（パストラバーサル・不正拡張子を排除）
            let encodedFilename = request.headers["x-filename"] ?? ""
            let rawFilename = encodedFilename.removingPercentEncoding ?? encodedFilename
            guard let filename = UploadFilename.sanitize(rawFilename) else {
                return .badRequest(.text("Invalid filename"))
            }
            let albumIdStr = request.headers["x-album-id"] ?? ""

            let tempDir = FileManager.default.temporaryDirectory
            let tempURL = tempDir.appendingPathComponent(UUID().uuidString + "_" + filename)

            let data = Data(request.body)
            do {
                try data.write(to: tempURL)

                let targetAlbumID: UUID
                if let aid = UUID(uuidString: albumIdStr) {
                    targetAlbumID = aid
                } else {
                    guard let allVideos = dataManager.snapshotLibrary.value.albums.first(where: { $0.name == LibraryViewModel.allVideosAlbumName }) else {
                        return .internalServerError
                    }
                    targetAlbumID = allVideos.id
                }

                DispatchQueue.main.async {
                    Task {
                        await dataManager.importMedia(from: tempURL, to: targetAlbumID, customFilename: filename)
                        try? FileManager.default.removeItem(at: tempURL)
                    }
                }
                return .ok(.text("Upload successful"))
            } catch {
                return .internalServerError
            }
        }

        server["/video/:id"] = protected { [weak self] request -> HttpResponse in
            guard let self = self, let dataManager = self.dataManager,
                  let videoIDString = request.params[":id"],
                  let videoID = UUID(uuidString: videoIDString) else { return .notFound }

            let quality = request.queryParams.first(where: { $0.0 == "q" })?.1 ?? "original"

            // スナップショットから解決（メインスレッド非経由）。再生開始が Mac UI の状態に左右されない。
            guard let videoItem = dataManager.snapshotLibrary.value.videos.first(where: { $0.id == videoID }) else { return .notFound }
            let extPath = videoItem.externalFilePath
            let internalFilename = videoItem.internalFilename
            let vURL = dataManager.videoStorageURL
            let dURL = dataManager.downloadStorageURL
            let pURL = dataManager.proxyStorageURL

            var videoURL: URL?
            if quality == "1080p" {
                // クライアントが小文字UUIDで送ってきても、Mac側で生成したファイル名（大文字）と
                // 一致するよう正規化したUUID文字列を使う（大文字小文字を区別するボリューム対策）。
                let proxyURL = pURL.appendingPathComponent("\(videoID.uuidString)_1080p.mp4")
                if FileManager.default.fileExists(atPath: proxyURL.path) { videoURL = proxyURL }
            } else if quality == "540p" {
                let proxyURL = pURL.appendingPathComponent("\(videoID.uuidString)_540p.mp4")
                if FileManager.default.fileExists(atPath: proxyURL.path) { videoURL = proxyURL }
            }

            if videoURL == nil {
                if let path = extPath {
                    let extURL = URL(fileURLWithPath: path)
                    if FileManager.default.fileExists(atPath: extURL.path) { videoURL = extURL }
                }
                if videoURL == nil && !internalFilename.isEmpty {
                    let hiddenURL = vURL.appendingPathComponent(internalFilename)
                    if FileManager.default.fileExists(atPath: hiddenURL.path) { videoURL = hiddenURL }
                    else {
                        let downloadURL = dURL.appendingPathComponent(internalFilename)
                        if FileManager.default.fileExists(atPath: downloadURL.path) { videoURL = downloadURL }
                    }
                }
            }
            guard let url = videoURL else { return .notFound }
            return self.serveFile(at: url, request: request)
        }

        server["/video/:id/subtitle"] = protected { [weak self] request -> HttpResponse in
            guard let self = self, let dataManager = self.dataManager,
                  let videoIDString = request.params[":id"],
                  let videoID = UUID(uuidString: videoIDString) else { return .notFound }
            // スナップショットから解決する（メインスレッドを経由しない）。
            let item = dataManager.snapshotLibrary.value.videos.first(where: { $0.id == videoID })
            return MediaAPI.subtitleResponse(
                item: item,
                listDirectory: { try? FileManager.default.contentsOfDirectory(atPath: $0.path) },
                readFile: MediaAPI.readSubtitleFile(at:)
            ).swifterResponse
        }

        server["/video/:id/prepare"] = protected { [weak self] request -> HttpResponse in
            guard let self = self, let dataManager = self.dataManager,
                  let rawIDStr = request.params[":id"], let parsedID = UUID(uuidString: rawIDStr) else { return .notFound }
            let idStr = parsedID.uuidString
            let quality = request.queryParams.first(where: { $0.0 == "q" })?.1 ?? "1080p"
            let shouldRetry = request.queryParams.contains(where: { $0.0 == "retry" && $0.1 == "true" })
            let key = "\(idStr)_\(quality)"
            let proxyFileURL = dataManager.proxyStorageURL.appendingPathComponent("\(key).mp4")
            let proxyState = dataManager.snapshotProxyState.value

            var state = "generating"
            var progress = 0.0
            var message: String?

            if FileManager.default.fileExists(atPath: proxyFileURL.path) {
                state = "ready"
            } else if let p = proxyState.progressMap[key] {
                state = "generating"; progress = p
            } else if let failure = proxyState.failureMap[key], !shouldRetry {
                state = "failed"; message = failure
            } else {
                state = "generating"; progress = 0
                DispatchQueue.main.async {
                    if shouldRetry {
                        dataManager.retryOnDemandProxy(videoID: idStr, quality: quality)
                    } else {
                        dataManager.startOnDemandProxy(videoID: idStr, quality: quality)
                    }
                }
            }
            struct PrepareResp: Codable { let state: String; let progress: Double; let message: String? }
            if let data = try? JSONEncoder().encode(PrepareResp(state: state, progress: progress, message: message)) {
                return .ok(.data(data, contentType: "application/json"))
            }
            return .internalServerError
        }

        server.delete["/video/:id/proxy"] = protectedDestructive { [weak self] request -> HttpResponse in
            guard let self = self, let dataManager = self.dataManager else { return .internalServerError }
            // 指定された動画のプロキシだけを消す．以前は ID を見ずに全動画のプロキシを消していた．
            // ID はファイル名の一部になるので，UUID として正しいものだけを受け付ける．
            guard let idString = request.params[":id"], let videoID = UUID(uuidString: idString) else {
                return .badRequest(.text("Invalid video ID"))
            }
            if let unavailable = self.runOnMainOrUnavailable({ _ = dataManager.deleteProxies(videoID: videoID.uuidString) }) {
                return unavailable
            }
            return .ok(.text("Deleted"))
        }

        server["/thumbnail/:id"] = protected { [weak self] request -> HttpResponse in
            guard let self = self, let dataManager = self.dataManager,
                  let videoIDString = request.params[":id"],
                  let videoID = UUID(uuidString: videoIDString) else { return .notFound }

            let isOriginal = request.queryParams.contains(where: { $0.0 == "original" && $0.1 == "true" })
            let timeString = request.queryParams.first(where: { $0.0 == "time" })?.1
            let maxPixelSize = self.thumbnailMaxPixelSize(from: request.queryParams, isOriginal: isOriginal)

            // time= は NaN・無限大・負数でクラッシュや無制限のファイル生成を招くため，
            // 有限・非負の値だけを受け付け，1 秒単位に丸めて動画の長さに収める．
            var timeParam: Double?
            if let timeString {
                let libraryItem = dataManager.snapshotLibrary.value.videos.first(where: { $0.id == videoID })
                switch ThumbnailRequest.parseTime(timeString, duration: libraryItem?.duration ?? 0) {
                case .invalid:
                    return .badRequest(.text("Invalid time"))
                case .seconds(let seconds):
                    // 写真に時刻は無意味．ファイルを増やさないよう，通常のサムネイルとして扱う．
                    timeParam = libraryItem?.mediaType == .photo ? nil : seconds
                case .none:
                    break
                }
            }

            let fileName: String
            if let t = timeParam {
                fileName = "\(videoID.uuidString)_t\(ThumbnailRequest.milliseconds(of: t)).jpg"
            } else if isOriginal, let maxPixelSize {
                fileName = "\(videoID.uuidString)_fit\(maxPixelSize).jpg"
            } else {
                fileName = isOriginal ? "\(videoID.uuidString)_original.jpg" : "\(videoID.uuidString).jpg"
            }
            let thumbnailURL = dataManager.thumbnailStorageURL.appendingPathComponent(fileName)

            // サムネイルはID単位で実質不変なのでクライアント側キャッシュを許可する。
            // これがないと iOS はスクロールのたびに同じ画像を再取得する。
            let thumbnailCacheHeaders = [
                "Content-Type": "image/jpeg",
                "Cache-Control": "max-age=3600"
            ]

            if let cachedData = try? Data(contentsOf: thumbnailURL) {
                return .raw(200, "OK", thumbnailCacheHeaders, { writer in
                    try? writer.write(cachedData)
                })
            }

            // スナップショットから解決（メインスレッド非経由）。スクロール中のサムネイル要求
            // ラッシュが Mac UI をカクつかせず、Mac UI が忙しくてもサムネ応答が遅れない。
            guard let item = dataManager.snapshotLibrary.value.videos.first(where: { $0.id == videoID }),
                  let fileUrl = LibraryViewModel.resolveFileURL(
                    for: item,
                    videoStorageURL: dataManager.videoStorageURL,
                    downloadStorageURL: dataManager.downloadStorageURL
                  ) else { return .notFound }

            // 生成待ちでワーカースレッドを最大 5 秒ブロックするため，同時に待たせる数を制限する。
            // 上限を超えたら待たずに仮画像を返す（クライアントはあとで取り直す）。
            let placeholderHeaders = ["Content-Type": "image/jpeg", "Cache-Control": "no-store"]
            guard self.thumbnailRequestLimiter.tryEnter() else {
                return .raw(202, "Accepted", placeholderHeaders, { writer in
                    try? writer.write(self.placeholderData)
                })
            }
            defer { self.thumbnailRequestLimiter.leave() }

            let semaphore = DispatchSemaphore(value: 0)
            var generatedData: Data? = nil

            // 生成は同じ画像を要求する他のリクエストと共有される（重複排除）ため，タイムアウトしても
            // 中断しない。書き込みは続行し，次の取得でキャッシュから返す。
            Task {
                if let data = await self.generateThumbnailData(for: fileUrl, type: item.mediaType, quality: .high, isOriginal: isOriginal, requestedTime: timeParam, maxPixelSize: maxPixelSize) {
                    try? data.write(to: thumbnailURL, options: .atomic)
                    if timeParam != nil {
                        self.thumbnailCacheTrimmer.noteTimedThumbnailWritten(in: dataManager.thumbnailStorageURL)
                    }
                    generatedData = data
                }
                semaphore.signal()
            }

            let result = semaphore.wait(timeout: .now() + 5.0)

            if result == .success, let data = generatedData {
                return .raw(200, "OK", thumbnailCacheHeaders, { writer in
                    try? writer.write(data)
                })
            } else {
                // 仮画像がキャッシュされると本物のサムネイルに置き換わらなくなるため no-store
                return .raw(202, "Accepted", placeholderHeaders, { writer in
                    try? writer.write(self.placeholderData)
                })
            }
        }

        setupSyncRoutes()

        AppLog.server.info("API のルートを設定しました")
    }

}
