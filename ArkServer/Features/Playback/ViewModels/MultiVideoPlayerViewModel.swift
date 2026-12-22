import AVKit
import Foundation
import Observation

/// 複数の動画を同時に流す。
///
/// `@Observable` で，画面は `@State` で持つ（#109）。`@State` は画面を作り直すたびに初期値を作るので，
/// `init` ではプレイヤー（`SynchronizedPlayerGroup`）を作らない。プレイヤーの組は初めて使うときに作り，
/// 画面へ出す `players` は，画面が出たときの `start()` で入れる。
@MainActor
@Observable
final class MultiVideoPlayerViewModel {
    private(set) var players: [AVPlayer] = []
    var commonCurrentTime: Double = 0
    var commonDuration: Double = 1.0
    private(set) var playbackRate: Double = 1.0
    private(set) var isAligningAudio = false
    private(set) var audioAlignmentOffsets: [Double]?
    private(set) var audioAlignmentNotice: String?
    /// 再生・一時停止・一時的な速度を切り替えた回数。`isPlaying` が読むので，切り替えると画面が描き直される。
    /// （再生状態はプレイヤーの組の中にあって追跡できないので，以前は `objectWillChange.send()` で描き直させていた。）
    private var playbackStateRevision = 0

    let holdBoost: HoldBoostController

    /// 再生位置合わせ・一斉スタートの面倒はここが見る（差分切り替え再生と共通）。
    /// 初めて使うときに作る（作るとプレイヤーが動画の数だけできるので，`init` では作らない）。
    @ObservationIgnored private var createdGroup: SynchronizedPlayerGroup?
    private var group: SynchronizedPlayerGroup {
        if let createdGroup { return createdGroup }
        let made = makeGroup()
        createdGroup = made
        return made
    }
    @ObservationIgnored private let sourceURLs: [URL]
    @ObservationIgnored private var isSliderEditing = false
    @ObservationIgnored private var audioAlignmentTask: Task<Void, Never>?
    @ObservationIgnored private var hasStarted = false

    /// タイル1枚ぶんの音声設定。並びは `players` と同じ＝画面の配置と同じ。
    struct TileAudio: Identifiable {
        let id: Int
        let title: String
        var volume: Float
        var isMuted: Bool
        /// -1（完全に左）〜 0（中央）〜 +1（完全に右）
        var pan: Float
    }

    var tileAudio: [TileAudio] = []

    // MARK: 分割比較（#138）

    /// 2 本を重ね，境界ハンドルで左右の見える割合を変える表示。
    private(set) var isCompareMode = false
    /// 画面のうち左（1 本目）の動画が見えている割合（0〜1）。音の配合もこれで決まる。
    var compareLeftFraction: Double = 0.5
    /// ボーカル・伴奏の配合モード。
    var crossSplitMode: StemCrossSplitMode = .blend
    /// 2 本それぞれの音を，声と伴奏に分けて鳴らす係。比較表示の間だけ作る。
    private(set) var stemMixers: [StemPlaybackMixer] = []
    @ObservationIgnored private var pansBeforeCompare: [Float]?

    /// 比較表示は 2 本のときだけ使える。
    var canCompare: Bool { players.count == 2 && tapSettings.count == 2 }

    /// 声と伴奏に分けた音を使うか。オンにすると 2 本とも分離を始める。
    var isCompareStemEnabled: Bool {
        get { stemMixers.first?.isSeparationEnabled ?? false }
        set { stemMixers.forEach { $0.setSeparationEnabled(newValue) } }
    }

    /// 2 本とも，いまの位置で分けた音を鳴らせるか（ボーカル固定モードはこのときだけ効く）。
    var areBothStemsPlayable: Bool {
        stemMixers.count == 2 && stemMixers.allSatisfy { $0.canPlayStemsAtPlayhead }
    }
    /// 処理タップへ値を渡す箱。`tileAudio` と同じ並び。
    @ObservationIgnored private var tapSettings: [AudioTapSettings] = []

    init(videos: [VideoItem], dataManager: LibraryViewModel, holdBoost: HoldBoostController? = nil) {
        self.holdBoost = holdBoost ?? HoldBoostController()
        let playable = videos.compactMap { item -> (VideoItem, URL)? in
            guard let url = dataManager.fileURL(for: item) else { return nil }
            return (item, url)
        }

        self.sourceURLs = playable.map(\.1)

        let defaultPans = MultiPlayerLayout.defaultPans(for: playable.count)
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

        self.holdBoost.player = self
    }

    /// 画面が出たときに 1 回だけ呼ぶ。プレイヤーの組を用意し，画面へ出す。
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        players = group.players
    }

    /// プレイヤーの組を作り，時間・尺の追従と，音声の処理タップを付ける。
    /// 画面の描画中に初めて使われることもあるので，ここでは画面が読む値（`players` など）を書き換えない。
    private func makeGroup() -> SynchronizedPlayerGroup {
        let group = SynchronizedPlayerGroup(urls: sourceURLs)
        group.onDurationUpdate = { [weak self] duration in
            self?.commonDuration = duration
        }
        group.onTimeUpdate = { [weak self] time in
            guard let self, !self.isSliderEditing else { return }
            self.commonCurrentTime = time
        }
        attachAudioProcessing(to: group.players)
        return group
    }

    /// 各プレイヤーの音声トラックに処理タップを挟む。
    /// トラックの読み込みは非同期なので、再生開始を待たせないように後から差し込む。
    private func attachAudioProcessing(to players: [AVPlayer]) {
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

    var isPlaying: Bool {
        _ = playbackStateRevision
        return group.isPlaying
    }

    func setPlaybackRate(_ rate: Double) {
        group.setPlaybackRate(rate)
        playbackRate = group.playbackRate
    }

    func playAll() {
        playbackStateRevision += 1
        group.play()
    }

    func pauseAll() {
        holdBoost.interrupt(.playbackPausedExternally)
        playbackStateRevision += 1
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

    /// 分割比較の表示を切り替える。比較中は定位を中央にそろえ（左右の振り分けは境界の位置で決まる），
    /// やめたら元の定位へ戻す。
    func setCompareMode(_ enabled: Bool) {
        guard enabled != isCompareMode else { return }
        if enabled {
            guard canCompare else { return }
            pansBeforeCompare = tileAudio.map(\.pan)
            for index in tileAudio.indices {
                tileAudio[index].pan = 0
                applyTileAudio(at: index)
            }
            stemMixers = players.indices.map { index in
                // 元の音の処理タップは同時再生が先に挟んでいるので，同じ設定（tapSettings）を共有して使う。
                let mixer = StemPlaybackMixer(channel: tapSettings[index], attachesSourceTap: false)
                mixer.targetProvider = { [weak self] _ in
                    self?.compareTarget(for: index) ?? .passthrough
                }
                mixer.bind(player: players[index])
                return mixer
            }
            isCompareMode = true
        } else {
            stemMixers.forEach { $0.unbind() }
            stemMixers = []
            if let pans = pansBeforeCompare {
                for index in tileAudio.indices where index < pans.count {
                    tileAudio[index].pan = pans[index]
                    applyTileAudio(at: index)
                }
            }
            pansBeforeCompare = nil
            isCompareMode = false
        }
    }

    /// 境界の位置と配合モードから，`index` 本目の音の目標値を決める。
    private func compareTarget(for index: Int) -> StemMixTarget {
        let targets = StemCrossSplitTargets.targets(
            leftVisibleFraction: compareLeftFraction,
            mode: crossSplitMode,
            stemsEnabled: isCompareStemEnabled,
            bothStemsReady: areBothStemsPlayable
        )
        return index == 0 ? targets.left : targets.right
    }

    func cleanup() {
        stemMixers.forEach { $0.unbind() }
        stemMixers = []
        isCompareMode = false
        audioAlignmentTask?.cancel()
        audioAlignmentTask = nil
        holdBoost.reset()
        // 一度も作っていなければ，片付けのためだけに作らない。
        createdGroup?.cleanup()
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
        playbackStateRevision += 1
        group.beginTemporaryRate(rate)
    }

    func endTemporaryRate(restoresPause: Bool) {
        playbackStateRevision += 1
        group.endTemporaryRate(restoresPause: restoresPause)
    }
}
