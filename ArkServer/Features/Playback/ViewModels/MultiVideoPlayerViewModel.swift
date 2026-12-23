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
    /// 分割比較と自動切替（オートディレクター）は同時に使えない。片方を入れてもう片方を切ったときに，
    /// そのことを短く知らせる文言（#138 #151）。
    private(set) var stageModeNotice: String?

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

    // MARK: 空間フォーカス（#150）
    /// カーソルのあるタイルへ音を寄せ，ほかのタイルの声を下げる。
    private(set) var isSpatialFocusEnabled = false
    /// 空間フォーカスでいま聴いているタイル（枠を光らせる）。
    private(set) var spatialFocusedIndex: Int?
    @ObservationIgnored private var spatialMix: [GridTileAudioMix] = []
    @ObservationIgnored private var lastNormalizedCursor: CGPoint?
    @ObservationIgnored private let spatialMixer = SpatialFocusAudioMixer()

    // MARK: 声紋レーダー・オートディレクター（#151）
    /// 各タイルの声の大きさのレーンを出す。
    private(set) var isVoiceRadarVisible = false
    /// 話している動画を自動で大きく映す（2 人が同時に話せば 2 分割）。
    private(set) var isAutoDirectorEnabled = false
    /// オートディレクターがいま選んでいる並び。nil ならいつものグリッド。
    private(set) var directorLayout: AutoDirectorLayout?
    /// 各動画の声の大きさ（並びは `players` と同じ）。解析は先頭から少しずつ進む。
    private(set) var vocalEnvelopes: [VocalEnvelope] = []
    private(set) var isAnalyzingVoice = false
    @ObservationIgnored private var voiceAnalysisTask: Task<Void, Never>?
    @ObservationIgnored private var directorTask: Task<Void, Never>?
    @ObservationIgnored private var director = VoiceprintAutoDirector()
    /// 声の解析を同時に走らせる本数（デコードと音分類が重いので絞る）。
    nonisolated private static let maxConcurrentVoiceAnalyses = 2
    /// オートディレクターが声の大きさを見る間隔（10Hz）。
    private static let directorTickInterval: Duration = .milliseconds(100)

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
        // 空間フォーカス中は，カーソルからの距離で音量を掛け，定位はカーソルから見た方向にする。
        let mix = isSpatialFocusEnabled && spatialMix.indices.contains(index) ? spatialMix[index] : nil
        tapSettings[index].update(
            volume: tile.volume * (mix?.masterGain ?? 1),
            isMuted: tile.isMuted,
            pan: mix?.pan ?? tile.pan
        )
        tapSettings[index].updateVocalGain(mix?.vocalGain ?? 1)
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
            // 自動切替の並びが出ていると，画面は分割比較にならない（並びの方が優先して描かれる）。
            // 分割比較を押したのは見比べたいからなので，自動切替の方を切る。
            if isAutoDirectorEnabled {
                setAutoDirectorEnabled(false)
                stageModeNotice = "分割比較にしたので，自動切替を切りました"
            }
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

    /// 分割比較・自動切替を切り替えたときの知らせを消す。
    func dismissStageModeNotice() {
        stageModeNotice = nil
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
        voiceAnalysisTask?.cancel()
        voiceAnalysisTask = nil
        directorTask?.cancel()
        directorTask = nil
        holdBoost.reset()
        // 一度も作っていなければ，片付けのためだけに作らない。
        createdGroup?.cleanup()
        players.removeAll()
    }
}

// MARK: - 空間フォーカス（#150）

extension MultiVideoPlayerViewModel {
    /// いま画面に出ているタイルの枠（画面全体を `0...1` × `0...1` とした座標。並びは `players` と同じ）。
    var tileFrames: [CGRect] {
        let count = tileAudio.count
        if let directorLayout {
            return MultiViewStageLayout.directedFrames(count: count, layout: directorLayout)
        }
        return MultiViewStageLayout.gridFrames(rows: MultiPlayerLayout.rows(for: count), count: count)
    }

    func setSpatialFocusEnabled(_ enabled: Bool) {
        guard enabled != isSpatialFocusEnabled else { return }
        isSpatialFocusEnabled = enabled
        if enabled {
            // まだカーソルが乗っていなければ，画面の中央にいるものとして始める。
            updateSpatialMix(cursor: lastNormalizedCursor ?? CGPoint(x: 0.5, y: 0.5))
        } else {
            spatialMix = []
            spatialFocusedIndex = nil
            for index in tileAudio.indices { applyTileAudio(at: index) }
        }
    }

    /// 画面上のカーソル位置（画面全体を `0...1` とした座標）を受け取る。
    /// カーソルが画面から外れても最後の位置を保つ（操作の帯へ動かしたときに音が跳ねないように）。
    func updateSpatialFocus(normalizedCursor: CGPoint) {
        lastNormalizedCursor = normalizedCursor
        guard isSpatialFocusEnabled else { return }
        updateSpatialMix(cursor: normalizedCursor)
    }

    private func updateSpatialMix(cursor: CGPoint) {
        spatialMix = spatialMixer.computeMix(normalizedCursor: cursor, tileFrames: tileFrames)
        let focused = spatialMix.first(where: \.isFocused)?.tileIndex
        if focused != spatialFocusedIndex { spatialFocusedIndex = focused }
        for index in tileAudio.indices { applyTileAudio(at: index) }
    }
}

// MARK: - 声紋レーダー・オートディレクター（#151）

extension MultiVideoPlayerViewModel {
    func setVoiceRadarVisible(_ visible: Bool) {
        isVoiceRadarVisible = visible
        if visible { startVoiceAnalysisIfNeeded() }
    }

    func setAutoDirectorEnabled(_ enabled: Bool) {
        guard enabled != isAutoDirectorEnabled else { return }
        if enabled, isCompareMode {
            setCompareMode(false)
            stageModeNotice = "自動切替にしたので，分割比較をやめました"
        }
        isAutoDirectorEnabled = enabled
        if enabled {
            startVoiceAnalysisIfNeeded()
            director = VoiceprintAutoDirector(initialPlayerIndex: loudestSpeakerIndex() ?? 0)
            setDirectorLayout(director.currentLayout)
            startDirectorLoop()
        } else {
            directorTask?.cancel()
            directorTask = nil
            setDirectorLayout(nil)
        }
    }

    /// 各プレイヤーのいまの再生位置での声の大きさ（dB）。まだ解析していない・再生できない動画は無音とみなす。
    func currentVocalLevels() -> [Double] {
        players.indices.map { index in
            guard vocalEnvelopes.indices.contains(index),
                  createdGroup?.failedPlayerIndices.contains(index) != true else {
                return Double(VocalEnvelope.floorDecibels)
            }
            let time = players[index].currentTime().seconds
            return Double(vocalEnvelopes[index].decibels(at: time) ?? VocalEnvelope.floorDecibels)
        }
    }

    /// 声のレーン 1 本ぶんの高さ（`0...1`）を，共通の時間軸を `columns` 等分して求める。まだ解析していない列は nil。
    /// 音声同期でずらしている動画も，共通の時間軸に合わせて描く。
    func voiceLaneLevels(playerIndex: Int, columns: Int) -> [Float?] {
        guard vocalEnvelopes.indices.contains(playerIndex), columns > 0, commonDuration > 0 else { return [] }
        let envelope = vocalEnvelopes[playerIndex]
        let mappings = createdGroup?.timelineMappings ?? []
        let mapping = mappings.indices.contains(playerIndex) ? mappings[playerIndex] : nil
        let columnDuration = commonDuration / Double(columns)
        return (0..<columns).map { column in
            let start = Double(column) * columnDuration
            let end = start + columnDuration
            let localStart = mapping?.videoTime(forLogicalTime: start) ?? start
            let localEnd = mapping?.videoTime(forLogicalTime: end) ?? end
            guard let peak = envelope.peakDecibels(from: localStart, to: localEnd) else { return nil }
            return Self.laneHeight(decibels: peak)
        }
    }

    /// dB をレーンの高さ（`0...1`）にする。-60dB 以下は 0。
    nonisolated static func laneHeight(decibels: Float) -> Float {
        min(max((decibels + 60) / 60, 0), 1)
    }

    private func loudestSpeakerIndex() -> Int? {
        let levels = currentVocalLevels()
        guard let best = levels.indices.max(by: { levels[$0] < levels[$1] }),
              levels[best] >= director.voiceActivityFloorDB else { return nil }
        return best
    }

    private func startVoiceAnalysisIfNeeded() {
        guard voiceAnalysisTask == nil, vocalEnvelopes.isEmpty, !sourceURLs.isEmpty else { return }
        vocalEnvelopes = Array(repeating: VocalEnvelope(), count: sourceURLs.count)
        isAnalyzingVoice = true
        let urls = sourceURLs
        let sink: @Sendable (Int, Int, [Float]) async -> Void = { [weak self] index, startFrame, values in
            await self?.receiveVocalEnvelope(index: index, startFrame: startFrame, values: values)
        }
        voiceAnalysisTask = Task { [weak self] in
            await Self.analyzeVoices(urls: urls, sink: sink)
            guard let self, !Task.isCancelled else { return }
            self.isAnalyzingVoice = false
        }
    }

    private func receiveVocalEnvelope(index: Int, startFrame: Int, values: [Float]) {
        guard vocalEnvelopes.indices.contains(index) else { return }
        vocalEnvelopes[index].write(values, startingAt: startFrame)
    }

    /// 動画ごとの声の解析を，`maxConcurrentVoiceAnalyses` 本ずつ進める。
    nonisolated private static func analyzeVoices(
        urls: [URL],
        sink: @escaping @Sendable (Int, Int, [Float]) async -> Void
    ) async {
        await withTaskGroup(of: Void.self) { group in
            var next = 0
            while next < min(maxConcurrentVoiceAnalyses, urls.count) {
                let index = next
                group.addTask {
                    await VocalEnvelopeAnalyzer.analyze(url: urls[index]) { startFrame, values in
                        await sink(index, startFrame, values)
                    }
                }
                next += 1
            }
            while await group.next() != nil {
                guard next < urls.count, !Task.isCancelled else { continue }
                let index = next
                group.addTask {
                    await VocalEnvelopeAnalyzer.analyze(url: urls[index]) { startFrame, values in
                        await sink(index, startFrame, values)
                    }
                }
                next += 1
            }
        }
    }

    private func startDirectorLoop() {
        directorTask?.cancel()
        directorTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.directorTickInterval)
                guard !Task.isCancelled, let self else { return }
                self.tickDirector()
            }
        }
    }

    /// 10Hz で呼ぶ。いまの声の大きさをオートディレクターに渡し，選ばれた並びを画面へ出す。
    func tickDirector(timestamp: Double = ProcessInfo.processInfo.systemUptime) {
        guard isAutoDirectorEnabled else { return }
        let frame = VocalEnvelopeFrame(timestamp: timestamp, vocalDecibels: currentVocalLevels())
        setDirectorLayout(director.evaluate(frame: frame))
    }

    private func setDirectorLayout(_ layout: AutoDirectorLayout?) {
        guard layout != directorLayout else { return }
        directorLayout = layout
        // タイルの位置が変わったので，空間フォーカスの定位も測り直す。
        if isSpatialFocusEnabled {
            updateSpatialMix(cursor: lastNormalizedCursor ?? CGPoint(x: 0.5, y: 0.5))
        }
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
