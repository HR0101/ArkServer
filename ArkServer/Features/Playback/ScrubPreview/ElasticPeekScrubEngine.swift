// ArkServer/Features/Playback/ScrubPreview/ElasticPeekScrubEngine.swift

import AVFoundation
import CoreGraphics
import Foundation

/// 扇状ピークフィルムストリップ上の 1 フレーム仕様。
nonisolated struct PeekStripFrame: Equatable, Identifiable, Sendable {
    let id: Int
    let seconds: Double
    let fanAngleDegrees: Double
    let horizontalOffsetRatio: Double
    let generation: UInt64
}

/// ピークスクラブ操作の終了結果。
nonisolated enum ElasticPeekCompletion: Equatable, Sendable {
    /// クリック／Space 確定時の移動先（秒）。
    case committed(targetSeconds: Double)
    /// キー解放時のスナップバック先（アンカー位置に戻す秒）。
    case snappedBack(anchorSeconds: Double)
}

/// トラックパッド横ドラッグのピーク動作・生成世代管理・スナップバック状態を扱う純粋ステートマシン (#139)。
///
/// ドラッグ中は本体の `AVPlayer.seek` を発火せずサムネイル要求世代の更新のみを行い、
/// 確定またはスナップバック時にのみ単発のシーク先 (`ElasticPeekCompletion`) を返す。
nonisolated struct ElasticPeekScrubEngine: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case idle
        case peeking(anchorSeconds: Double, previewSeconds: Double, speedMultiplier: Double)
    }

    private(set) var phase: Phase = .idle
    private(set) var currentGeneration: UInt64 = 0
    private(set) var lastCrossedChapterSeconds: Double?

    let durationSeconds: Double
    let chapterSeconds: [Double]
    let minSpeed: Double
    let maxSpeed: Double

    init(
        durationSeconds: Double,
        chapterSeconds: [Double] = [],
        minSpeed: Double = 0.25,
        maxSpeed: Double = 16.0
    ) {
        self.durationSeconds = max(durationSeconds, 0)
        self.chapterSeconds = chapterSeconds
            .filter { $0.isFinite && $0 >= 0 }
            .sorted()
        self.minSpeed = max(minSpeed, 0.05)
        self.maxSpeed = max(maxSpeed, self.minSpeed)
    }

    /// ピーク操作開始：現在の再生位置をアンカーとして記録し、要求世代を進める。
    mutating func beginPeek(at anchorSeconds: Double) {
        let clampedAnchor = clampTime(anchorSeconds)
        currentGeneration &+= 1
        lastCrossedChapterSeconds = nearestChapterBeforeOrAt(clampedAnchor)
        phase = .peeking(
            anchorSeconds: clampedAnchor,
            previewSeconds: clampedAnchor,
            speedMultiplier: minSpeed
        )
    }

    /// ドラッグ距離 `dragDeltaX` (pt) から 0.25x〜16x の無段階速度倍率とプレビュー時刻を更新する。
    /// チャプター境界を通過した場合は触覚通知フラグ (`crossedChapterSeconds`) を返す。
    @discardableResult
    mutating func updateDrag(
        dragDeltaX: Double,
        trackWidth: Double = 420.0
    ) -> (previewSeconds: Double, speedMultiplier: Double, crossedChapterSeconds: Double?) {
        guard case .peeking(let anchorSeconds, let previousPreview, _) = phase else {
            return (0, minSpeed, nil)
        }

        let safeTrack = max(trackWidth, 40.0)
        let normalizedDistance = min(abs(dragDeltaX) / safeTrack, 1.0)
        // 二次曲線イージングにより中心付近では 0.25x の微調整、端へ引くほど最大 16x まで無段階加速。
        let speedMultiplier = minSpeed + (maxSpeed - minSpeed) * (normalizedDistance * normalizedDistance)
        let baseWindow = min(max(durationSeconds * 0.05, 8.0), 45.0)
        let offsetSeconds = (dragDeltaX / safeTrack) * baseWindow * speedMultiplier
        let nextPreview = clampTime(anchorSeconds + offsetSeconds)

        currentGeneration &+= 1
        phase = .peeking(
            anchorSeconds: anchorSeconds,
            previewSeconds: nextPreview,
            speedMultiplier: speedMultiplier
        )

        let crossed = detectCrossedChapter(from: previousPreview, to: nextPreview)
        return (nextPreview, speedMultiplier, crossed)
    }

    /// 扇状フィルムストリップ表示用のフレーム配置を計算する。
    func plannedStripFrames(frameCount: Int = 5) -> [PeekStripFrame] {
        guard case .peeking(_, let previewSeconds, let speedMultiplier) = phase else {
            return []
        }
        let count = max(3, frameCount)
        let half = count / 2
        let spacingSeconds = max(0.5, speedMultiplier * 0.6)
        let maxFanAngle = 14.0

        return (0..<count).map { index in
            let offsetIndex = index - half
            let ratio = half > 0 ? Double(offsetIndex) / Double(half) : 0
            let time = clampTime(previewSeconds + Double(offsetIndex) * spacingSeconds)
            return PeekStripFrame(
                id: index,
                seconds: time,
                fanAngleDegrees: ratio * maxFanAngle,
                horizontalOffsetRatio: ratio,
                generation: currentGeneration
            )
        }
    }

    /// クリック / Space で現在プレビュー中の位置をシーク先として確定する。
    mutating func commit() -> ElasticPeekCompletion? {
        guard case .peeking(_, let previewSeconds, _) = phase else { return nil }
        currentGeneration &+= 1
        phase = .idle
        lastCrossedChapterSeconds = nil
        return .committed(targetSeconds: previewSeconds)
    }

    /// キー解放で元のアンカー再生位置へ弾力的にスナップバックする。
    mutating func snapBack() -> ElasticPeekCompletion? {
        guard case .peeking(let anchorSeconds, _, _) = phase else { return nil }
        currentGeneration &+= 1
        phase = .idle
        lastCrossedChapterSeconds = nil
        return .snappedBack(anchorSeconds: anchorSeconds)
    }

    private func clampTime(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), durationSeconds)
    }

    private func nearestChapterBeforeOrAt(_ seconds: Double) -> Double? {
        chapterSeconds.last(where: { $0 <= seconds + 0.05 })
    }

    /// 前回のプレビュー位置から今回の位置までの間にあるチャプターを探す。
    /// 素早く引くと 1 回で数秒以上進むので，近さだけで判定すると境界を飛び越えて鳴らないことがある。
    private mutating func detectCrossedChapter(from previous: Double, to next: Double) -> Double? {
        let lower = min(previous, next)
        let upper = max(previous, next)
        let passed = chapterSeconds.filter { $0 >= lower - 0.05 && $0 <= upper + 0.05 }
        // 前に鳴らした境界から十分離れたら，次にまた通ったときは鳴らす。
        if let last = lastCrossedChapterSeconds, !passed.contains(last), abs(next - last) > 0.75 {
            lastCrossedChapterSeconds = nil
        }
        // 同じ境界の上で行き来しているあいだは繰り返し鳴らさない。
        guard let candidate = passed
            .filter({ $0 != lastCrossedChapterSeconds })
            .min(by: { abs($0 - next) < abs($1 - next) }) else {
            return nil
        }
        lastCrossedChapterSeconds = candidate
        return candidate
    }
}

/// 世代番号管理付きサムネイルリクエストコーディネータ。古いデコード要求を `cancelAllCGImageGeneration()` で破棄する。
@MainActor
final class GenerationStampedPeekThumbnailCoordinator {
    private var generator: AVAssetImageGenerator?
    private(set) var activeGeneration: UInt64 = 0

    func configure(asset: AVAsset?) {
        generator?.cancelAllCGImageGeneration()
        guard let asset else {
            generator = nil
            return
        }
        let imageGenerator = AVAssetImageGenerator(asset: asset)
        imageGenerator.appliesPreferredTrackTransform = true
        imageGenerator.maximumSize = CGSize(width: 240, height: 135)
        imageGenerator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        imageGenerator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        self.generator = imageGenerator
    }

    func requestFrames(
        _ frames: [PeekStripFrame],
        onImage: @escaping @MainActor (Int, UInt64, CGImage) -> Void
    ) {
        guard !frames.isEmpty else { return }
        // 要求ごとに自前の世代を進め，前の要求のデコードは捨てる。
        // フレームの `generation` はピーク操作ごとに 0 から数え直すので，それを世代に使うと前の操作の結果と見分けられない。
        generator?.cancelAllCGImageGeneration()
        activeGeneration &+= 1
        let latestGeneration = activeGeneration
        guard let generator else { return }
        let times = frames.map { NSValue(time: CMTime(seconds: $0.seconds, preferredTimescale: 600)) }
        var indexByRequestedMs: [Int64: Int] = [:]
        for frame in frames {
            indexByRequestedMs[Int64((frame.seconds * 1000.0).rounded())] = frame.id
        }
        generator.generateCGImagesAsynchronously(forTimes: times) { requestedTime, cgImage, _, result, _ in
            guard result == .succeeded, let cgImage else { return }
            let ms = Int64((CMTimeGetSeconds(requestedTime) * 1000.0).rounded())
            let frameID = indexByRequestedMs[ms] ?? 0
            Task { @MainActor in
                guard self.activeGeneration == latestGeneration else { return }
                onImage(frameID, latestGeneration, cgImage)
            }
        }
    }

    func cancelAll() {
        activeGeneration &+= 1
        generator?.cancelAllCGImageGeneration()
    }
}
