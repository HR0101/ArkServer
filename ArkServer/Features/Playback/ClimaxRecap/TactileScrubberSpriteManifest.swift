// ArkServer/Features/Playback/ClimaxRecap/TactileScrubberSpriteManifest.swift

import CoreGraphics
import CryptoKit
import Foundation

/// スプライトシート 1 枚あたりのグリッド仕様 (#146)。
nonisolated struct SpriteSheetSpec: Equatable, Sendable {
    let columns: Int
    let rows: Int
    let tileWidth: Int
    let tileHeight: Int
    let intervalSeconds: Double

    var tilesPerSheet: Int { max(1, columns * rows) }
    var sheetWidth: Int { max(1, columns) * tileWidth }
    var sheetHeight: Int { max(1, rows) * tileHeight }
}

/// 特定タイムスタンプに対応するスプライトシート番号と切り出し座標。
nonisolated struct SpriteTileCoordinate: Equatable, Sendable {
    let sheetIndex: Int
    let column: Int
    let row: Int
    /// シート画像の左上を原点にした切り出し位置（画像座標．y は下向き）。
    let cropRect: CGRect
    let alignedSeconds: Double
}

/// スマホの全画面スクラブ（フィルムストリップ）に配るスプライトシートの目録 (#146)。
///
/// `GET /video/:id/scrubber` が JSON にして返し，`GET /video/:id/scrubber/:sheet` が
/// 同じ目録に従ってシート画像を作る。どちらも同じ値から計算するので，コマの位置がずれない。
nonisolated struct TactileScrubberSpriteManifest: Equatable, Sendable {
    /// 長い動画でもシートが増えすぎないよう，1 本あたりのコマ数をこの数までに抑える（間隔を広げる）。
    static let maximumTileCount = 640
    static let defaultSpec = SpriteSheetSpec(
        columns: 8,
        rows: 4,
        tileWidth: 160,
        tileHeight: 90,
        intervalSeconds: 2.0
    )

    let videoID: UUID
    let durationSeconds: Double
    let spec: SpriteSheetSpec
    /// 元ファイルの版（更新日時・大きさなど）。差し替えたら ETag が変わり，古いシートを使い回さない。
    let contentVersion: String

    init(
        videoID: UUID,
        durationSeconds: Double,
        spec: SpriteSheetSpec = TactileScrubberSpriteManifest.defaultSpec,
        contentVersion: String = ""
    ) {
        self.videoID = videoID
        self.durationSeconds = durationSeconds.isFinite ? max(durationSeconds, 0) : 0
        self.spec = spec
        self.contentVersion = contentVersion
    }

    /// 動画の長さに合わせて間隔を決めた目録。短い動画は 2 秒ごと，長い動画はコマ数が上限に収まる間隔にする。
    static func forVideo(id: UUID, durationSeconds: Double, contentVersion: String) -> TactileScrubberSpriteManifest {
        let base = defaultSpec
        let duration = durationSeconds.isFinite ? max(durationSeconds, 0) : 0
        let interval = max(base.intervalSeconds, (duration / Double(maximumTileCount)).rounded(.up))
        let spec = SpriteSheetSpec(
            columns: base.columns,
            rows: base.rows,
            tileWidth: base.tileWidth,
            tileHeight: base.tileHeight,
            intervalSeconds: interval
        )
        return TactileScrubberSpriteManifest(
            videoID: id,
            durationSeconds: duration,
            spec: spec,
            contentVersion: contentVersion
        )
    }

    private var interval: Double { max(spec.intervalSeconds, 0.25) }

    /// 全コマ数（先頭 0 秒のコマを含む）。長さ 0 でも 1 コマは作る。
    var tileCount: Int {
        max(1, Int((durationSeconds / interval).rounded(.down)) + 1)
    }

    var sheetCount: Int {
        (tileCount + spec.tilesPerSheet - 1) / spec.tilesPerSheet
    }

    /// シートに入るコマの時刻（動画の長さを超えるコマは含めない）。範囲外のシートは空。
    func tileTimes(forSheetIndex sheetIndex: Int) -> [Double] {
        guard sheetIndex >= 0, sheetIndex < sheetCount else { return [] }
        let first = sheetIndex * spec.tilesPerSheet
        let last = min(first + spec.tilesPerSheet, tileCount)
        return (first..<last).map { min(Double($0) * interval, durationSeconds) }
    }

    func eTag(forSheetIndex sheetIndex: Int) -> String {
        let seed = "\(videoID.uuidString)-\(contentVersion)-\(sheetIndex)-\(spec.columns)x\(spec.rows)-\(spec.tileWidth)x\(spec.tileHeight)-\(spec.intervalSeconds)"
        let digest = SHA256.hash(data: Data(seed.utf8))
        let hex = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return "\"sprite-\(hex)\""
    }

    func tileCoordinate(forSeconds seconds: Double) -> SpriteTileCoordinate {
        let clamped = min(max(seconds.isFinite ? seconds : 0, 0), durationSeconds)
        let flatIndex = min(max(0, Int((clamped / interval).rounded(.down))), tileCount - 1)
        let perSheet = spec.tilesPerSheet
        let sheetIndex = flatIndex / perSheet
        let indexInSheet = flatIndex % perSheet
        let cols = max(1, spec.columns)
        let row = indexInSheet / cols
        let col = indexInSheet % cols
        let cropRect = CGRect(
            x: col * spec.tileWidth,
            y: row * spec.tileHeight,
            width: spec.tileWidth,
            height: spec.tileHeight
        )
        return SpriteTileCoordinate(
            sheetIndex: sheetIndex,
            column: col,
            row: row,
            cropRect: cropRect,
            alignedSeconds: min(Double(flatIndex) * interval, durationSeconds)
        )
    }
}
