import Foundation
import MediaServerKit

/// 動画・サムネイル・プロキシの保存先．
nonisolated struct MediaStorageURLs: Sendable {
    let video: URL
    let download: URL
    let proxy: URL
    let thumbnail: URL
}

/// `GET /video/:id/prepare` の応答．
nonisolated struct ProxyPrepareStatus: Codable, Sendable, Equatable {
    let state: String
    let progress: Double
    let message: String?
}

// MARK: - 動画・サムネイル（エンジンに依存しない部分）

nonisolated enum MediaAPI {
    /// `GET /video/:id` で配信するファイルを決める．
    /// 画質が 1080p / 540p ならプロキシ（無ければ元ファイルへ戻る），それ以外は元ファイル（外部パス → 内部 → ダウンロード）．
    static func resolveVideoURL(
        item: VideoItem,
        quality: String,
        storage: MediaStorageURLs,
        fileExists: (String) -> Bool
    ) -> URL? {
        // クライアントが小文字 UUID で送ってきても，Mac 側で作ったファイル名（大文字）と
        // 一致するよう，正規化した UUID 文字列を使う（大文字小文字を区別するボリューム対策）．
        let suffix: String?
        switch quality {
        case "1080p": suffix = "1080p"
        case "540p": suffix = "540p"
        default: suffix = nil
        }
        if let suffix {
            let proxyURL = storage.proxy.appendingPathComponent("\(item.id.uuidString)_\(suffix).mp4")
            if fileExists(proxyURL.path) { return proxyURL }
        }

        if let path = item.externalFilePath {
            let externalURL = URL(fileURLWithPath: path)
            if fileExists(externalURL.path) { return externalURL }
        }
        if !item.internalFilename.isEmpty {
            let hiddenURL = storage.video.appendingPathComponent(item.internalFilename)
            if fileExists(hiddenURL.path) { return hiddenURL }
            let downloadURL = storage.download.appendingPathComponent(item.internalFilename)
            if fileExists(downloadURL.path) { return downloadURL }
        }
        return nil
    }

    /// `GET /video/:id/subtitle` の応答。動画の隣にある字幕ファイル（`.srt` / `.vtt`）を WebVTT にして返す。
    ///
    /// - 元のファイルを動かさずに取り込んだ動画（`externalFilePath` あり）だけが対象。
    ///   ライブラリへコピーした動画は，元のフォルダが分からないので 404。
    /// - 候補は「動画と同じフォルダの中身」から `SubtitleLocator` が選ぶ（優先は言語なし → 日本語 → 英語 → その他）。
    ///   クライアントからは字幕のパスや名前を受け取らないので，別のファイルを読ませることはできない。
    /// - 読めない・大きすぎる・字幕が 1 件も無いときは 404。
    /// ディスクへ触れる部分は引数で受け取る（テストで差し替えるため）。
    static func subtitleResponse(
        item: VideoItem?,
        listDirectory: (URL) -> [String]?,
        readFile: (URL) -> Data?
    ) -> APIResponse {
        guard let item, item.mediaType == .video,
              let path = item.externalFilePath else { return .notFound }
        let videoURL = URL(fileURLWithPath: path)
        let directory = videoURL.deletingLastPathComponent()
        guard let names = listDirectory(directory) else { return .notFound }

        for name in SubtitleLocator.candidates(forVideoFileName: videoURL.lastPathComponent, in: names) {
            // 先頭が読めなければ，次の候補へ（壊れた字幕のせいで，使える字幕まで返せなくならないように）。
            guard let data = readFile(directory.appendingPathComponent(name)),
                  let text = SubtitleParser.decode(data) else { continue }
            let cues = SubtitleParser.parse(text)
            if !cues.isEmpty { return .webVTT(SubtitleParser.webVTT(from: cues)) }
        }
        return .notFound
    }

    /// 字幕ファイルを読む（実ファイル用）。大きすぎるものは読まずに nil。
    static func readSubtitleFile(at url: URL) -> Data? {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        if let size, size > SubtitleParser.maxByteCount { return nil }
        return try? Data(contentsOf: url, options: .mappedIfSafe)
    }

    /// サムネイルのキャッシュファイル名．
    static func thumbnailFileName(videoID: UUID, time: Double?, isOriginal: Bool, maxPixelSize: Int?) -> String {
        let id = videoID.uuidString
        if let time { return "\(id)_t\(ThumbnailRequest.milliseconds(of: time)).jpg" }
        if isOriginal, let maxPixelSize { return "\(id)_fit\(maxPixelSize).jpg" }
        return isOriginal ? "\(id)_original.jpg" : "\(id).jpg"
    }

    /// `max=` の値（オリジナル指定のときだけ有効）．400〜3000 に収める．
    static func thumbnailMaxPixelSize(isOriginal: Bool, query: String?) -> Int? {
        guard isOriginal, let query, let requested = Int(query) else { return nil }
        return min(max(requested, 400), 3000)
    }

    /// サムネイルの時刻指定の扱い．
    enum ThumbnailTime: Equatable {
        case invalid
        case none
        case seconds(Double)
    }

    /// `time=` の検証．写真に時刻は無意味なので，通常のサムネイルとして扱う（ファイルを増やさない）．
    static func thumbnailTime(_ raw: String?, item: VideoItem?) -> ThumbnailTime {
        guard let raw else { return .none }
        switch ThumbnailRequest.parseTime(raw, duration: item?.duration ?? 0) {
        case .invalid: return .invalid
        case .none: return .none
        case .seconds(let seconds): return item?.mediaType == .photo ? .none : .seconds(seconds)
        }
    }
}

// MARK: - 削除系（検証だけ．反映はエンジン側）

extension LibraryAPI {
    /// `DELETE /albums/:id`．
    static func prepareDeleteAlbum(albumIDString: String?, snapshot: LibrarySnapshotData) -> APIStep<UUID> {
        guard let albumIDString, let id = UUID(uuidString: albumIDString) else {
            return .respond(.badRequest("Invalid ID"))
        }
        guard let album = snapshot.albums.first(where: { $0.id == id }) else { return .respond(.notFound) }
        guard !isSystemAlbumName(album.name) else {
            return .respond(.badRequest("System albums cannot be deleted"))
        }
        return .run(id)
    }

    /// アルバムを消すときの中身の扱い．
    enum ContentDisposal: Sendable {
        case keep, trash, delete, systemTrash
    }

    struct DeleteAlbums: Sendable {
        let albumIDs: [UUID]
        let disposal: ContentDisposal
    }

    /// `POST /albums/delete`．
    static func prepareDeleteAlbums(body: Data) -> APIStep<DeleteAlbums> {
        struct Request: Codable { let albumIds: [String]; let contentDisposal: String }
        guard let request = try? JSONDecoder().decode(Request.self, from: body) else {
            return .respond(.badRequest("Invalid request body"))
        }
        let albumIDs = request.albumIds.compactMap(UUID.init(uuidString:))
        guard !albumIDs.isEmpty else { return .respond(.badRequest("No valid album IDs")) }
        let disposal: ContentDisposal
        switch request.contentDisposal {
        case "keep": disposal = .keep
        case "appTrash": disposal = .trash
        case "complete": disposal = .delete
        case "systemTrash": disposal = .systemTrash
        default: return .respond(.badRequest("Invalid content disposal"))
        }
        return .run(DeleteAlbums(albumIDs: albumIDs, disposal: disposal))
    }

    /// `POST /albums/delete` の応答．
    struct DeleteAlbumsResponse: Codable {
        let deletedAlbumIDs: [UUID]
        let systemTrashResult: SystemTrashResult?
    }

    /// 指定アルバムに入っている動画の ID（重複なし）．macOS のゴミ箱へ送る対象を決める．
    static func mediaIDs(inAlbums albumIDs: [UUID], snapshot: LibrarySnapshotData) -> [UUID] {
        let targetIDs = Set(albumIDs)
        return Array(Set(snapshot.albums.filter { targetIDs.contains($0.id) }.flatMap(\.videoIDs)))
    }

    struct RemoveFromAlbum: Sendable {
        let videoIDs: [UUID]
        let albumID: UUID
    }

    /// `POST /deleteVideos`（アルバムから外す）．
    static func prepareRemoveFromAlbum(body: Data) -> APIStep<RemoveFromAlbum> {
        struct Request: Codable { let videoIds: [String]; let albumId: String }
        guard let request = try? JSONDecoder().decode(Request.self, from: body) else {
            return .respond(.badRequest("Invalid request body"))
        }
        guard let albumID = UUID(uuidString: request.albumId) else { return .respond(.badRequest("Invalid Album ID")) }
        return .run(RemoveFromAlbum(videoIDs: request.videoIds.compactMap { UUID(uuidString: $0) }, albumID: albumID))
    }

    /// `POST /deleteVideosCompletely`．
    static func prepareDeleteVideosCompletely(body: Data) -> APIStep<[UUID]> {
        struct Request: Codable { let videoIds: [String] }
        guard let request = try? JSONDecoder().decode(Request.self, from: body) else {
            return .respond(.badRequest("Invalid request body"))
        }
        return .run(request.videoIds.compactMap { UUID(uuidString: $0) })
    }

    /// `POST /moveVideosToSystemTrash`．
    static func prepareMoveToSystemTrash(body: Data) -> APIStep<[UUID]> {
        struct Request: Codable { let videoIds: [String] }
        guard let request = try? JSONDecoder().decode(Request.self, from: body) else {
            return .respond(.badRequest("Invalid request body"))
        }
        let ids = request.videoIds.compactMap(UUID.init(uuidString:))
        guard !ids.isEmpty else { return .respond(.badRequest("No valid video IDs")) }
        return .run(ids)
    }
}
