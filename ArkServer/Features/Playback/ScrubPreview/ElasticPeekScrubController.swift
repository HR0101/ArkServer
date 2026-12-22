// ArkServer/Features/Playback/ScrubPreview/ElasticPeekScrubController.swift

import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import Observation
import SwiftUI

/// ピークスクラブを始めるときに再生画面から受け取る情報 (#139)。
struct ElasticPeekScrubContext {
    /// 始めた時点の再生位置。キーを離すとここへ戻る。
    let anchorSeconds: Double
    let durationSeconds: Double
    /// 触覚で知らせるチャプターの位置（秒）。
    let chapterSeconds: [Double]
    let asset: AVAsset?
    /// 動画が変わったときだけサムネイル生成器を作り直すための目印。
    let videoID: UUID

    init(anchorSeconds: Double, durationSeconds: Double, chapterSeconds: [Double], asset: AVAsset?, videoID: UUID) {
        self.anchorSeconds = anchorSeconds
        self.durationSeconds = durationSeconds
        self.chapterSeconds = chapterSeconds
        self.asset = asset
        self.videoID = videoID
    }

    init(anchorSeconds: Double, durationSeconds: Double, chapters: [ChapterPoint], asset: AVAsset?, videoID: UUID) {
        self.init(
            anchorSeconds: anchorSeconds,
            durationSeconds: durationSeconds,
            chapterSeconds: chapters.map { CMTimeGetSeconds($0.time) },
            asset: asset,
            videoID: videoID
        )
    }
}

/// ピークスクラブの入力の読み替え（純粋関数）。イベント監視から切り離してテストできるようにしている。
nonisolated enum ElasticPeekScrubInput {
    /// ⌥ を押している間だけピークできる。⌘ や ⌃ と一緒なら別の操作なので扱わない。
    static func isPeekModifierHeld(option: Bool, command: Bool, control: Bool) -> Bool {
        option && !command && !control
    }

    /// マウスホイールの 1 目盛りを何ポイントのドラッグとみなすか。
    static let pointsPerWheelLine: Double = 16

    /// スクロールイベントを「指を右へ動かした量（pt）」に直す。右（ホイールなら下）が先へ進む向き。
    ///
    /// - トラックパッドの左右スワイプを優先し，横の動きがないホイールだけ縦の回転を使う。
    /// - 指を離したあとの慣性スクロールは使わない（離したあとも勝手に進むとドラッグの手応えにならない）。
    /// - 「ナチュラルなスクロール」の設定によらず，指（ホイール）を動かした向きで決める。
    /// - Returns: 動きとして扱わないなら nil。
    static func dragDelta(
        deltaX: Double,
        deltaY: Double,
        hasPreciseDeltas: Bool,
        isDirectionInverted: Bool,
        isMomentum: Bool
    ) -> Double? {
        guard !isMomentum, deltaX.isFinite, deltaY.isFinite else { return nil }
        // ナチュラルなスクロールのときは値の向きが指の向きと同じ，そうでなければ逆になる。
        let sign: Double = isDirectionInverted ? 1 : -1
        let scale = hasPreciseDeltas ? 1 : pointsPerWheelLine
        if abs(deltaX) >= abs(deltaY), deltaX != 0 {
            return deltaX * sign * scale
        }
        // トラックパッドの縦スワイプは画面の他の操作（下スクロールで動画一覧）とまぎらわしいので使わない。
        guard !hasPreciseDeltas, deltaY != 0 else { return nil }
        return deltaY * sign * scale
    }

    /// ドラッグ量からフィルムストリップを横へ引っぱる量（pt）を出す。引くほど伸びにくくなるゴムのような動き。
    static func elasticOffset(forDrag drag: Double, maxOffset: Double = 56, softness: Double = 240) -> Double {
        guard drag.isFinite, softness > 0 else { return 0 }
        return maxOffset * tanh(drag / softness)
    }
}

/// エラスティック・ピークスクラブの画面側の状態 (#139)。
///
/// `ElasticPeekScrubEngine`（位置と速度の計算）と `GenerationStampedPeekThumbnailCoordinator`（サムネイル）を束ね，
/// 再生画面のオーバーレイが読む値を持つ。ピーク中は本体の再生位置を動かさず，確定したときだけシーク先を返す。
@MainActor
@Observable
final class ElasticPeekScrubController {
    /// オーバーレイを出しているか。スナップバックの動きの間は `isPeeking` が false でも出している。
    private(set) var isPresented = false
    private(set) var frames: [PeekStripFrame] = []
    private(set) var thumbnails: [Int: CGImage] = [:]
    private(set) var speedMultiplier: Double = 0.25
    private(set) var anchorSeconds: Double = 0
    private(set) var previewSeconds: Double = 0
    /// フィルムストリップを引っぱっている量（pt）。離すと 0 へ弾んで戻る。
    private(set) var elasticOffset: Double = 0

    var isPeeking: Bool {
        if case .peeking? = engine?.phase { return true }
        return false
    }

    /// 1 回の操作で並べるサムネイルの数。
    private let frameCount = 5
    /// サムネイル要求をまとめる間隔。ドラッグの 1 イベントごとに要求すると，取り消してばかりで 1 枚も届かない。
    private let thumbnailThrottleNanoseconds: UInt64 = 60_000_000
    private let snapBackDismissNanoseconds: UInt64 = 320_000_000

    @ObservationIgnored private var engine: ElasticPeekScrubEngine?
    @ObservationIgnored private var accumulatedDrag: Double = 0
    private let thumbnailCoordinator = GenerationStampedPeekThumbnailCoordinator()
    @ObservationIgnored private var preparedVideoID: UUID?
    @ObservationIgnored private var thumbnailTask: Task<Void, Never>?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?
    private let onChapterCrossed: @MainActor () -> Void

    /// - Parameter onChapterCrossed: チャプターを通り過ぎたときに呼ぶ。既定はトラックパッドの触覚。
    init(onChapterCrossed: (@MainActor () -> Void)? = nil) {
        self.onChapterCrossed = onChapterCrossed ?? {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
    }

    /// ピークを始める。現在の再生位置をアンカーとして覚える。
    func begin(_ context: ElasticPeekScrubContext) {
        dismissTask?.cancel()
        dismissTask = nil
        if preparedVideoID != context.videoID {
            thumbnailCoordinator.configure(asset: context.asset)
            preparedVideoID = context.videoID
        }
        // 前の操作のサムネイルは別の位置のものなので残さない。
        thumbnails = [:]
        var engine = ElasticPeekScrubEngine(
            durationSeconds: context.durationSeconds,
            chapterSeconds: context.chapterSeconds
        )
        engine.beginPeek(at: context.anchorSeconds)
        self.engine = engine
        accumulatedDrag = 0
        elasticOffset = 0
        if case .peeking(let anchor, let preview, let speed) = engine.phase {
            anchorSeconds = anchor
            previewSeconds = preview
            speedMultiplier = speed
        }
        frames = engine.plannedStripFrames(frameCount: frameCount)
        isPresented = true
        scheduleThumbnailRequest()
    }

    /// 指（ホイール）を動かした量を足して，プレビュー位置を更新する。
    func drag(by delta: Double) {
        guard isPeeking, var engine, delta.isFinite else { return }
        accumulatedDrag += delta
        let step = engine.updateDrag(dragDeltaX: accumulatedDrag)
        self.engine = engine
        previewSeconds = step.previewSeconds
        speedMultiplier = step.speedMultiplier
        elasticOffset = ElasticPeekScrubInput.elasticOffset(forDrag: accumulatedDrag)
        frames = engine.plannedStripFrames(frameCount: frameCount)
        if step.crossedChapterSeconds != nil {
            onChapterCrossed()
        }
        scheduleThumbnailRequest()
    }

    /// プレビュー中の位置で確定する。呼び出し側はこの秒数へシークする。
    func commit() -> Double? {
        guard var engine else { return nil }
        let completion = engine.commit()
        self.engine = engine
        guard case .committed(let target)? = completion else { return nil }
        finish(animated: false)
        return target
    }

    /// 元の再生位置へ弾んで戻る。本体の再生位置は動かしていないので，シークはしない。
    func snapBack() {
        guard var engine else { return }
        let completion = engine.snapBack()
        self.engine = engine
        guard completion != nil else { return }
        cancelThumbnails()
        withAnimation(.spring(response: 0.32, dampingFraction: 0.5)) {
            elasticOffset = 0
            previewSeconds = anchorSeconds
        }
        dismissTask?.cancel()
        dismissTask = Task { [weak self, snapBackDismissNanoseconds] in
            try? await Task.sleep(nanoseconds: snapBackDismissNanoseconds)
            guard !Task.isCancelled else { return }
            self?.finish(animated: true)
        }
    }

    /// 画面を閉じた，動画が変わった，フォーカスが外れたなど。シークせずにすぐ片付ける。
    func cancel() {
        if var engine {
            _ = engine.snapBack()
            self.engine = engine
        }
        dismissTask?.cancel()
        dismissTask = nil
        finish(animated: false)
    }

    private func finish(animated: Bool) {
        cancelThumbnails()
        let reset = {
            self.isPresented = false
            self.frames = []
            self.elasticOffset = 0
        }
        if animated {
            withAnimation(.easeOut(duration: 0.15), reset)
        } else {
            reset()
        }
    }

    private func scheduleThumbnailRequest() {
        guard thumbnailTask == nil else { return }
        thumbnailTask = Task { [weak self, thumbnailThrottleNanoseconds] in
            try? await Task.sleep(nanoseconds: thumbnailThrottleNanoseconds)
            guard let self, !Task.isCancelled else { return }
            self.thumbnailTask = nil
            guard self.isPeeking else { return }
            self.thumbnailCoordinator.requestFrames(self.frames) { [weak self] frameID, _, image in
                self?.thumbnails[frameID] = image
            }
        }
    }

    private func cancelThumbnails() {
        thumbnailTask?.cancel()
        thumbnailTask = nil
        thumbnailCoordinator.cancelAll()
    }
}
