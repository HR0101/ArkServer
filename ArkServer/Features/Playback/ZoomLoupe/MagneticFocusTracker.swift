// ArkServer/Features/Playback/ZoomLoupe/MagneticFocusTracker.swift

import CoreGraphics
import CoreVideo
import Foundation
import QuartzCore
import Vision

/// Vision (`VNTrackObjectRequest`) を用いて MarqueeZoom 領域を 15〜20fps で追尾し、
/// EMA スムージングおよび低信頼度時の静止フォールバックを行う仮想カメラエンジン (#141)。
///
/// Vision の推論はメインスレッドで回すと再生画面がもたつくので、`MagneticFocusSession` が
/// 専用の直列キューからだけ呼ぶ。そのためメインアクターに縛らない（同時に複数のスレッドからは触らない）。
nonisolated final class MagneticFocusTracker: @unchecked Sendable {
    struct TrackedCameraOutput: Equatable, Sendable {
        let normalizedRect: CGRect
        let scale: CGFloat
        let translation: CGSize
        let isTrackingActive: Bool
        let confidence: Float
    }

    /// 推論結果の指数移動平均係数（小さいほど滑らか、大きいほど機敏）。
    let smoothingAlpha: CGFloat
    /// この信頼度未満または急激なジャンプ発生時は静止矩形へフォールバック。
    let minimumConfidence: Float
    let inferenceIntervalSeconds: TimeInterval

    private(set) var targetRect: CGRect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
    private(set) var smoothedRect: CGRect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
    private(set) var isTrackingActive = false

    private let sequenceHandler = VNSequenceRequestHandler()
    private var trackingRequest: VNTrackObjectRequest?
    private var lastInferenceTime: TimeInterval = -.infinity

    init(
        smoothingAlpha: CGFloat = 0.28,
        minimumConfidence: Float = 0.45,
        inferenceIntervalSeconds: TimeInterval = 1.0 / 18.0
    ) {
        self.smoothingAlpha = min(max(smoothingAlpha, 0.05), 1.0)
        self.minimumConfidence = minimumConfidence
        self.inferenceIntervalSeconds = max(inferenceIntervalSeconds, 0.01)
    }

    /// MarqueeZoom で選択した正規化矩形 (`[0, 1]` 座標) を追尾開始。
    func startTracking(normalizedRect: CGRect) {
        let clamped = Self.clampNormalizedRect(normalizedRect)
        targetRect = clamped
        smoothedRect = clamped
        let observation = VNDetectedObjectObservation(boundingBox: clamped)
        let request = VNTrackObjectRequest(detectedObjectObservation: observation)
        request.trackingLevel = .accurate
        trackingRequest = request
        lastInferenceTime = -.infinity
        isTrackingActive = true
    }

    /// 追尾を停止して全体表示用へ戻す。
    func stopTracking() {
        trackingRequest = nil
        isTrackingActive = false
        lastInferenceTime = -.infinity
    }

    /// `CVPixelBuffer` から追尾矩形を更新（推論間隔未満の呼び出しは間引く）。
    /// `orientation` は動画トラックの向き（縦撮りの動画などは画素の並びと表示の向きが違う）。
    /// 矩形はその向きを直した後の画像に対する正規化座標（左下原点）でやり取りする。
    func processPixelBuffer(
        _ pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation = .up,
        timestampSeconds: TimeInterval,
        containerSize: CGSize
    ) -> TrackedCameraOutput {
        guard isTrackingActive, let trackingRequest else {
            return Self.cameraOutput(for: smoothedRect, containerSize: containerSize, active: false, confidence: 0)
        }

        let elapsed = timestampSeconds - lastInferenceTime
        // 巻き戻しのシークで時刻が戻ったときも推論する（戻った分を待つと追尾が止まったままになる）。
        if elapsed >= inferenceIntervalSeconds || elapsed < 0 {
            lastInferenceTime = timestampSeconds
            do {
                try sequenceHandler.perform([trackingRequest], on: pixelBuffer, orientation: orientation)
                if let result = trackingRequest.results?.first as? VNDetectedObjectObservation {
                    return applyObservation(
                        boundingBox: result.boundingBox,
                        confidence: result.confidence,
                        containerSize: containerSize
                    )
                }
            } catch {
                return applyObservation(
                    boundingBox: smoothedRect,
                    confidence: 0,
                    containerSize: containerSize
                )
            }
        }

        return Self.cameraOutput(for: smoothedRect, containerSize: containerSize, active: true, confidence: 1.0)
    }

    /// 観測済み正規化矩形と信頼度を直接入力する（Vision 実出力のテスト／フレーム補間兼用）。
    func applyObservation(
        boundingBox: CGRect,
        confidence: Float,
        containerSize: CGSize
    ) -> TrackedCameraOutput {
        guard isTrackingActive else {
            return Self.cameraOutput(for: smoothedRect, containerSize: containerSize, active: false, confidence: 0)
        }

        guard confidence >= minimumConfidence else {
            // カット切替や遮蔽による低信頼度時は急変させず直前の静止領域へフォールバック。
            return Self.cameraOutput(
                for: smoothedRect,
                containerSize: containerSize,
                active: false,
                confidence: confidence
            )
        }

        let clamped = Self.clampNormalizedRect(boundingBox)
        smoothedRect = Self.interpolate(from: smoothedRect, to: clamped, alpha: smoothingAlpha)
        if let trackingRequest {
            trackingRequest.inputObservation = VNDetectedObjectObservation(boundingBox: clamped)
        }
        return Self.cameraOutput(
            for: smoothedRect,
            containerSize: containerSize,
            active: true,
            confidence: confidence
        )
    }

    nonisolated static func cameraOutput(
        for normalizedRect: CGRect,
        containerSize: CGSize,
        active: Bool,
        confidence: Float
    ) -> TrackedCameraOutput {
        let clamped = clampNormalizedRect(normalizedRect)
        let safeW = max(containerSize.width, 1)
        let safeH = max(containerSize.height, 1)
        let rectWidth = max(clamped.width * safeW, 1)
        let rectHeight = max(clamped.height * safeH, 1)
        let scale = min(min(safeW / rectWidth, safeH / rectHeight), 200)
        let rectCenterX = clamped.origin.x * safeW + rectWidth * 0.5
        let rectCenterY = (1.0 - clamped.origin.y - clamped.height) * safeH + rectHeight * 0.5
        let translation = CGSize(
            width: safeW * 0.5 - rectCenterX * scale,
            height: safeH * 0.5 - rectCenterY * scale
        )
        return TrackedCameraOutput(
            normalizedRect: clamped,
            scale: scale,
            translation: translation,
            isTrackingActive: active,
            confidence: confidence
        )
    }

    nonisolated static func clampNormalizedRect(_ rect: CGRect) -> CGRect {
        let w = min(max(rect.width, 0.05), 1.0)
        let h = min(max(rect.height, 0.05), 1.0)
        let x = min(max(rect.origin.x, 0.0), 1.0 - w)
        let y = min(max(rect.origin.y, 0.0), 1.0 - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private static func interpolate(from: CGRect, to: CGRect, alpha: CGFloat) -> CGRect {
        let inv = 1.0 - alpha
        return CGRect(
            x: from.origin.x * inv + to.origin.x * alpha,
            y: from.origin.y * inv + to.origin.y * alpha,
            width: from.width * inv + to.width * alpha,
            height: from.height * inv + to.height * alpha
        )
    }
}
