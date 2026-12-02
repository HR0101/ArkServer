import Foundation

// MARK: - スペースキー長押しで一時的に速く再生する機能の判定

/// 閾値に達した時点の再生の様子．状態機械は AVFoundation を知らないので，必要な値だけ受け取る．
nonisolated struct HoldBoostPlaybackSnapshot: Equatable {
    /// 速度を上げて再生できる状態か（読み込み中や，速い再生に対応しない item では false）．
    var isReady: Bool
    /// 長押しを始める前に再生していたか．
    var isPlaying: Bool
    /// ユーザーが選んでいる通常の速度（離したときの戻り先）．
    var baseRate: Double
}

/// 状態機械が呼び出し側へ求める処理．
nonisolated enum HoldBoostEffect: Equatable {
    /// 長押しの閾値を測るタイマーを始める．
    case startTimer
    /// 動いているタイマーを止める．
    case cancelTimer
    /// 短く押した（タップ）ので，再生と一時停止を切り替える．
    case togglePlayPause
    /// 一時的な速度で再生する（一時停止中なら再生を始める）．
    case beginBoost(rate: Double)
    /// 一時的な速度をやめる．`restoresPause` が true なら一時停止へ戻す．
    case endBoost(restoresPause: Bool)
}

/// keyUp を待たずに長押しを終わらせる理由．
nonisolated enum HoldBoostInterruption: Equatable {
    /// アプリやウィンドウからフォーカスが外れた，画面を閉じた，全画面や小窓を切り替えた．
    /// keyUp が届かない可能性が高いので，長押し前の再生状態へ戻して追跡もやめる．
    case focusLost
    /// メディアキーや再生ボタンなど，外から一時停止された．一時停止のまま保つ．
    case playbackPausedExternally
    /// 別の動画へ切り替わった，または最後まで再生して止まった．再生状態は触らない．
    case mediaChanged
}

/// スペースキーのタップと長押しを見分ける状態機械．
///
/// AppKit・SwiftUI・時計に依存しない値型にして，単体テストで全経路を確かめられるようにする．
/// 時間の経過は呼び出し側のタイマーが `thresholdElapsed` で知らせる．
nonisolated struct HoldBoostStateMachine: Equatable {
    enum State: Equatable {
        /// 何も押されていない．
        case idle
        /// 押した直後で，閾値に達するのを待っている．
        case pending
        /// 一時的な速度で再生している．`wasPlaying` は長押し前に再生していたか．
        case boosting(wasPlaying: Bool)
        /// 長押しと判定したが速度は変えていない（または外から終わらせた）．
        /// まだキーは押されたままなので，後から来る keyUp を飲み込む．
        case consumed
    }

    /// 倍率の比較で丸め誤差を吸収する幅．
    static let rateTolerance = 0.001

    private(set) var state: State = .idle

    /// 追跡中のキーがあるか．keyUp やキーリピートを飲み込むかどうかの判断に使う．
    var isTrackingPress: Bool { state != .idle }

    /// キーが押された．
    mutating func keyDown(isRepeat: Bool) -> [HoldBoostEffect] {
        // OS のキーリピートは押し始めではないので，状態を一切動かさない．
        guard !isRepeat else { return [] }
        switch state {
        case .idle, .consumed:
            state = .pending
            return [.startTimer]
        case .pending:
            // keyUp を取りこぼした後の押し直し．測り直す．
            return [.cancelTimer, .startTimer]
        case .boosting:
            // 速度を上げている最中の押し直しは keyUp の取りこぼししかありえない．何もしない．
            return []
        }
    }

    /// キーが離された．タップか長押しかはここで確定させる．
    mutating func keyUp() -> [HoldBoostEffect] {
        switch state {
        case .idle:
            // 監視を始める前から押されていたキーの keyUp．何もしない．
            return []
        case .pending:
            state = .idle
            return [.cancelTimer, .togglePlayPause]
        case .boosting(let wasPlaying):
            state = .idle
            return [.endBoost(restoresPause: !wasPlaying)]
        case .consumed:
            // 長押しと判定済みなので，再生と一時停止は切り替えない．
            state = .idle
            return []
        }
    }

    /// 閾値に達した．
    mutating func thresholdElapsed(snapshot: HoldBoostPlaybackSnapshot, boostRate: Double) -> [HoldBoostEffect] {
        guard state == .pending else { return [] }
        // 再生の準備ができていなければ長押しを無視する．離したときはタップとして扱う．
        guard snapshot.isReady else { return [] }
        // すでに倍率以上で再生しているなら速度は変えない．長押しなので離しても切り替えない．
        guard snapshot.baseRate < boostRate - Self.rateTolerance else {
            state = .consumed
            return []
        }
        state = .boosting(wasPlaying: snapshot.isPlaying)
        return [.beginBoost(rate: boostRate)]
    }

    /// keyUp を待たずに長押しを終わらせる．
    mutating func interrupt(_ reason: HoldBoostInterruption) -> [HoldBoostEffect] {
        switch (state, reason) {
        case (.idle, _):
            return []
        case (.pending, .focusLost):
            state = .idle
            return [.cancelTimer]
        case (.pending, _):
            // まだ速度は変えていない．キーは押されたままなので，そのまま閾値を待つ．
            return []
        case (.boosting(let wasPlaying), .focusLost):
            state = .idle
            return [.endBoost(restoresPause: !wasPlaying)]
        case (.boosting, .playbackPausedExternally), (.boosting, .mediaChanged):
            state = .consumed
            return [.endBoost(restoresPause: false)]
        case (.consumed, .focusLost):
            state = .idle
            return []
        case (.consumed, _):
            return []
        }
    }

    /// プレイヤーを閉じるときなど，何も起こさずに初期状態へ戻す．
    mutating func reset() {
        state = .idle
    }
}
