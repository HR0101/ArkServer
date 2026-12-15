import AppKit
import Combine
import Foundation
import Observation

/// 長押しで速く再生する機能が操作する再生側の窓口．
/// 再生エンジンを差し替えても，これに準拠させれば判定ロジックはそのまま使える．
@MainActor
protocol HoldBoostPlayer: AnyObject {
    /// 速度を上げて再生できる状態か．
    var isReadyForHoldBoost: Bool { get }
    /// いま再生しているか．
    var isPlayingForHoldBoost: Bool { get }
    /// ユーザーが選んでいる通常の速度．
    var baseRateForHoldBoost: Double { get }
    /// 再生と一時停止を切り替える（タップ）．
    func togglePlayPause()
    /// 保存せずに一時的な速度で再生する．一時停止中なら再生を始める．
    func beginTemporaryRate(_ rate: Double)
    /// 一時的な速度をやめて通常の速度へ戻す．`restoresPause` が true なら一時停止する．
    func endTemporaryRate(restoresPause: Bool)
}

/// スペースキー長押しの判定（`HoldBoostStateMachine`）を動かし，結果を再生側へ適用する．
///
/// - 閾値のタイマーは注入した `Clock` で測る．テストでは時間を手で進められる時計を渡す．
/// - タイマーは `Task` で動かし，キーを離したときや割り込みで `cancel()` する．
///   MainActor 上で動くので，目覚めた後に `Task.isCancelled` を見れば取り消しとの前後関係は崩れない．
///
/// `@Observable`（#109）．再生側の ViewModel が持ち，表示（`HoldBoostIndicatorOverlay`）は body で読んだ倍率だけを追跡する．
@MainActor
@Observable
final class HoldBoostController {
    /// 一時的な速度で再生している間の倍率．インジケーターの表示に使う．
    private(set) var activeBoostRate: Double?

    /// 操作対象．再生側がこのコントローラーを持つので，循環参照にならないよう弱参照にする．
    @ObservationIgnored weak var player: (any HoldBoostPlayer)?

    @ObservationIgnored private var machine = HoldBoostStateMachine()
    @ObservationIgnored private let settings: HoldBoostSettings
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let announce: @MainActor (String) -> Void
    @ObservationIgnored private var timerTask: Task<Void, Never>?

    /// 既定値はデフォルト引数ではなく本体で作る（デフォルト引数は呼び出し側の非分離の文脈で評価されるため）．
    init(
        settings: HoldBoostSettings = HoldBoostSettings(),
        clock: (any Clock<Duration>)? = nil,
        announce: (@MainActor (String) -> Void)? = nil
    ) {
        self.settings = settings
        self.clock = clock ?? ContinuousClock()
        self.announce = announce ?? { Self.postAccessibilityAnnouncement($0) }
    }

    /// 押されたキーを追跡中か．
    var isTrackingPress: Bool { machine.isTrackingPress }

    /// 設定で機能がオンか．
    var isEnabled: Bool { settings.isEnabled }

    /// 状態機械の現在の状態（テストと不具合調査用）．
    var state: HoldBoostStateMachine.State { machine.state }

    func handleKeyDown(isRepeat: Bool) {
        perform(machine.keyDown(isRepeat: isRepeat))
    }

    func handleKeyUp() {
        perform(machine.keyUp())
    }

    func interrupt(_ reason: HoldBoostInterruption) {
        perform(machine.interrupt(reason))
    }

    /// プレイヤーを閉じるとき用．再生側には何もせず，タイマーと表示だけを片付ける．
    func reset() {
        cancelTimer()
        machine.reset()
        activeBoostRate = nil
    }

    // MARK: - エフェクトの適用

    private func perform(_ effects: [HoldBoostEffect]) {
        for effect in effects {
            switch effect {
            case .startTimer:
                startTimer()
            case .cancelTimer:
                cancelTimer()
            case .togglePlayPause:
                player?.togglePlayPause()
            case .beginBoost(let rate):
                player?.beginTemporaryRate(rate)
                activeBoostRate = rate
                announce("\(HoldBoostSettings.rateText(rate))倍速で再生しています")
            case .endBoost(let restoresPause):
                player?.endTemporaryRate(restoresPause: restoresPause)
                activeBoostRate = nil
                announce("元の速度に戻りました")
            }
        }
    }

    private func startTimer() {
        cancelTimer()
        let threshold = settings.threshold
        let clock = self.clock
        timerTask = Task { [weak self] in
            do {
                try await clock.sleep(for: threshold, tolerance: nil)
            } catch {
                // 取り消された．
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.timerTask = nil
            self.handleThresholdElapsed()
        }
    }

    private func cancelTimer() {
        timerTask?.cancel()
        timerTask = nil
    }

    private func handleThresholdElapsed() {
        // 再生側が既に無ければ「準備ができていない」として扱い，離したときはタップになる．
        let snapshot = player.map {
            HoldBoostPlaybackSnapshot(
                isReady: $0.isReadyForHoldBoost,
                isPlaying: $0.isPlayingForHoldBoost,
                baseRate: $0.baseRateForHoldBoost
            )
        } ?? HoldBoostPlaybackSnapshot(isReady: false, isPlaying: false, baseRate: 1)
        perform(machine.thresholdElapsed(snapshot: snapshot, boostRate: HoldBoostSettings.boostRate))
    }

    // MARK: - VoiceOver

    /// VoiceOver へ読み上げを頼む．VoiceOver を使っていなければ何も起きない．
    static func postAccessibilityAnnouncement(_ message: String) {
        let element: Any = NSApp.mainWindow ?? NSApp as Any
        NSAccessibility.post(
            element: element,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue
            ]
        )
    }
}
