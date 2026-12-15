import AVKit
import Foundation
import Observation

/// 1 本の動画を N 分割して同時に流す。
///
/// `@Observable` で，画面は `@State` で持つ（#109）。`@State` は画面を作り直すたびに初期値を作るので，
/// `init` ではプレイヤーを作らない（作り直しのたびに N 個の `AVPlayer` を作らないため）。
/// プレイヤーを作るのは，画面が出たときの `start()`（1 回だけ）。
@MainActor
@Observable
final class SplitVideoPlayerViewModel {
    private(set) var players: [AVPlayer] = []
    var commonCurrentTime: Double = 0   // リードプレイヤー基準の再生位置
    var commonDuration: Double = 1.0     // 各セグメントの長さ
    var totalDuration: Double = 1.0      // 元動画の全体長

    let splitCount: Int
    @ObservationIgnored private let url: URL
    @ObservationIgnored private let segmentDuration: Double
    @ObservationIgnored private let segmentOffsets: [Double]            // 各セグメントの開始秒
    @ObservationIgnored private var leadPlayer: AVPlayer?
    @ObservationIgnored private var leadObserver: Any?
    @ObservationIgnored private var isSliderEditing = false
    @ObservationIgnored private var boundaryObservers: [Any] = []
    @ObservationIgnored private var hasStarted = false

    /// video: ローカルファイルURL, splitCount: 分割数 (2〜9), duration: 動画の尺(秒)
    init(url: URL, splitCount: Int, duration: TimeInterval) {
        self.url = url
        self.splitCount = min(max(splitCount, 2), 9)

        let effectiveDuration = duration > 0 ? duration : 1.0
        self.totalDuration = effectiveDuration

        let segLen = effectiveDuration / Double(self.splitCount)
        self.segmentDuration = segLen
        self.commonDuration = segLen

        self.segmentOffsets = (0..<self.splitCount).map { segLen * Double($0) }
    }

    /// プレイヤーを作り，各区間の先頭へ合わせ，時間の追従と区間末尾のループを付ける。
    /// 2 回目以降は何もしない（後片付けのあとも作り直さない。以前の作りと同じ）。
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        players = segmentOffsets.map { offset in
            let player = AVPlayer(url: url)
            player.seek(to: CMTime(seconds: offset, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero)
            return player
        }
        setupLeadObserver()
        setupBoundaryObservers()
    }

    // MARK: - リードプレイヤーの時間追従
    private func setupLeadObserver() {
        guard let lead = players.first else { return }
        self.leadPlayer = lead

        leadObserver = lead.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self, !self.isSliderEditing else { return }
                // リードプレイヤーの「セグメント内での経過時間」を表示
                let elapsed = time.seconds - self.segmentOffsets[0]
                if elapsed >= 0 && elapsed <= self.segmentDuration {
                    self.commonCurrentTime = elapsed
                }
            }
        }
    }

    // MARK: - セグメント末尾で自動ループ
    private func setupBoundaryObservers() {
        for (i, player) in players.enumerated() {
            let endTime = segmentOffsets[i] + segmentDuration
            let boundary = CMTime(seconds: endTime, preferredTimescale: 600)
            let segmentOffset = segmentOffsets[i]
            let observer = player.addBoundaryTimeObserver(
                forTimes: [NSValue(time: boundary)], queue: .main
            ) { [weak self, weak player, segmentOffset] in
                Task { @MainActor [weak self, weak player, segmentOffset] in
                    guard let self, let player else { return }
                    // セグメント先頭に戻してループ再生
                    let start = CMTime(seconds: segmentOffset, preferredTimescale: 600)
                    player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero)
                    player.play()
                }
            }
            boundaryObservers.append(observer)
        }
    }

    // MARK: - 操作
    var isPlaying: Bool { players.contains { $0.rate > 0 } }

    func playAll() { players.forEach { $0.play() } }

    func togglePlayPauseAll() {
        if isPlaying {
            players.forEach { $0.pause() }
        } else {
            players.forEach { $0.play() }
        }
    }

    /// 各セグメント内で相対シーク
    func seekAll(by seconds: Double) {
        for (i, player) in players.enumerated() {
            let cur = player.currentTime().seconds
            let newTime = min(max(segmentOffsets[i], cur + seconds),
                              segmentOffsets[i] + segmentDuration)
            player.seek(to: CMTime(seconds: newTime, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    /// 各セグメント内での割合指定シーク
    func seekAll(toPercentage pct: Double) {
        let offset = segmentDuration * min(max(pct, 0), 1)
        for (i, player) in players.enumerated() {
            let target = segmentOffsets[i] + offset
            player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    /// 各セグメント内でランダム位置へシーク
    func seekAllToRandomTime() {
        let offset = Double.random(in: 0..<segmentDuration)
        for (i, player) in players.enumerated() {
            let target = segmentOffsets[i] + offset
            player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    func commonSliderEditingChanged(isEditing: Bool) {
        self.isSliderEditing = isEditing
        if !isEditing {
            seekAll(toPercentage: commonCurrentTime / segmentDuration)
        }
    }

    func cleanup() {
        if let obs = leadObserver, let lp = leadPlayer {
            lp.removeTimeObserver(obs)
        }
        leadObserver = nil
        leadPlayer = nil
        for (i, obs) in boundaryObservers.enumerated() {
            if i < players.count {
                players[i].removeTimeObserver(obs)
            }
        }
        boundaryObservers.removeAll()
        players.forEach { $0.pause(); $0.replaceCurrentItem(with: nil) }
        players.removeAll()
    }
}
