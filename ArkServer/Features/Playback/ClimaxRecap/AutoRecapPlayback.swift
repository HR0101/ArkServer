import AVFoundation
import Foundation
import Observation

/// 「前回までのあらすじ」の区間を順に流す手順 (#145)。
///
/// 区間の終わりに来るたびに `segmentEnded()` を呼ぶと，次に流す区間か，本編の続きの位置を返す。
nonisolated struct AutoRecapSequencer: Equatable, Sendable {
    nonisolated enum Step: Equatable, Sendable {
        /// この区間の頭へ移って流す。
        case play(RecapHighlightSegment)
        /// あらすじを終え，本編の続き（この秒）へ移る。
        case resume(at: Double)
    }

    let plan: AutoRecapPlan
    private(set) var index = 0

    init(plan: AutoRecapPlan) {
        self.plan = plan
    }

    var currentSegment: RecapHighlightSegment? {
        plan.segments.indices.contains(index) ? plan.segments[index] : nil
    }

    /// 最初の一手（区間が無ければすぐ本編へ）。
    var firstStep: Step {
        currentSegment.map(Step.play) ?? .resume(at: plan.resumePositionSeconds)
    }

    mutating func segmentEnded() -> Step {
        if index < plan.segments.count { index += 1 }
        return currentSegment.map(Step.play) ?? .resume(at: plan.resumePositionSeconds)
    }
}

/// あらすじを実際のプレイヤーで流す (#145)。
///
/// 本編と同じ `AVPlayerItem` の中で区間の頭へ順にシークし，最後に続きの位置へ移る。
/// 動画を差し替えないので，黒い画面を挟まず，シークバーや視聴位置の仕組みもそのまま使える。
@MainActor
@Observable
final class AutoRecapController {
    private(set) var sequencer: AutoRecapSequencer?
    var isActive: Bool { sequencer != nil }
    /// あらすじの間も，視聴位置にはこの値（前回の続き）を書く。あらすじの位置で上書きしない。
    var resumeSeconds: Double? { sequencer?.plan.resumePositionSeconds }
    var segmentNumber: Int { (sequencer?.index ?? 0) + 1 }
    var segmentCount: Int { sequencer?.plan.segments.count ?? 0 }

    @ObservationIgnored private weak var player: AVPlayer?
    @ObservationIgnored private var boundaryObserver: Any?
    /// あらすじを終えて続きへ移るとき（スキップを含む）。呼び出し側がシークする。
    @ObservationIgnored private var onResume: ((Double) -> Void)?

    /// 呼び出し側は，最初の区間の頭（`plan.segments.first`）へのシークを出してから呼ぶ。
    func begin(plan: AutoRecapPlan, player: AVPlayer, onResume: @escaping (Double) -> Void) {
        cancel()
        let sequencer = AutoRecapSequencer(plan: plan)
        guard case .play(let segment) = sequencer.firstStep else { return }
        self.sequencer = sequencer
        self.player = player
        self.onResume = onResume
        watchEnd(of: segment)
    }

    /// あらすじを飛ばして，すぐ続きへ。
    func skip() {
        guard let resume = resumeSeconds else { return }
        finish(resumeAt: resume)
    }

    /// 何もせずにやめる（利用者が自分でシークした・動画を替えた・閉じた）。
    func cancel() {
        removeBoundaryObserver()
        sequencer = nil
        player = nil
        onResume = nil
    }

    private func watchEnd(of segment: RecapHighlightSegment) {
        removeBoundaryObserver()
        guard let player else { return }
        let end = NSValue(time: CMTime(seconds: segment.endSeconds, preferredTimescale: 600))
        boundaryObserver = player.addBoundaryTimeObserver(forTimes: [end], queue: .main) { [weak self] in
            Task { @MainActor [weak self] in self?.segmentEnded() }
        }
    }

    private func segmentEnded() {
        guard var sequencer else { return }
        let step = sequencer.segmentEnded()
        self.sequencer = sequencer
        switch step {
        case .play(let segment):
            player?.seek(
                to: CMTime(seconds: segment.startSeconds, preferredTimescale: 600),
                toleranceBefore: .zero,
                toleranceAfter: .zero
            )
            watchEnd(of: segment)
        case .resume(let seconds):
            finish(resumeAt: seconds)
        }
    }

    private func finish(resumeAt seconds: Double) {
        let onResume = self.onResume
        cancel()
        onResume?(seconds)
    }

    private func removeBoundaryObserver() {
        if let boundaryObserver, let player {
            player.removeTimeObserver(boundaryObserver)
        }
        boundaryObserver = nil
    }
}
