import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation

/// 動画サムネイル抽出の用途に応じたシーク許容範囲・デコードサイズの上限方針。
///
/// 4K HEVC 動画に対して `requestedTimeTolerance = .zero` を固定すると、目的フレームに
/// 到達するまで GOP 先頭から多段デコードが走り遅延・メモリ消費が増大する。
/// 一覧サムネイルや時刻プレビューでは直近キーフレームへのスナップと出力サイズに見合った
/// `maximumSize` を許可することで、視覚品質を保ったままデコード負荷を大幅に下げる。
nonisolated enum VideoThumbnailPurpose: Equatable, Sendable {
    /// 一覧グリッド・サーバー既定サムネイルなど（キーフレームスナップ優先）。
    case listThumbnail
    /// 明示的な時刻指定プレビュー（`?t=...`・カスタム秒数・再生プレビュー等）。
    case timedPreview
    /// 厳密なフレーム一致が必要な用途。
    case exactFrame
}

nonisolated enum VideoThumbnailExtractionPolicy {
    static let listThumbnailToleranceSeconds: TimeInterval = 2.0
    static let timedPreviewToleranceSeconds: TimeInterval = 0.5
    /// 短い動画で許容幅が尺の大部分を占めて先頭フレームに潰れないよう、尺に対する上限比率を設ける。
    static let maxDurationToleranceFraction: Double = 0.25

    struct Tolerances: Equatable, Sendable {
        let before: CMTime
        let after: CMTime
    }

    static func tolerances(
        for purpose: VideoThumbnailPurpose,
        duration: TimeInterval
    ) -> Tolerances {
        let baseSeconds: TimeInterval
        switch purpose {
        case .listThumbnail:
            baseSeconds = listThumbnailToleranceSeconds
        case .timedPreview:
            baseSeconds = timedPreviewToleranceSeconds
        case .exactFrame:
            return Tolerances(before: .zero, after: .zero)
        }

        let effectiveSeconds: TimeInterval
        if duration.isFinite, duration > 0 {
            effectiveSeconds = min(baseSeconds, duration * maxDurationToleranceFraction)
        } else {
            effectiveSeconds = baseSeconds
        }

        let cmTolerance = CMTime(seconds: effectiveSeconds, preferredTimescale: 600)
        return Tolerances(before: cmTolerance, after: cmTolerance)
    }

    /// 4K HEVC をフル解像度デコードしてから縮小する無駄を省くため、用途に応じた `maximumSize` を算出する。
    /// 正方形クロップ（`isOriginal == false`）では 16:9 等の横長・縦長素材でも短辺が目標サイズを下回らないよう 2 倍の上限を確保する。
    static func maximumSize(
        for targetSize: CGSize,
        isOriginal: Bool
    ) -> CGSize {
        guard targetSize.width > 0, targetSize.height > 0 else { return .zero }
        if isOriginal {
            return targetSize
        }
        let side = max(targetSize.width, targetSize.height)
        return CGSize(width: side * 2, height: side * 2)
    }

    static func configure(
        _ generator: AVAssetImageGenerator,
        purpose: VideoThumbnailPurpose,
        duration: TimeInterval,
        targetSize: CGSize? = nil,
        isOriginal: Bool = true
    ) {
        generator.appliesPreferredTrackTransform = true
        let tol = tolerances(for: purpose, duration: duration)
        generator.requestedTimeToleranceBefore = tol.before
        generator.requestedTimeToleranceAfter = tol.after
        if let targetSize {
            let maxSize = maximumSize(for: targetSize, isOriginal: isOriginal)
            if maxSize.width > 0, maxSize.height > 0 {
                generator.maximumSize = maxSize
            }
        }
    }
}
