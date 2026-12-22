// ArkServer/Features/Server/Companion/WhisperSync.swift

import Foundation

/// Mac の再生位置を，問い合わせた瞬間の値へ進めて返すための写し (#152)。
/// 再生位置は 0.25 秒ごとにしか更新されないので，更新した時刻と速度も一緒に持ち，応答の直前に進める。
nonisolated struct CompanionPlaybackClock: Equatable, Sendable {
    var isAvailable: Bool
    var videoID: String?
    var currentTime: Double
    var duration: Double
    var isPlaying: Bool
    var rate: Double
    /// `currentTime` を読んだ時刻（1970 年からの秒）。
    var capturedAt: Double
    var isMuted: Bool
    /// A-B ループ中なら，その区間。
    var abLoop: ClosedRange<Double>?
    /// Mac 側の字幕の重ね表示を消しているか（手元で字幕を読むとき）。
    var isSubtitleOverlayHidden: Bool

    static let idle = CompanionPlaybackClock(
        isAvailable: false, videoID: nil, currentTime: 0, duration: 0, isPlaying: false, rate: 1,
        capturedAt: 0, isMuted: false, abLoop: nil, isSubtitleOverlayHidden: false
    )

    /// `now` の時点で，Mac が再生しているはずの位置。止まっていれば読んだ値のまま。
    /// 進めすぎないよう，動画の長さと，A-B ループの終わりで止める（折り返しは Mac 側が行う）。
    func mediaTime(at now: Double) -> Double {
        guard isPlaying, rate > 0, capturedAt > 0 else { return currentTime }
        let elapsed = min(max(now - capturedAt, 0), WhisperSync.maxExtrapolationSeconds)
        var time = currentTime + elapsed * rate
        if let abLoop, currentTime <= abLoop.upperBound { time = min(time, abLoop.upperBound) }
        if duration > 0 { time = min(time, duration) }
        return max(0, time)
    }
}

/// `GET /remote/companion/state` の応答 (#147・#152・#153)。
nonisolated struct CompanionStateResponse: Codable, Equatable, Sendable {
    let isAvailable: Bool
    let videoID: String?
    /// 応答した時点まで進めた Mac の再生位置（秒）。
    let mediaTime: Double
    let duration: Double
    let isPlaying: Bool
    let rate: Double
    let isMuted: Bool
    let abLoopStart: Double?
    let abLoopEnd: Double?
    let isSubtitleOverlayHidden: Bool
    /// 「手元で聴く」を使っている端末の数。
    let listenerCount: Int
    /// 応答した時刻（1970 年からの秒）。
    let serverTime: Double

    init(clock: CompanionPlaybackClock, listenerCount: Int, now: Double) {
        isAvailable = clock.isAvailable
        videoID = clock.videoID
        mediaTime = clock.mediaTime(at: now)
        duration = clock.duration
        isPlaying = clock.isPlaying
        rate = clock.rate
        isMuted = clock.isMuted
        abLoopStart = clock.abLoop?.lowerBound
        abLoopEnd = clock.abLoop?.upperBound
        isSubtitleOverlayHidden = clock.isSubtitleOverlayHidden
        self.listenerCount = listenerCount
        serverTime = now
    }
}

nonisolated enum WhisperSync {
    /// 再生位置を進める上限（秒）。Mac の画面が止まって更新が来ないときに，どこまでも進めない。
    static let maxExtrapolationSeconds = 2.0
    /// この秒数のあいだ便りの無い聴き手は，いなくなったものとみなす（タブを閉じた・電波が切れた）。
    static let listenerTimeoutSeconds = 15.0
    /// 同時に聴ける端末の上限。
    static let maxListeners = 16
}

/// 「手元で聴く」(#152) を使っている端末の一覧。
/// 1 台目が来たら Mac を消音し，最後の 1 台がいなくなったら元の消音の状態へ戻す。
nonisolated struct WhisperSyncListeners: Equatable, Sendable {
    /// 一覧が変わったことで，Mac 側にしてほしいこと。
    enum Transition: Equatable, Sendable {
        case none
        /// 最初の聴き手が来た。Mac を消音する。
        case muteHost
        /// 聴き手がいなくなった。消音する前の状態へ戻す。
        case restoreHost(wasMuted: Bool)
    }

    /// 端末 ID → 最後に便りがあった時刻。
    private(set) var lastSeen: [String: Double] = [:]
    /// 消音する前の Mac の状態。聴き手がいない間は nil。
    private(set) var hostWasMutedBeforeListening: Bool?

    var count: Int { lastSeen.count }
    var isEmpty: Bool { lastSeen.isEmpty }

    /// 端末 ID として受け付ける形（英数字とハイフン・下線の 1〜64 文字）。
    static func isValidDeviceID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// 聴き始め，または聴いている間の便り。上限を超える新しい端末は断る（nil）。
    mutating func join(id: String, now: Double, hostIsMuted: Bool) -> Transition? {
        guard Self.isValidDeviceID(id) else { return nil }
        if lastSeen[id] == nil, lastSeen.count >= WhisperSync.maxListeners { return nil }
        let wasEmpty = lastSeen.isEmpty
        lastSeen[id] = now
        guard wasEmpty else { return Transition.none }
        hostWasMutedBeforeListening = hostIsMuted
        return .muteHost
    }

    /// 便りだけを更新する（聴いていない端末からなら何もしない）。
    mutating func touch(id: String, now: Double) {
        guard lastSeen[id] != nil else { return }
        lastSeen[id] = now
    }

    mutating func leave(id: String) -> Transition {
        guard lastSeen.removeValue(forKey: id) != nil else { return .none }
        return finishIfEmpty()
    }

    /// しばらく便りの無い端末を外す。
    mutating func expire(now: Double, timeout: Double = WhisperSync.listenerTimeoutSeconds) -> Transition {
        let before = lastSeen.count
        lastSeen = lastSeen.filter { now - $0.value < timeout }
        guard lastSeen.count != before else { return .none }
        return finishIfEmpty()
    }

    /// Mac の再生画面が閉じたなど，聴く相手がいなくなったときに全員を外す（Mac の消音は戻さない）。
    mutating func removeAll() {
        lastSeen.removeAll()
        hostWasMutedBeforeListening = nil
    }

    private mutating func finishIfEmpty() -> Transition {
        guard lastSeen.isEmpty else { return .none }
        let wasMuted = hostWasMutedBeforeListening ?? false
        hostWasMutedBeforeListening = nil
        return .restoreHost(wasMuted: wasMuted)
    }
}
