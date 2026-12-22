// ArkServer/Features/Playback/ZoomLoupe/MagneticFocusSession.swift

import AVFoundation
import CoreVideo
import Foundation
import ImageIO
import Observation
import QuartzCore

/// 再生中の `AVPlayer` から映像のコマを取り出し、`MagneticFocusTracker` で被写体を追い続ける (#141)。
///
/// - コマは `AVPlayerItemVideoOutput` で約 18fps 取り出し、Vision の推論は専用の直列キューで回す
///   （メインスレッドで回すと再生画面の操作がもたつく）。
/// - 結果は `trackedVisionRect`（Vision の正規化座標）に出す。画面側はこれを見てズームを動かす。
/// - 信頼度の低い結果が続いたら（カットの切り替わりや被写体の見失い）追尾をやめ、
///   ズームはその場で止めたままにする（静止した範囲ズームへ静かに戻る）。
@MainActor
@Observable
final class MagneticFocusSession {
    enum Phase: Equatable {
        /// 追尾していない。
        case idle
        /// 追尾中。
        case tracking
        /// 見失ったので止めた。ズームはその場に残している。
        case lost
    }

    private(set) var phase: Phase = .idle
    /// 最新の追尾結果（Vision の正規化座標、左下原点）。追尾していないときは nil。
    private(set) var trackedVisionRect: CGRect?

    var isTracking: Bool { phase == .tracking }

    @ObservationIgnored private weak var player: AVPlayer?
    @ObservationIgnored private var output: AVPlayerItemVideoOutput?
    @ObservationIgnored private weak var attachedItem: AVPlayerItem?
    @ObservationIgnored private var tracker: MagneticFocusTracker?
    @ObservationIgnored private var orientation: CGImagePropertyOrientation = .up
    @ObservationIgnored private var loopTask: Task<Void, Never>?
    @ObservationIgnored private var orientationTask: Task<Void, Never>?
    @ObservationIgnored private var lowConfidenceStreak = 0
    @ObservationIgnored private let visionQueue = DispatchQueue(
        label: "MagneticFocusSession.vision",
        qos: .userInitiated
    )

    /// コマを取り出す間隔。Vision の推論間隔（`MagneticFocusTracker.inferenceIntervalSeconds`）に合わせる。
    private let frameInterval: Duration = .milliseconds(55)
    /// この回数続けて信頼度が低ければ見失ったとみなす（約 0.3 秒）。
    private let lostAfterLowConfidenceFrames = 6

    /// `subjectVisionRect`（Vision の正規化座標）に映っている被写体の追尾を始める。
    func start(player: AVPlayer, subjectVisionRect: CGRect) {
        stop()
        guard let item = player.currentItem else { return }
        let tracker = MagneticFocusTracker()
        tracker.startTracking(normalizedRect: subjectVisionRect)
        self.tracker = tracker
        self.player = player
        lowConfidenceStreak = 0
        trackedVisionRect = MagneticFocusTracker.clampNormalizedRect(subjectVisionRect)
        attach(to: item)
        phase = .tracking

        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.analyzeLatestFrame()
                try? await Task.sleep(for: self.frameInterval)
            }
        }
    }

    /// 追尾をやめる。ズームは呼び出し側がそのまま残す。
    func stop() {
        loopTask?.cancel()
        loopTask = nil
        orientationTask?.cancel()
        orientationTask = nil
        detachOutput()
        tracker = nil
        player = nil
        trackedVisionRect = nil
        phase = .idle
    }

    /// 「見失いました」の表示を消す。
    func dismissLostNotice() {
        if phase == .lost { phase = .idle }
    }

    private func analyzeLatestFrame() async {
        guard phase == .tracking, let player, let tracker else { return }
        // リピート再生は周回ごとに item を差し替えるので、付け直してから取り出す。
        if let current = player.currentItem, current !== attachedItem {
            attach(to: current)
        }
        guard let output else { return }
        let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: itemTime),
              let pixelBuffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) else {
            return
        }
        let frame = FrameBox(pixelBuffer: pixelBuffer)
        let orientation = self.orientation
        let seconds = itemTime.seconds.isFinite ? itemTime.seconds : 0
        let result: MagneticFocusTracker.TrackedCameraOutput = await withCheckedContinuation { continuation in
            visionQueue.async {
                let output = tracker.processPixelBuffer(
                    frame.pixelBuffer,
                    orientation: orientation,
                    timestampSeconds: seconds,
                    containerSize: CGSize(width: 1, height: 1)
                )
                continuation.resume(returning: output)
            }
        }
        // 推論している間に止められていたら、結果は捨てる。
        guard phase == .tracking, self.tracker === tracker else { return }
        if result.isTrackingActive {
            lowConfidenceStreak = 0
            trackedVisionRect = result.normalizedRect
        } else {
            lowConfidenceStreak += 1
            if lowConfidenceStreak >= lostAfterLowConfidenceFrames {
                stop()
                phase = .lost
            }
        }
    }

    private func attach(to item: AVPlayerItem) {
        detachOutput()
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)
        self.output = output
        attachedItem = item
        loadOrientation(of: item.asset)
    }

    private func detachOutput() {
        if let output, let attachedItem {
            attachedItem.remove(output)
        }
        output = nil
        attachedItem = nil
    }

    private func loadOrientation(of asset: AVAsset) {
        orientationTask?.cancel()
        orientationTask = Task { [weak self] in
            guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                  let transform = try? await track.load(.preferredTransform),
                  !Task.isCancelled else { return }
            self?.orientation = ZoomLoupeGeometry.orientation(for: transform)
        }
    }
}

/// Vision のキューへコマを渡すための入れ物。渡した後はこちらから触らない。
private nonisolated struct FrameBox: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer
}
