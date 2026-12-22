// ArkServer/Features/Server/Companion/CompanionSession.swift

import Foundation
import Observation

/// 手元の端末との連携の状態（#152 の聴き手の一覧と，#153 のリアクション）。
/// `RemotePlaybackSession` が持ち，Mac の再生画面はリアクションを読んで浮かべる。
@MainActor
@Observable
final class CompanionSession {
    /// 受け取ったリアクション。Mac の再生画面が読む。
    private(set) var reactions = LiveReactionDeck()
    /// 「手元で聴く」を使っている端末の数。HTTP のスレッドから読む。
    nonisolated let listenerCount = LockedBox(0)

    @ObservationIgnored private var listeners = WhisperSyncListeners()
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    /// 時間切れで聴き手がいなくなったときなど，Mac 側の消音を変えるときに呼ぶ。
    @ObservationIgnored var onListenerTransition: ((WhisperSyncListeners.Transition) -> Void)?

    /// 時間切れを確かめる間隔。
    private static let expiryCheckInterval: Duration = .seconds(5)

    // MARK: - 手元で聴く（#152）

    /// 聴き始め（`active` が true）か，聴くのをやめる。上限を超えた・ID が不正なら false。
    /// 返す `Transition` は，呼んだ側が Mac に反映する。
    func listen(deviceID: String, active: Bool, hostIsMuted: Bool, now: Double) -> WhisperSyncListeners.Transition? {
        let transition: WhisperSyncListeners.Transition?
        if active {
            transition = listeners.join(id: deviceID, now: now, hostIsMuted: hostIsMuted)
        } else {
            transition = listeners.leave(id: deviceID)
        }
        listenerCount.value = listeners.count
        updateExpiryTask()
        return transition
    }

    /// 聴いている端末から状態を問い合わせてきたら，便りがあったことにする。
    func touch(deviceID: String, now: Double) {
        listeners.touch(id: deviceID, now: now)
    }

    /// Mac の再生画面が閉じたとき。聴き手を全員外し，消音する前の状態を返す（消音していなければ nil）。
    func endSession() -> Bool? {
        let wasMuted = listeners.isEmpty ? nil : (listeners.hostWasMutedBeforeListening ?? false)
        listeners.removeAll()
        listenerCount.value = 0
        updateExpiryTask()
        reactions.resetIfVideoChanged(to: nil)
        return wasMuted
    }

    private func updateExpiryTask() {
        if listeners.isEmpty {
            expiryTask?.cancel()
            expiryTask = nil
            return
        }
        guard expiryTask == nil else { return }
        expiryTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.expiryCheckInterval)
                guard !Task.isCancelled, let self else { return }
                let transition = self.listeners.expire(now: Date().timeIntervalSince1970)
                self.listenerCount.value = self.listeners.count
                if transition != .none { self.onListenerTransition?(transition) }
                if self.listeners.isEmpty {
                    self.expiryTask = nil
                    return
                }
            }
        }
    }

    // MARK: - リアクション（#153）

    func addReaction(
        _ request: LiveReactionRequest,
        videoID: String?,
        timestampSeconds: Double,
        now: Double
    ) -> Result<LiveReactionNote, LiveReactionDeck.AddError> {
        reactions.add(request, videoID: videoID, timestampSeconds: timestampSeconds, now: now)
    }

    /// いま再生中の動画のリアクション（再生位置の順）。別の動画のものは返さない。
    func reactionTimeline(videoID: String?) -> [LiveReactionNote] {
        guard let videoID, reactions.videoID == videoID else { return [] }
        return reactions.timeline
    }
}
