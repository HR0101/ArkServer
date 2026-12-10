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
}

/// 特定タイムスタンプに対応するスプライトシート番号と切り出し座標。
nonisolated struct SpriteTileCoordinate: Equatable, Sendable {
    let sheetIndex: Int
    let column: Int
    let row: Int
    let cropRect: CGRect
    let alignedSeconds: Double
}

/// Tactile Scrubber のフィルムストリップ配信・ピンチ拡大ウィンドウ・pointerup 確定を管理する純粋モデル (#146)。
nonisolated struct TactileScrubberSpriteManifest: Equatable, Sendable {
    let videoID: UUID
    let durationSeconds: Double
    let spec: SpriteSheetSpec
    let waveformBins: [Double]

    init(
        videoID: UUID,
        durationSeconds: Double,
        spec: SpriteSheetSpec = SpriteSheetSpec(
            columns: 8,
            rows: 4,
            tileWidth: 160,
            tileHeight: 90,
            intervalSeconds: 2.0
        ),
        waveformBins: [Double] = []
    ) {
        self.videoID = videoID
        self.durationSeconds = max(durationSeconds, 0)
        self.spec = spec
        self.waveformBins = waveformBins.map { min(max($0, 0), 1) }
    }

    func eTag(forSheetIndex sheetIndex: Int) -> String {
        let seed = "\(videoID.uuidString)-\(sheetIndex)-\(spec.columns)x\(spec.rows)-\(spec.tileWidth)x\(spec.tileHeight)-\(spec.intervalSeconds)"
        let digest = SHA256.hash(data: Data(seed.utf8))
        let hex = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return "\"sprite-\(hex)\""
    }

    func tileCoordinate(forSeconds seconds: Double) -> SpriteTileCoordinate {
        let clamped = min(max(seconds.isFinite ? seconds : 0, 0), durationSeconds)
        let interval = max(spec.intervalSeconds, 0.25)
        let flatIndex = max(0, Int((clamped / interval).rounded(.down)))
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

    /// ピンチズーム倍率と注目時刻から表示時間軸ウィンドウ `[start, end]` を計算する。
    func zoomedTimeWindow(focusSeconds: Double, zoomScale: Double) -> ClosedRange<Double> {
        let scale = min(max(zoomScale, 1.0), 20.0)
        let windowSpan = durationSeconds / scale
        let clampedFocus = min(max(focusSeconds, 0), durationSeconds)
        var start = clampedFocus - windowSpan * 0.5
        var end = clampedFocus + windowSpan * 0.5
        if start < 0 {
            end = min(durationSeconds, end - start)
            start = 0
        }
        if end > durationSeconds {
            start = max(0, start - (end - durationSeconds))
            end = durationSeconds
        }
        return start...end
    }
}

/// スマホ操作中 (`pointermove`) の本体シークを抑制し、`pointerup` のみ確定シークを発行するリデューサ (#146)。
nonisolated struct TactileScrubGestureReducer: Equatable, Sendable {
    private(set) var isDragging = false
    private(set) var previewSeconds: Double = 0

    mutating func pointerDown(at seconds: Double) {
        isDragging = true
        previewSeconds = max(0, seconds)
    }

    /// ドラッグ中はプレビュー位置だけ更新し、Mac 側への実シーク (`nil`) を抑止する。
    mutating func pointerMove(to seconds: Double) -> Double? {
        previewSeconds = max(0, seconds)
        return nil
    }

    /// 指を離した瞬間に確定シーク時刻を返す。
    mutating func pointerUp(at seconds: Double) -> Double? {
        guard isDragging else { return nil }
        isDragging = false
        previewSeconds = max(0, seconds)
        return previewSeconds
    }
}
