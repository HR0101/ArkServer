import Foundation
import MediaServerKit

// MARK: - 共通の応答

/// ルートが返す内容．HTTP サーバーの実装（Swifter / Hummingbird）に依存しない．
/// 各エンジンは，この値を自分の応答型に写すだけにする．組み立てと検証をここに置くことで，
/// 2 つのエンジンの応答がずれないようにする（#119 の移行中は両方が動くため）．
nonisolated enum APIResponse: Sendable {
    /// JSON 本文．`noStore` が true なら `Cache-Control: no-store` を付ける．
    case json(Data, noStore: Bool = false)
    /// 200 とプレーンテキスト．
    case text(String)
    /// 200 と WebVTT（`text/vtt`）．ブラウザの `<track>` へ渡す字幕．
    case webVTT(String)
    case badRequest(String)
    case notFound
    case conflict(String)
    case payloadTooLarge(String)
    /// 503 と JSON 本文（`/healthz` が，ライブラリを使えないときに返す）．
    case serviceUnavailable(Data)
    case internalError
}

/// 「検証が済んで実行できる」か「ここで応答を返す」かのどちらか．
/// メインスレッドでの変更は各エンジンが行うので，検証と実行を分けて返す．
nonisolated enum APIStep<Value: Sendable>: Sendable {
    case run(Value)
    case respond(APIResponse)
}

nonisolated enum APIJSON {
    static func encode<T: Encodable>(_ value: T, iso8601Dates: Bool = false) -> APIResponse {
        let encoder = JSONEncoder()
        if iso8601Dates { encoder.dateEncodingStrategy = .iso8601 }
        guard let data = try? encoder.encode(value) else { return .internalError }
        return .json(data)
    }
}

// MARK: - 死活監視（/healthz）

/// `/healthz` の判定に必要な，アプリ側の状態．
nonisolated struct HealthInputs: Sendable {
    var library: LibraryHealth
    var freeDiskBytes: Int64?

    static let healthy = HealthInputs(library: .ready, freeDiskBytes: nil)
}

nonisolated enum HealthAPI {
    /// `GET /healthz`．認証なしでは状態の 1 値だけ，認証済み（認証オフを含む）では詳細を返す．
    /// ライブラリを使えないときだけ 503．
    static func response(inputs: HealthInputs, uptime: Int, detailed: Bool) -> APIResponse {
        let report = HealthEvaluator.evaluate(library: inputs.library, freeDiskBytes: inputs.freeDiskBytes, uptime: uptime)
        let body = detailed ? HealthEvaluator.detailJSON(report) : HealthEvaluator.summaryJSON(report)
        return report.status == .error ? .serviceUnavailable(body) : .json(body, noStore: true)
    }

    /// `url` を含むボリュームの空き容量（バイト）．取得できなければ nil．
    static func freeDiskBytes(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}

// MARK: - ライブラリ（アルバム・動画一覧・ゴミ箱）

nonisolated enum LibraryAPI {
    /// システムのアルバム（名前の変更や削除ができない）か．
    static func isSystemAlbumName(_ name: String) -> Bool {
        name == LibraryViewModel.allVideosAlbumName || name == LibraryViewModel.allPhotosAlbumName
    }

    // MARK: 読み取り

    /// `GET /albums`．ゴミ箱の動画は数えない．
    static func albums(snapshot: LibrarySnapshotData) -> APIResponse {
        let trashedIDs = Set(snapshot.videos.filter { $0.isInTrash }.map { $0.id })
        let infos = snapshot.albums.map { album -> RemoteAlbumInfo in
            let validVideos = album.videoIDs.filter { !trashedIDs.contains($0) }
            return RemoteAlbumInfo(
                id: album.id.uuidString,
                name: album.name,
                videoCount: validVideos.count,
                type: album.type.rawValue,
                coverVideoID: validVideos.first?.uuidString
            )
        }
        return APIJSON.encode(infos, iso8601Dates: true)
    }

    /// `GET /albums/:id/videos`．
    static func albumVideos(
        snapshot: LibrarySnapshotData,
        albumIDString: String?,
        fileMetadata: (VideoItem) -> VideoFileMetadata
    ) -> APIResponse {
        guard let albumIDString, let albumID = UUID(uuidString: albumIDString) else {
            return .badRequest("Invalid album ID")
        }
        guard let album = snapshot.albums.first(where: { $0.id == albumID }) else { return .notFound }

        let memberIDs = Set(album.videoIDs)
        let videoItems = snapshot.videos.filter { memberIDs.contains($0.id) && !$0.isInTrash }
        let customAlbumByVideoID = firstCustomAlbumIDs(in: snapshot.albums)

        let infos = videoItems.map { video in
            remoteVideoInfo(video, parentAlbumID: customAlbumByVideoID[video.id], metadata: fileMetadata(video))
        }
        return APIJSON.encode(infos, iso8601Dates: true)
    }

    /// `GET /trash`．
    static func trash(
        snapshot: LibrarySnapshotData,
        fileMetadata: (VideoItem) -> VideoFileMetadata
    ) -> APIResponse {
        let customAlbumByVideoID = firstCustomAlbumIDs(in: snapshot.albums)
        let infos = snapshot.videos.filter(\.isInTrash).map { video in
            remoteVideoInfo(video, parentAlbumID: customAlbumByVideoID[video.id], metadata: fileMetadata(video))
        }
        return APIJSON.encode(infos, iso8601Dates: true)
    }

    /// 動画ごとの「カスタムアルバム」を 1 回の走査で作る（アルバムの並び順で，最初に見つかったものを優先）．
    private static func firstCustomAlbumIDs(in albums: [Album]) -> [UUID: String] {
        var result: [UUID: String] = [:]
        for album in albums where !isSystemAlbumName(album.name) {
            for videoID in album.videoIDs where result[videoID] == nil {
                result[videoID] = album.id.uuidString
            }
        }
        return result
    }

    private static func remoteVideoInfo(_ video: VideoItem, parentAlbumID: String?, metadata: VideoFileMetadata) -> RemoteVideoInfo {
        RemoteVideoInfo(
            id: video.id.uuidString,
            filename: video.originalFilename,
            duration: video.duration,
            importDate: video.importDate,
            creationDate: video.creationDate,
            mediaType: video.mediaType.rawValue,
            parentAlbumID: parentAlbumID,
            fileSize: metadata.size,
            modificationDate: metadata.modificationDate,
            accessDate: metadata.accessDate
        )
    }

    // MARK: 変更（検証だけ．反映はエンジン側がメインスレッドで行う）

    struct CreateAlbum: Sendable {
        let name: String
        let type: AlbumType
    }

    /// `POST /albums/create`．
    static func prepareCreateAlbum(body: Data) -> APIStep<CreateAlbum> {
        struct Request: Codable { let name: String; let type: String }
        guard let request = try? JSONDecoder().decode(Request.self, from: body) else {
            return .respond(.badRequest("Invalid request"))
        }
        return .run(CreateAlbum(name: request.name, type: AlbumType(rawValue: request.type) ?? .video))
    }

    struct RenameAlbum: Sendable {
        let albumID: UUID
        let name: String
    }

    /// `POST /albums/:id/rename`．
    static func prepareRenameAlbum(albumIDString: String?, body: Data, snapshot: LibrarySnapshotData) -> APIStep<RenameAlbum> {
        guard let albumIDString, let albumID = UUID(uuidString: albumIDString) else {
            return .respond(.badRequest("Invalid album ID"))
        }
        struct Request: Codable { let name: String }
        guard let request = try? JSONDecoder().decode(Request.self, from: body) else {
            return .respond(.badRequest("Invalid request body"))
        }
        let name = request.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80, !isSystemAlbumName(name) else {
            return .respond(.badRequest("Invalid album name"))
        }
        guard let album = snapshot.albums.first(where: { $0.id == albumID }) else { return .respond(.notFound) }
        guard !isSystemAlbumName(album.name) else {
            return .respond(.badRequest("System albums cannot be renamed"))
        }
        guard !snapshot.albums.contains(where: { $0.id != albumID && $0.name == name }) else {
            return .respond(.conflict("Album name already exists"))
        }
        return .run(RenameAlbum(albumID: albumID, name: name))
    }

    struct MoveVideos: Sendable {
        let videoIDs: [UUID]
        let sourceAlbumID: UUID
        let targetAlbumID: UUID
    }

    /// `POST /move`．
    static func prepareMoveVideos(body: Data) -> APIStep<MoveVideos> {
        struct Request: Codable { let videoIds: [String]; let sourceAlbumId: String; let targetAlbumId: String }
        guard let request = try? JSONDecoder().decode(Request.self, from: body) else {
            return .respond(.badRequest("Invalid request body"))
        }
        guard let source = UUID(uuidString: request.sourceAlbumId),
              let target = UUID(uuidString: request.targetAlbumId) else {
            return .respond(.badRequest("Invalid IDs"))
        }
        return .run(MoveVideos(
            videoIDs: request.videoIds.compactMap { UUID(uuidString: $0) },
            sourceAlbumID: source,
            targetAlbumID: target
        ))
    }

    /// `POST /trash/restore`．
    static func prepareRestoreFromTrash(body: Data) -> APIStep<[UUID]> {
        struct Request: Codable { let videoIds: [String] }
        guard let request = try? JSONDecoder().decode(Request.self, from: body) else {
            return .respond(.badRequest("Invalid request body"))
        }
        let ids = request.videoIds.compactMap(UUID.init(uuidString:))
        guard !ids.isEmpty else { return .respond(.badRequest("No valid video IDs")) }
        return .run(ids)
    }
}

// MARK: - 差分動画の探索

nonisolated enum VariantsAPI {
    /// `GET /albums/:id/variants` の対象（動画だけ）を組み立てる．
    static func targets(
        album: Album,
        snapshot: LibrarySnapshotData,
        videoStorageURL: URL,
        downloadStorageURL: URL,
        fileMetadata: (VideoItem) -> VideoFileMetadata
    ) -> [VariantScanService.Target] {
        let memberIDs = Set(album.videoIDs)
        let videos = snapshot.videos.filter {
            memberIDs.contains($0.id) && !$0.isInTrash && $0.mediaType == .video
        }
        return videos.compactMap { item in
            guard let url = LibraryViewModel.resolveFileURL(
                for: item,
                videoStorageURL: videoStorageURL,
                downloadStorageURL: downloadStorageURL
            ) else { return nil }
            let meta = fileMetadata(item)
            return VariantScanService.Target(
                item: item,
                url: url,
                stamp: VariantSignatureStore.Stamp(size: meta.size, modified: meta.modificationDate)
            )
        }
    }

    /// 探索の調整値（クエリ）．読めないときは既定値を使う．
    struct Tuning: Sendable {
        let tolerance: Double
        let distance: Double
        let title: Double

        init(query: (String) -> String?) {
            func number(_ name: String, _ fallback: Double) -> Double {
                query(name).flatMap(Double.init) ?? fallback
            }
            tolerance = number("tolerance", 0.2)
            distance = number("distance", 10)
            title = number("title", 4)
        }
    }
}

// MARK: - 視聴位置・お気に入り・履歴の同期

nonisolated enum SyncAPI {
    /// 1MiB はおおよそ1.2万エントリ相当．progress 500 / history 200 / favorites 5000 の設計上限に
    /// 十分な余裕があり，暴走したクライアントのメモリ展開も止められる．
    static let maxBodyBytes = 1_048_576

    /// `GET /sync`．端末間の同期状態がプロキシやブラウザにキャッシュされると同期の意味を失うので no-store．
    static func get(store: WebSyncStore) -> APIResponse {
        .json(store.snapshotData(), noStore: true)
    }

    /// `PUT /sync` と `POST /sync`（`navigator.sendBeacon` は必ず POST になる）．
    /// クライアントの「全体像」を受け取り，サーバー保管分とマージした結果を返す．
    static func put(store: WebSyncStore, body: Data) -> APIResponse {
        guard body.count <= maxBodyBytes else { return .payloadTooLarge("Sync payload too large") }
        guard let doc = try? JSONDecoder().decode(WebSyncStore.SyncDoc.self, from: body) else {
            return .badRequest("Invalid sync body")
        }
        return .json(store.merge(incoming: doc))
    }
}

// MARK: - リモート再生

nonisolated enum RemotePlaybackAPI {
    /// `GET /remote/playback`．
    static func state(_ snapshot: RemotePlaybackSnapshot) -> APIResponse {
        APIJSON.encode(snapshot)
    }

    struct Open: Sendable {
        let playlist: [VideoItem]
        let current: VideoItem
        /// 再生を始める位置（秒）。手元の続きを Mac へ渡すとき（#153）。nil なら前回の続きから。
        var startSeconds: Double? = nil
    }

    /// `POST /remote/playback/open`．
    static func prepareOpen(body: Data, snapshot: LibrarySnapshotData) -> APIStep<Open> {
        guard let request = try? JSONDecoder().decode(RemotePlaybackOpenRequest.self, from: body),
              let videoID = UUID(uuidString: request.videoID) else {
            return .respond(.badRequest("Invalid request body"))
        }
        guard let current = snapshot.videos.first(where: {
            $0.id == videoID && !$0.isInTrash && $0.mediaType == .video
        }) else {
            return .respond(.notFound)
        }

        let requestedAlbum = request.albumID.flatMap(UUID.init(uuidString:)).flatMap { albumID in
            snapshot.albums.first(where: { $0.id == albumID })
        }
        let defaultAlbum = snapshot.albums.first(where: { $0.name == LibraryViewModel.allVideosAlbumName })
        let sourceAlbum = requestedAlbum ?? defaultAlbum
        let videosByID = Dictionary(snapshot.videos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var playlist = sourceAlbum?.videoIDs.compactMap { videosByID[$0] }.filter {
            !$0.isInTrash && $0.mediaType == .video
        } ?? []
        if !playlist.contains(current) { playlist.append(current) }
        // 壊れた値や負の値は無視して，前回の続きから始める
        let startSeconds = request.startSeconds.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        return .run(Open(playlist: playlist, current: current, startSeconds: startSeconds))
    }

    /// `POST /remote/playback/command` の本文．
    static func prepareCommand(body: Data) -> APIStep<RemotePlaybackCommandRequest> {
        guard let command = try? JSONDecoder().decode(RemotePlaybackCommandRequest.self, from: body) else {
            return .respond(.badRequest("Invalid request body"))
        }
        return .run(command)
    }

    /// コマンドを実行した結果の応答．処理できなければ 409．
    static func commandResult(handled: Bool, snapshot: RemotePlaybackSnapshot) -> APIResponse {
        guard handled else { return .conflict("No active player or invalid command") }
        return APIJSON.encode(snapshot)
    }
}

// MARK: - 差分切り替え再生のリモコン

nonisolated enum RemoteVariantAPI {
    /// 差分切り替え再生に必要な最少の本数．
    private static let minVariantCount = 2

    /// `GET /remote/variant`．
    static func state(_ snapshot: RemoteVariantSnapshot) -> APIResponse {
        APIJSON.encode(snapshot)
    }

    /// `POST /remote/variant/open`．並びは送られてきた順のまま（先頭が最初に見える 1 本になる）．
    static func prepareOpen(body: Data, snapshot: LibrarySnapshotData) -> APIStep<[VideoItem]> {
        guard let request = try? JSONDecoder().decode(RemoteVariantOpenRequest.self, from: body) else {
            return .respond(.badRequest("Invalid request body"))
        }
        let videosByID = Dictionary(snapshot.videos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // 同じ動画が重なっていたら 1 本にまとめる
        var seen = Set<UUID>()
        let videos = request.videoIDs
            .compactMap(UUID.init(uuidString:))
            .filter { seen.insert($0).inserted }
            .compactMap { videosByID[$0] }
            .filter { !$0.isInTrash && $0.mediaType == .video }
        guard videos.count >= minVariantCount else {
            return .respond(.badRequest("差分切り替え再生には2本以上の動画が必要です"))
        }
        return .run(videos)
    }

    /// `POST /remote/variant/command` の本文．
    static func prepareCommand(body: Data) -> APIStep<RemoteVariantCommandRequest> {
        guard let command = try? JSONDecoder().decode(RemoteVariantCommandRequest.self, from: body) else {
            return .respond(.badRequest("Invalid request body"))
        }
        return .run(command)
    }

    /// コマンドを実行した結果の応答．処理できなければ 409．
    static func commandResult(handled: Bool, snapshot: RemoteVariantSnapshot) -> APIResponse {
        guard handled else { return .conflict("差分切り替え再生が動いていないか，操作を受け付けられません") }
        return APIJSON.encode(snapshot)
    }
}
