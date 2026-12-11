// ArkServer/Features/Playback/Models/PlaybackObservablePreferences.swift

import Foundation
import Observation

/// `@Observable` 段階移行向けの再生設定状態コンテナ (#109)。
@MainActor
@Observable
final class PlaybackObservablePreferences {
    var autoplay: Bool
    var playbackRate: Double
    var isShuffled: Bool

    init(autoplay: Bool = true, playbackRate: Double = 1.0, isShuffled: Bool = false) {
        self.autoplay = autoplay
        self.playbackRate = playbackRate
        self.isShuffled = isShuffled
    }

    func sync(from legacy: PlaybackSettings) {
        autoplay = legacy.autoPlayNext
        playbackRate = legacy.rate
        isShuffled = legacy.isShuffleEnabled
    }
}
