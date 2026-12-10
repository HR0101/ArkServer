import AVKit
import Combine
import Foundation

@MainActor
final class MultiVideoPlayerViewModel: ObservableObject {
    @Published var players: [AVPlayer] = []
    @Published var commonCurrentTime: Double = 0
    @Published var commonDuration: Double = 1.0
    @Published private(set) var playbackRate: Double = 1.0
    @Published private(set) var isAligningAudio = false
    @Published private(set) var audioAlignmentOffsets: [Double]?
    @Published private(set) var audioAlignmentNotice: String?

    let holdBoost: HoldBoostController

    /// 再生位置合わせ・一斉スタートの面倒はここが見る（差分切り替え再生と共通）。
    private let group: SynchronizedPlayerGroup
    private let sourceURLs: [URL]
    private var isSliderEditing = false
    private var audioAlignmentTask: Task<Void, Never>?

    /// タイル1枚ぶんの音声設定。並びは `players` と同じ＝画面の配置と同じ。
    struct TileAudio: Identifiable {
        let id: Int
        let title: String
        var volume: Float
        var isMuted: Bool
        /// -1（完全に左）〜 0（中央）〜 +1（完全に右）
        var pan: Float
    }

    @Published var tileAudio: [TileAudio] = []
    /// 処理タップへ値を渡す箱。`tileAudio` と同じ並び。
    private var tapSettings: [AudioTapSettings] = []

    init(videos: [VideoItem], dataManager: LibraryViewModel, holdBoost: HoldBoostController? = nil) {
        self.holdBoost = holdBoost ?? HoldBoostController()
        let playable = videos.compactMap { item -> (VideoItem, URL)? in
            guard let url = dataManager.fileURL(for: item) else { return nil }
            return (item, url)
        }

        self.sourceURLs = playable.map(\.1)
        self.group = SynchronizedPlayerGroup(urls: self.sourceURLs)
        self.players = group.players

        let defaultPans = MultiPlayerLayout.defaultPans(for: players.count)
        self.tileAudio = playable.enumerated().map { index, entry in
            TileAudio(
                id: index,
                title: entry.0.originalFilename,
                volume: 1,
                isMuted: false,
                pan: defaultPans[index] ?? 0
            )
        }
        self.tapSettings = tileAudio.map { tile in
            let settings = AudioTapSettings()
            settings.update(volume: tile.volume, isMuted: tile.isMuted, pan: tile.pan)
            return settings
        }

        group.onDurationUpdate = { [weak self] duration in
            self?.commonDuration = duration
        }
        group.onTimeUpdate = { [weak self] time in
            guard let self, !self.isSliderEditing else { return }
            self.commonCurrentTime = time
        }
        attachAudioProcessing()
        self.holdBoost.player = self
    }

    /// 各プレイヤーの音声トラックに処理タップを挟む。
    /// トラックの読み込みは非同期なので、再生開始を待たせないように後から差し込む。
    private func attachAudioProcessing() {
        for (index, player) in players.enumerated() {
            guard let item = player.currentItem, index < tapSettings.count else { continue }
            let settings = tapSettings[index]
            Task { @MainActor in
                guard let track = try? await item.asset.loadTracks(withMediaType: .audio).first else { return }
                item.audioMix = MultiPlayerAudio.makeAudioMix(for: track, settings: settings)
            }
        }
    }

    /// コンソールで音量・ミュート・定位をいじったときに、その場で音へ反映する。
    func applyTileAudio(at index: Int) {
        guard tileAudio.indices.contains(index), tapSettings.indices.contains(index) else { return }
        let tile = tileAudio[index]
        tapSettings[index].update(volume: tile.volume, isMuted: tile.isMuted, pan: tile.pan)
    }

    /// 全タイルの定位を、いまの並びから決まる既定値へ戻す（音量・ミュートはそのまま）。
    func resetPansToLayout() {
        let defaultPans = MultiPlayerLayout.defaultPans(for: players.count)
        for index in tileAudio.indices {
            tileAudio[index].pan = defaultPans[index] ?? 0
            applyTileAudio(at: index)
        }
    }

    /// 自分以外を全部ミュートする（1つの音だけ聴きたいとき用）。
    func soloTile(at index: Int) {
        for i in tileAudio.indices {
            tileAudio[i].isMuted = (i != index)
            applyTileAudio(at: i)
        }
    }

    func unmuteAllTiles() {
        for i in tileAudio.indices {
            tileAudio[i].isMuted = false
            applyTileAudio(at: i)
        }
    }

    func toggleMuteAllTiles() {
        let shouldMute = tileAudio.contains(where: { !$0.isMuted })
        for i in tileAudio.indices {
            tileAudio[i].isMuted = shouldMute
            applyTileAudio(at: i)
        }
    }

    func commonSliderEditingChanged(isEditing: Bool) {
        self.isSliderEditing = isEditing
        if !isEditing {
            guard commonDuration > 0 else { return }
            seekAll(toPercentage: commonCurrentTime / commonDuration)
        }
    }

    var isPlaying: Bool { group.isPlaying }

    func setPlaybackRate(_ rate: Double) {
        group.setPlaybackRate(rate)
        playbackRate = group.playbackRate
    }

    func playAll() {
        objectWillChange.send()
        group.play()
    }

    func pauseAll() {
        holdBoost.interrupt(.playbackPausedExternally)
        objectWillChange.send()
        group.pause()
    }

    func togglePlayPauseAll() {
        if isPlaying {
            pauseAll()
        } else {
            playAll()
        }
    }

    func seekAll(by seconds: Double) { group.seekAll(by: seconds) }

    func seekAll(toPercentage percentage: Double) { group.seekAll(toPercentage: percentage) }

    /// 全動画を同じ秒数（最短動画の範囲内）へランダムシークする
    func seekAllToRandomTime() { group.seekAllToRandomTime() }

    /// GCC-PHAT 音声相互相関により複数動画の開始オフセットを自動推定し，同期位置を揃える．
    func autoAlignByAudio() {
        guard sourceURLs.count >= 2, !isAligningAudio else { return }
        audioAlignmentTask?.cancel()
        isAligningAudio = true
        audioAlignmentNotice = nil
        let urls = sourceURLs
        audioAlignmentTask = Task { [weak self] in
            let result = await AudioGCCPHATAligner.alignFiles(urls: urls)
            guard let self, !Task.isCancelled else { return }
            self.isAligningAudio = false
            self.audioAlignmentTask = nil
            guard let result,
                  let bestConfidence = result.confidences.dropFirst().max(),
                  bestConfidence >= 0.15 else {
                self.audioAlignmentNotice = "共通する音声パターンが見つかりませんでした"
                return
            }
            self.group.applyTimelineAlignment(
                mappings: result.timelineMappings.map(Optional.some),
                commonTimelineDuration: result.commonDuration,
                seekTo: 0
            )
            self.audioAlignmentOffsets = result.normalizedOffsets
            self.audioAlignmentNotice = "音声波形から開始位置を自動同期しました"
        }
    }

    func resetAudioAlignment() {
        audioAlignmentTask?.cancel()
        audioAlignmentTask = nil
        isAligningAudio = false
        audioAlignmentOffsets = nil
        audioAlignmentNotice = nil
        group.resetTimelineAlignment(seekTo: 0)
    }

    func cleanup() {
        audioAlignmentTask?.cancel()
        audioAlignmentTask = nil
        holdBoost.reset()
        group.cleanup()
        players.removeAll()
    }
}

extension MultiVideoPlayerViewModel: HoldBoostPlayer {
    var isReadyForHoldBoost: Bool {
        group.isReadyForPlayback && group.canPlayFastForward
    }

    var isPlayingForHoldBoost: Bool { isPlaying }

    var baseRateForHoldBoost: Double { playbackRate }

    func togglePlayPause() {
        togglePlayPauseAll()
    }

    func beginTemporaryRate(_ rate: Double) {
        objectWillChange.send()
        group.beginTemporaryRate(rate)
    }

    func endTemporaryRate(restoresPause: Bool) {
        objectWillChange.send()
        group.endTemporaryRate(restoresPause: restoresPause)
    }
}
