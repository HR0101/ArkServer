import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - スマホの全画面スクラブ用フィルムストリップ（#146）

/// `GET /video/:id/scrubber` の応答．スマホはこれを読んで，シート画像を取りに行き，コマを切り出す．
nonisolated struct ScrubberManifestResponse: Codable, Equatable, Sendable {
    nonisolated struct Sheet: Codable, Equatable, Sendable {
        let index: Int
        /// シート画像のパス（`/video/<id>/scrubber/<index>`）．
        let url: String
        let etag: String
        /// シートの最初のコマの時刻．
        let startSeconds: Double
        /// シートの最後のコマの時刻．
        let endSeconds: Double
        /// シートに入っているコマの数（最後のシートは少ないことがある）．
        let tileCount: Int
    }

    let videoID: String
    let duration: Double
    let intervalSeconds: Double
    let columns: Int
    let rows: Int
    let tileWidth: Int
    let tileHeight: Int
    let tilesPerSheet: Int
    let tileCount: Int
    let sheetCount: Int
    let sheets: [Sheet]
}

/// フィルムストリップの目録とシート画像の組み立て．HTTP エンジンに依存しない部分．
nonisolated enum ScrubberSpriteAPI {
    /// シート画像のキャッシュ置き場（サムネイル置き場の下）．
    static let cacheDirectoryName = "scrubber"

    /// 元ファイルの大きさと更新日時を版にする．差し替えたら ETag が変わる．
    static func contentVersion(of fileURL: URL, fileManager: FileManager = .default) -> String {
        guard let attributes = try? fileManager.attributesOfItem(atPath: fileURL.path) else { return "" }
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(size)-\(Int64(modified))"
    }

    static func manifest(for item: VideoItem, fileURL: URL) -> TactileScrubberSpriteManifest {
        TactileScrubberSpriteManifest.forVideo(
            id: item.id,
            durationSeconds: item.duration,
            contentVersion: contentVersion(of: fileURL)
        )
    }

    static func response(for manifest: TactileScrubberSpriteManifest) -> ScrubberManifestResponse {
        let id = manifest.videoID.uuidString
        let sheets = (0..<manifest.sheetCount).map { index -> ScrubberManifestResponse.Sheet in
            let times = manifest.tileTimes(forSheetIndex: index)
            return ScrubberManifestResponse.Sheet(
                index: index,
                url: "/video/\(id)/scrubber/\(index)",
                etag: manifest.eTag(forSheetIndex: index),
                startSeconds: times.first ?? 0,
                endSeconds: times.last ?? 0,
                tileCount: times.count
            )
        }
        return ScrubberManifestResponse(
            videoID: id,
            duration: manifest.durationSeconds,
            intervalSeconds: manifest.spec.intervalSeconds,
            columns: manifest.spec.columns,
            rows: manifest.spec.rows,
            tileWidth: manifest.spec.tileWidth,
            tileHeight: manifest.spec.tileHeight,
            tilesPerSheet: manifest.spec.tilesPerSheet,
            tileCount: manifest.tileCount,
            sheetCount: manifest.sheetCount,
            sheets: sheets
        )
    }

    /// `:sheet` を番号として読む．数字以外・範囲外は nil．
    static func sheetIndex(_ raw: String?, manifest: TactileScrubberSpriteManifest) -> Int? {
        guard let raw, let index = Int(raw), index >= 0, index < manifest.sheetCount else { return nil }
        return index
    }

    /// `If-None-Match` に同じ ETag（または `*`）が含まれていれば，画像を送らずに 304 でよい．
    static func isNotModified(ifNoneMatch: String?, eTag: String) -> Bool {
        guard let ifNoneMatch else { return false }
        let candidates = ifNoneMatch.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "W/", with: "")
        }
        return candidates.contains("*") || candidates.contains(eTag)
    }

    /// キャッシュのファイル名．ETag（版を含む）を入れるので，元ファイルを差し替えると別のファイルになる．
    static func cacheFileName(manifest: TactileScrubberSpriteManifest, sheetIndex: Int) -> String {
        let tag = manifest.eTag(forSheetIndex: sheetIndex).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        return "\(manifest.videoID.uuidString)_\(sheetIndex)_\(tag).jpg"
    }
}

// MARK: - シート画像を作る

/// 目録に従って，動画からコマを切り出し 1 枚の JPEG（格子状のスプライトシート）にまとめる．
nonisolated enum ScrubberSpriteRenderer {
    private static let jpegQuality = 0.7

    /// 同じシートの同時要求を 1 つにまとめ，サムネイルと同じ同時デコード数の制限を通して作る．
    static func coordinatedRender(fileURL: URL, manifest: TactileScrubberSpriteManifest, sheetIndex: Int) async -> Data? {
        let key = "scrubber|\(fileURL.standardizedFileURL.path)|\(manifest.eTag(forSheetIndex: sheetIndex))"
        return await ServerThumbnailGenerationCoordinator.shared.data(for: key) {
            await render(fileURL: fileURL, manifest: manifest, sheetIndex: sheetIndex)
        }
    }

    static func render(fileURL: URL, manifest: TactileScrubberSpriteManifest, sheetIndex: Int) async -> Data? {
        let times = manifest.tileTimes(forSheetIndex: sheetIndex)
        guard !times.isEmpty else { return nil }
        let spec = manifest.spec

        let asset = AVURLAsset(url: fileURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        // Retina のスマホで粗く見えないよう，コマの 2 倍まで読んでから縮める．
        generator.maximumSize = CGSize(width: spec.tileWidth * 2, height: spec.tileHeight * 2)
        // コマ間隔の半分までのずれは許し，キーフレームから速く取り出す．
        let tolerance = CMTime(seconds: max(spec.intervalSeconds / 2, 0.5), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        guard let context = CGContext(
            data: nil,
            width: spec.sheetWidth,
            height: spec.sheetHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: spec.sheetWidth, height: spec.sheetHeight))
        context.interpolationQuality = .medium

        // 要求した時刻からコマの位置を引く（結果は順不同で届くことがある）．
        var slotByTime: [CMTime: Int] = [:]
        let requested = times.enumerated().map { offset, seconds -> CMTime in
            let time = CMTime(seconds: seconds, preferredTimescale: 600)
            slotByTime[time] = offset
            return time
        }

        var drawn = 0
        for await result in generator.images(for: requested) {
            guard let image = try? result.image,
                  let offset = slotByTime[result.requestedTime] else { continue }
            // 目録の `tileCoordinate` と同じ並び（左上から行ごと）．
            let column = offset % max(1, spec.columns)
            let row = offset / max(1, spec.columns)
            // 切り出し位置は画像座標（y 下向き）．CGContext は y 上向きなので反転して描く．
            let slot = CGRect(
                x: column * spec.tileWidth,
                y: spec.sheetHeight - (row + 1) * spec.tileHeight,
                width: spec.tileWidth,
                height: spec.tileHeight
            )
            context.draw(image, in: aspectFit(CGSize(width: image.width, height: image.height), in: slot))
            drawn += 1
        }
        guard drawn > 0, let sheet = context.makeImage() else { return nil }
        return jpegData(sheet)
    }

    /// 縦横比を保ってコマ枠に収める（余白は黒のまま）．
    static func aspectFit(_ size: CGSize, in rect: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return rect }
        let scale = min(rect.width / size.width, rect.height / size.height)
        let width = size.width * scale
        let height = size.height * scale
        return CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
    }

    private static func jpegData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
