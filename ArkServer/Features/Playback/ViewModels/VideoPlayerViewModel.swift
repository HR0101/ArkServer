import AppKit
import AVKit
import Combine
import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class VideoPlayerViewModel {
    var player: AVPlayer?
    var chapterPoints: [ChapterPoint] = []
    var currentVideo: VideoItem
    var currentTime: Double = 0
    var duration: Double = 1.0
    var isPlaybackPlaying = false
    private(set) var loopAnalysisNotice: String?
    private(set) var isAnalyzingLoopEdges = false

    /// 前後移動の対象となる動画リスト（動画のみ）
    let allVideos: [VideoItem]
    private var pendingInitialStartTime: Double?
    private let dataManager: LibraryViewModel
    /// 視聴位置と再生履歴の保管庫（ブラウザ・iPhone と共有）。
    private let watchState: WatchStateStore
    /// 自動再生・リピート・シャッフル・再生速度。
    let settings: PlaybackSettings
    /// 「◯:◯◯ から再開しました」の一時表示。nil のときは出さない。
    var resumeNotice: String?
    /// 続きから観るときに流す「前回までのあらすじ」(#145)。
    let autoRecap = AutoRecapController()
    /// シークバーに印を付ける盛り上がりの位置（秒）。採用したシーンとストックした場面から作る (#145)。
    private(set) var climaxMarkerSeconds: [Double] = []
    /// いま開いている動画の，採用したシーンとストックした場面。
    @ObservationIgnored private var climaxScenes: [CandidateSegment] = []
    /// シークバーの吸着点（盛り上がり・シーンの頭・章）。
    @ObservationIgnored private var snapAnchors: [MagneticSnapAnchor] = []
    @ObservationIgnored private var snapEngine: MagneticClimaxScrubberEngine?
    /// いま観ている動画がお気に入りか。
    /// ビューは `dataManager` を監視していない（巨大な配列の更新で再描画が走らないよう
    /// ただの let で持っている）ので、表示に要る分だけここへ写しておく。
    private(set) var isCurrentVideoFavorite = false
    /// この動画が持つ音声トラック（2本以上あるときだけ選択 UI を出す）。
    private(set) var audioTracks: [MediaTrackChoice] = []
    /// この動画が持つ字幕トラック。先頭は必ず「オフ」。空なら字幕なし。
    private(set) var subtitleTracks: [MediaTrackChoice] = []
    private(set) var selectedAudioIndex = MediaTrackChoice.offIndex
    private(set) var selectedSubtitleIndex = MediaTrackChoice.offIndex
    /// 動画の隣にある（または手で選んだ）外部の字幕ファイル（.srt / .vtt）。埋め込み字幕とは別に重ねて出す。
    let externalSubtitles = ExternalSubtitleController()
    /// 手元の端末で字幕をタップしたときの A-B ループの区間。nil はループしない（#147）。
    /// 動画を切り替えたら外す。
    private(set) var abLoop: ClosedRange<Double>?
    /// Mac 側の外部字幕の重ね表示を消す（手元の端末で字幕を読むとき。#147）。
    var isSubtitleOverlayHidden = false
    /// 声 / BGM / 環境音のステムミキサーと Living Pause（#144）。
    let stemMix = PlaybackStemMixSession()
    @ObservationIgnored private var chapterGenerationTask: Task<Void, Never>?
    @ObservationIgnored private var playerTimeObserver: Any?
    private weak var observedPlayer: AVPlayer?
    @ObservationIgnored private var monitoredItem: AVPlayerItem?
    private var queuedLoopVideoID: UUID?
    private let loopQueueItemCount = 3
    private let loopForwardBufferDuration: TimeInterval = 3
    @ObservationIgnored private var loopAnalysisTask: Task<Void, Never>?
    private var loopAnalysisVideoID: UUID?
    @ObservationIgnored private var loopAnalysisGeneration = 0
    private var analyzedLoopVideoIDs = Set<UUID>()
    private var loopPlaybackRanges: [UUID: CMTimeRange] = [:]
    @ObservationIgnored private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private var preloadTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var assetCache: [UUID: AVURLAsset] = [:]
    private var isSliderEditing = false
    /// つまみを動かし始めたときの再生位置。離したときに，どこからどこへ移ったかを
    /// 視聴シグナル（#135）と視聴の記録（「飛ばした」「見返した」#143）にする。
    @ObservationIgnored private var sliderEditStartTime: Double?
    @ObservationIgnored private var resumeNoticeTask: Task<Void, Never>?
    @ObservationIgnored private var audibleGroup: AVMediaSelectionGroup?
    @ObservationIgnored private var legibleGroup: AVMediaSelectionGroup?
    @ObservationIgnored private var mediaSelectionTask: Task<Void, Never>?
    /// コントロールセンター表示とメディアキーの受け口。
    private let nowPlaying = NowPlayingCenter()
    /// スペースキー長押しで一時的に速く再生する機能．
    let holdBoost: HoldBoostController
    /// 長押し中だけ使う一時的な速度．`settings.rate`（保存される値）には書き込まない．
    private var rateOverride: Double?
    /// 視聴の記録（長押し早送り・見返し・お気に入りの区間）の保管庫（#143）．アプリで1つを共有する．
    private let heatmapStore: HoldBoostHeatmapStore
    /// 自動テンポ（オートグライド #143 ／ 時間の予算 #149）．
    let adaptiveTempo: AdaptiveTempoController
    /// 自動テンポがいま当てている速度．オフなら nil．`settings.rate`（保存される値）には書き込まない．
    @ObservationIgnored private var tempoRate: Double?
    /// 長押し早送りを始めた動画と位置．離したときに区間として記録する．
    @ObservationIgnored private var holdBoostStart: (videoID: UUID, seconds: Double)?
    /// これより大きく動かしたシークは，内容の好みではなく移動とみなして記録しない（秒）．
    private let engagementSeekLimitSeconds: Double = 120
    /// 再生中にお気に入りへ入れたとき，記録する前後の幅（秒）．
    private let favoriteMarkRadiusSeconds: Double = 5
    /// ピッチを保ったまま速度を変えるアルゴリズム．既定値は OS で変わりうるので，item ごとに明示する．
    /// 自宅の動画は話し声と音楽が混ざるので，音楽でも揺れにくい `.spectral` を使う．
    static let timePitchAlgorithm: AVAudioTimePitchAlgorithm = .spectral
    /// 前回の続きへシークしている最中。この間の再生位置は「まだ移動前の値」なので、
    /// 記録に使うとせっかくの視聴位置を先頭付近で上書きしてしまう。
    private var isRestoringPosition = false
    /// ループ先頭へシークしている間，末尾側の時刻通知で表示位置を戻さないためのフラグ．
    private var isRestartingLoop = false
    /// シャッフル再生の「袋」。まだ流していない動画を混ぜて入れておき、端から取り出す。
    /// 毎回その場で randomElement() を引くと、数本前に観たものがすぐ再来するうえ、
    /// 「全部観たら終わり」を表現できない（袋が空になったかどうかが一巡の合図になる）。
    /// セッション限りの状態なので、UserDefaults へ保存する `PlaybackSettings` には置かない。
    private var shuffleBag: [UUID] = []
    /// 袋を一度でも作ったか。「まだ作っていない」と「使い切った」を区別しないと、
    /// 再生の途中でシャッフルを入れたときに空の袋を「もう全部観た」と誤解して即座に止まる。
    private var isShuffleBagPrepared = false
    /// 実際に再生した順（古い順）。シャッフル中の「前へ」は、リストの並びではなくこちらを遡る。
    private var playedStack: [UUID] = []
    /// プレイヤーを開いている間ずっと張っておく購読。
    /// プレイヤー側の購読（`cancellables`）は動画を切り替えるたびに張り直すので、
    /// 寿命が違うこちらは別に持つ。
    @ObservationIgnored private var sessionObservers = Set<AnyCancellable>()
    private let adjacentPreloadRadius = 4
    /// 遡れる履歴の上限。これより古いところまで戻ることは実際には無い。
    private let maxPlayedStackCount = 100
    /// 切り替えた直後の「準備が整うまで待ってから再生する」処理。
    @ObservationIgnored private var pendingStartTask: Task<Void, Never>?
    /// 連打で追い越された準備が、もう映していない動画の再生を始めてしまわないための世代番号。
    @ObservationIgnored private var playbackStartGeneration = 0
    private let chapterGenerationDelayNanoseconds: UInt64 = 280_000_000
    private let playerTimeObserverInterval: TimeInterval = 0.25
    /// 差し替えた直後にデコードの準備を待つ上限。壊れたファイルを掴んでも
    /// 「次へ送ったのに始まらない」にならないよう、ここを過ぎたら暖めを諦めてそのまま再生する。
    private let playbackStartReadyTimeoutSeconds: TimeInterval = 1.5
    private let playbackStartPollNanoseconds: UInt64 = 20_000_000
    private let defaultDuration: Double = 1.0

    /// 音量とミュート。動画を切り替えても、次にプレイヤーを開いたときも引き継ぐ。
    var volume: Float {
        didSet {
            player?.volume = volume
            UserDefaults.standard.set(Double(volume), forKey: Self.volumeDefaultsKey)
        }
    }
    var isMuted: Bool {
        didSet {
            player?.isMuted = isMuted
            UserDefaults.standard.set(isMuted, forKey: Self.mutedDefaultsKey)
        }
    }

    /// 映像を画面いっぱいに広げる（上下左右は切り落とす）。
    /// レターボックスごと焼き込まれている素材を観るための切り替え。
    var fillsScreen: Bool {
        didSet { UserDefaults.standard.set(fillsScreen, forKey: Self.fillsScreenDefaultsKey) }
    }

    /// 映像面へ渡す収め方。`fillsScreen` の言い換えだが、
    /// レイヤー側が AVFoundation の型しか受け取らないのでここで変換する。
    var videoGravity: AVLayerVideoGravity { fillsScreen ? .resizeAspectFill : .resizeAspect }

    static let volumeDefaultsKey = "player.volume"
    static let mutedDefaultsKey = "player.muted"
    static let fillsScreenDefaultsKey = "player.fillsScreen"

    init(
        videos: [VideoItem],
        currentVideo: VideoItem,
        dataManager: LibraryViewModel,
        watchState: WatchStateStore,
        settings: PlaybackSettings,
        heatmapStore: HoldBoostHeatmapStore,
        initialStartTime: Double? = nil,
        holdBoost: HoldBoostController? = nil
    ) {
        self.pendingInitialStartTime = initialStartTime
        self.allVideos = videos
        self.currentVideo = currentVideo
        self.dataManager = dataManager
        self.watchState = watchState
        self.settings = settings
        // デフォルト引数は非分離の文脈で評価されるので，MainActor の型はここで作る．
        self.holdBoost = holdBoost ?? HoldBoostController()
        self.heatmapStore = heatmapStore
        self.adaptiveTempo = AdaptiveTempoController(
            heatmapStore: heatmapStore,
            cache: TempoAnalysisCache(directoryURL: dataManager.appRootURL.appendingPathComponent("TempoAnalysis"))
        )
        // 未設定なら最大音量から始める（bool/double の既定値 0 をそのまま使うと無音になる）。
        let storedVolume = UserDefaults.standard.object(forKey: Self.volumeDefaultsKey) as? Double
        self.volume = Float(storedVolume ?? 1.0)
        self.isMuted = UserDefaults.standard.bool(forKey: Self.mutedDefaultsKey)
        // 未設定なら従来どおり全体が収まる表示。
        self.fillsScreen = UserDefaults.standard.bool(forKey: Self.fillsScreenDefaultsKey)
        self.holdBoost.player = self
        // 外部字幕（ExternalSubtitleController）は @Observable なので，画面が読んだ項目だけが追跡される。
        // 以前のように，このモデル全体の変更として送り直す必要はない（#109）。
    }

    func setupPlayer() {
        guard player == nil else { return }
        guard let item = playerItem(for: currentVideo) else {
            self.player = nil
            return
        }
        // View 更新中に @Published を変更しないよう次のループで実行する
        Task { @MainActor in
            let newPlayer = AVQueuePlayer(items: [item])
            newPlayer.automaticallyWaitsToMinimizeStalling = false
            // 終端で映像面を消さず，先頭フレームの準備中も最後のフレームを保持する．
            newPlayer.actionAtItemEnd = .none
            // didSet は init 中に走らないので、プレイヤー生成時に現在値を当て直す。
            newPlayer.volume = self.volume
            newPlayer.isMuted = self.isMuted
            // play() が使う速度。rate に直接入れると一時停止中でも再生が始まってしまう。
            newPlayer.defaultRate = Float(self.effectiveRate)
            self.player = newPlayer
            self.stemMix.bind(player: newPlayer)
            self.configurePlaybackMonitoring(for: newPlayer)
            self.observeSessionState()
            self.startWatching(self.currentVideo, on: newPlayer)
            self.activateNowPlaying()
            // 1本目も同じ順序で始める。開いた直後の頭が引っかかるのは切り替え時と同じ理由。
            self.startPlaybackWhenReady(on: newPlayer, item: item)
            self.preloadNearbyAssets(around: self.currentVideo)
            self.generateChapterPoints()
        }
    }

    private func generateChapterPoints() {
        chapterGenerationTask?.cancel()
        chapterGenerationTask = Task {
            let targetID = currentVideo.id
            guard let targetAsset = player?.currentItem?.asset else { return }
            chapterPoints.removeAll()

            try? await Task.sleep(nanoseconds: chapterGenerationDelayNanoseconds)
            if Task.isCancelled || currentVideo.id != targetID { return }

            guard let asset = player?.currentItem?.asset,
                  asset === targetAsset,
                  let duration = try? await asset.load(.duration) else { return }

            for i in 0..<10 {
                if Task.isCancelled || currentVideo.id != targetID { return }
                let percentage = Double(i) / 10.0
                let timeInSeconds = duration.seconds * percentage
                guard timeInSeconds.isFinite else { continue }
                let time = CMTime(seconds: timeInSeconds, preferredTimescale: 600)

                let cgImage = await PlayerThumbnailGenerator.generateLiveThumbnail(for: asset, at: time)
                let chapterPoint = ChapterPoint(
                    percentage: percentage,
                    time: time,
                    thumbnail: cgImage != nil ? Image(nsImage: NSImage(cgImage: cgImage!, size: .zero)) : nil
                )
                if Task.isCancelled || currentVideo.id != targetID { return }
                self.chapterPoints.append(chapterPoint)
                self.chapterPoints.sort { $0.percentage < $1.percentage }
            }
            // 章が揃ったら吸着点に加える。
            self.rebuildSnapAnchors()
        }
    }

    func cleanup() {
        // 長押しの途中で閉じても，次に開いたときへ一時的な速度を持ち越さない．
        holdBoost.reset()
        rateOverride = nil
        holdBoostStart = nil
        adaptiveTempo.reset()
        tempoRate = nil
        commitProgress()
        nowPlaying.deactivate()
        mediaSelectionTask?.cancel()
        externalSubtitles.reset()
        abLoop = nil
        resumeNoticeTask?.cancel()
        resumeNotice = nil
        autoRecap.cancel()
        chapterGenerationTask?.cancel()
        cancelLoopBlackFrameAnalysis()
        analyzedLoopVideoIDs.removeAll()
        loopPlaybackRanges.removeAll()
        cancelPendingPlaybackStart()
        if let observer = playerTimeObserver, let observedPlayer {
            observedPlayer.removeTimeObserver(observer)
        }
        playerTimeObserver = nil
        observedPlayer = nil
        cancellables.removeAll()
        sessionObservers.removeAll()
        shuffleBag.removeAll()
        isShuffleBagPrepared = false
        playedStack.removeAll()
        preloadTasks.values.forEach { $0.cancel() }
        preloadTasks.removeAll()
        assetCache.removeAll()
        player?.pause()
        stemMix.unbind()
        clearLoopQueue()
        player = nil
        monitoredItem = nil
        currentTime = 0
        duration = defaultDuration
        isPlaybackPlaying = false
        isRestartingLoop = false
    }

    func seek(by seconds: Double) {
        guard let player else { return }
        // あらすじの途中なら，あらすじの位置ではなく続きの位置から動かす。
        let baseSeconds = autoRecap.resumeSeconds ?? player.currentTime().seconds
        guard baseSeconds.isFinite else { return }
        recordSeekEngagement(from: baseSeconds, to: baseSeconds + seconds)
        seek(toSeconds: baseSeconds + seconds)
        recordSeekSignal(from: baseSeconds, to: currentTime)
    }

    /// 利用者が戻って見直した・先へ飛ばした区間を，おまかせリミックスの学習用に記録する (#135)。
    /// 動画ごとに記録するので，別の動画のシグナルとは混ざらない。
    private func recordSeekSignal(from: Double, to: Double) {
        guard let event = WatchBehaviorSignalDetector.event(
            videoID: currentVideo.id, seekFrom: from, to: to, duration: duration
        ) else { return }
        WatchBehaviorStore.record(event)
    }

    func seek(toPercentage percentage: Double) {
        guard let player = player, let duration = player.currentItem?.duration, duration.seconds > 0 else { return }
        seek(toSeconds: duration.seconds * percentage)
    }

    func seekToRandomTime() {
        guard let player = player, let duration = player.currentItem?.duration, duration.seconds > 0 else { return }
        seek(toSeconds: Double.random(in: 0..<duration.seconds))
    }

    func playPause() {
        guard let player = player else { return }
        if player.rate == 0 {
            player.play()
            isPlaybackPlaying = true
            refreshNowPlaying()
        } else {
            // 準備待ちの直後に Space を2回叩かれた場合でも、止めたまま保つ。
            cancelPendingPlaybackStart()
            isRestartingLoop = false
            player.pause()
            isPlaybackPlaying = false
            commitProgress()
            notifyHoldBoostOfExternalPause()
        }
    }

    func play() {
        guard let player, player.rate == 0 else { return }
        player.play()
        isPlaybackPlaying = true
        refreshNowPlaying()
    }

    func pause() {
        // 準備待ちの最中は rate が 0 なので guard に弾かれる。その前に待ちを畳まないと、
        // リモート操作やメディアキーで止めたのに暖め終わった瞬間に走り出す。
        cancelPendingPlaybackStart()
        guard let player, player.rate != 0 else { return }
        isRestartingLoop = false
        player.pause()
        isPlaybackPlaying = false
        commitProgress()
        notifyHoldBoostOfExternalPause()
    }

    /// 長押し中にメディアキーや再生ボタンで止められたら，一時的な速度をやめて一時停止のまま保つ．
    private func notifyHoldBoostOfExternalPause() {
        guard rateOverride != nil else { return }
        holdBoost.interrupt(.playbackPausedExternally)
    }

    /// 位置を確定させ、一覧の視聴済みバーにも反映させる。
    /// 一時停止・動画の切り替え・プレイヤーを閉じた時など区切りの良い所でだけ呼ぶ。
    private func commitProgress() {
        recordCurrentProgress(force: true)
        watchState.publishPendingChanges()
        refreshNowPlaying()
    }

    func playbackSliderEditingChanged(isEditing: Bool) {
        isSliderEditing = isEditing
        guard !isEditing else {
            if sliderEditStartTime == nil { sliderEditStartTime = currentTime }
            return
        }
        seek(toSeconds: currentTime)
        if let start = sliderEditStartTime {
            recordSeekEngagement(from: start, to: currentTime)
            recordSeekSignal(from: start, to: currentTime)
        }
        sliderEditStartTime = nil
    }

    // MARK: - 盛り上がりへの吸着と前回までのあらすじ (#145)

    /// シークバーを動かしたときの位置。盛り上がり・シーンの頭・章の近くなら吸い付かせ，
    /// 吸い付いた瞬間にトラックパッドを鳴らす。`trackWidth` はシークバーの幅（ポイント）。
    func setScrubPosition(_ rawSeconds: Double, trackWidth: Double) {
        let radius = MagneticClimaxScrubberEngine.snapRadiusSeconds(durationSeconds: duration, trackWidth: trackWidth)
        guard ClimaxRecapSettings().isSnapEnabled, !snapAnchors.isEmpty, radius > 0 else {
            currentTime = rawSeconds
            return
        }
        // 幅が変わったら作り直す（同じ幅なら，続けて同じ点に吸い付いている間は鳴らさないよう使い回す）。
        if snapEngine == nil || abs((snapEngine?.snapRadiusSeconds ?? 0) - radius) > radius * 0.25 {
            snapEngine = MagneticClimaxScrubberEngine(anchors: snapAnchors, snapRadiusSeconds: radius)
        }
        guard var engine = snapEngine else { return }
        let resolution = engine.resolveScrub(rawSeconds: rawSeconds, durationSeconds: duration)
        snapEngine = engine
        currentTime = resolution.resolvedSeconds
        if resolution.shouldTriggerHaptic { ClimaxSnapFeedback.perform() }
    }

    /// あらすじを飛ばして，すぐ続きから観る。
    func skipAutoRecap() {
        autoRecap.skip()
    }

    /// 開いた動画の採用シーン・ストックした場面を読み直す。
    private func loadClimaxScenes(for video: VideoItem) {
        climaxScenes = dataManager.fileURL(for: video).map { ClimaxSceneLoader.scenes(for: $0) } ?? []
        climaxMarkerSeconds = ClimaxAnchorBuilder.anchors(
            scenes: climaxScenes, chapterSeconds: [], durationSeconds: video.duration
        ).filter { $0.kind == .climaxPeak }.map(\.timestamp)
        // この時点の章はまだ前の動画のもの（作り直しは後から届く）なので入れない。
        rebuildSnapAnchors(includesChapters: false)
    }

    private func rebuildSnapAnchors(includesChapters: Bool = true) {
        let chapterSeconds = includesChapters ? chapterPoints.map { CMTimeGetSeconds($0.time) } : []
        snapAnchors = ClimaxAnchorBuilder.anchors(
            scenes: climaxScenes, chapterSeconds: chapterSeconds, durationSeconds: effectiveDuration
        )
        snapEngine = nil
    }

    /// 続きから観るときのあらすじ。設定がオフ，前回からあまり空いていない，材料が無いときは nil。
    private func makeRecapPlan(for video: VideoItem, resume: Double, lastWatchedAt: Date?) -> AutoRecapPlan? {
        guard ClimaxRecapSettings().isRecapEnabled,
              ClimaxRecapSettings.shouldOfferRecap(lastWatchedAt: lastWatchedAt) else { return nil }
        // ネタバレしないよう，続きの位置より前で終わる場面だけを使う（`AutoRecapPlanner` が切り詰める）。
        return AutoRecapPlanner.buildPlan(
            highlights: ClimaxAnchorBuilder.recapHighlights(scenes: climaxScenes),
            lastWatchedPosition: resume
        ).map(ClimaxAnchorBuilder.mergingOverlaps)
    }

    /// 再生する動画を差し替える。
    /// `recordsPlayedStack` は「前へ」で戻ってきた時だけ false にする
    /// （戻った先をもう一度履歴に積むと、← を押し続けても同じ2本を往復してしまう）。
    /// 差し替えられたら true。読めないファイル（外付けを抜いた、名前を変えた等）では false を返す。
    /// 袋や履歴を先に動かしてから失敗すると辻褄が合わなくなるので、呼び出し側が戻せるようにしてある。
    @discardableResult
    private func changeVideo(to newVideo: VideoItem, recordsPlayedStack: Bool = true) -> Bool {
        guard let newItem = playerItem(for: newVideo) else { return false }
        // 別の動画へ移るので長押しを終える．速度は通常の値で新しい動画を始める．
        holdBoost.interrupt(.mediaChanged)
        cancelLoopBlackFrameAnalysis()
        isRestartingLoop = false
        // 自動テンポの速度は動画ごとに決め直す．新しい動画は通常の速度から追従を始める．
        tempoRate = nil
        // 切り替える前に、いま観ていた動画の位置を確定させる。
        commitProgress()
        if recordsPlayedStack, newVideo.id != currentVideo.id {
            playedStack.append(currentVideo.id)
            if playedStack.count > maxPlayedStackCount { playedStack.removeFirst() }
        }
        // 実際に流したものは袋から必ず抜く。手動で飛んだ動画が袋に残っていると、
        // そのあとの自動再生がもう一度同じものを選んでしまう。
        shuffleBag.removeAll { $0 == newVideo.id }
        self.currentVideo = newVideo
        self.currentTime = 0
        self.duration = defaultDuration
        self.isSliderEditing = false
        clearLoopQueue()
        self.player?.replaceCurrentItem(with: newItem)
        if let player {
            // 再開位置のシークを先に出してから準備待ちへ入る。順序が逆だと
            // 暖めている最中にシークが割り込み、preroll が毎回無駄になる。
            startWatching(newVideo, on: player)
            startPlaybackWhenReady(on: player, item: newItem)
        }
        preloadNearbyAssets(around: newVideo)
        generateChapterPoints()
        return true
    }

    /// 差し替えた item が再生可能になり、デコードが暖まってから再生を始める。
    ///
    /// `replaceCurrentItem` の直後に `play()` すると、先頭フレームが揃う前に走り出すので
    /// 自動再生で次へ送った瞬間に画が引っかかる（`preferredForwardBufferDuration` が 1 秒しかなく、
    /// `preloadNearbyAssets` が先読みしているのも `.isPlayable` と `.duration` だけで、
    /// デコーダのバッファは冷たいまま）。同時再生の `SynchronizedPlayerGroup` が使っている
    /// 「再生可能になるまで待つ → preroll → 開始」という順序をここでも踏む。
    private func startPlaybackWhenReady(on player: AVPlayer, item: AVPlayerItem) {
        // 次へ次へと連打されたときは、最後の1本だけが走り出せばよい。追い越された準備が
        // 後から完了しても、世代番号が合わないので再生を始めない。
        pendingStartTask?.cancel()
        playbackStartGeneration &+= 1
        let generation = playbackStartGeneration
        let deadline = Date().addingTimeInterval(playbackStartReadyTimeoutSeconds)
        let pollNanoseconds = playbackStartPollNanoseconds
        // 走らせたまま準備すると、暖め終わる前に AVPlayer が自分で新しい item を流し始めて
        // preroll が無駄になる（rate は item を差し替えても引き継がれる）。
        player.pause()

        pendingStartTask = Task { @MainActor [weak self, weak player] in
            var canWarmUp = false
            while Date() < deadline {
                guard let self, self.playbackStartGeneration == generation,
                      let player, player.currentItem === item else { return }
                // 再開位置へのシークが走っている間に preroll すると必ず割り込まれて false が返る。
                // `isRestoringPosition` はそのシークが片付いたかどうかの目印なので、これが開くまで待つ。
                if item.status == .readyToPlay, !self.isRestoringPosition {
                    canWarmUp = true
                    break
                }
                // 読めないファイルをいくら待っても readyToPlay にはならない。暖めずに先へ進む。
                if item.status == .failed { break }
                try? await Task.sleep(nanoseconds: pollNanoseconds)
                if Task.isCancelled { return }
            }

            guard let self, !Task.isCancelled,
                  self.playbackStartGeneration == generation,
                  let player, self.player === player,
                  player.currentItem === item else { return }

            // 速度は待ち始めた時点ではなく**ここで**読む。待っている間は player.rate が 0 なので
            // applyRate() が生の rate を書き換えられず、開始時に古い値を入れると
            // 画面の「1.25×」表示と実際の速度が食い違ったまま残る。
            let playbackRate = Float(self.effectiveRate)

            if canWarmUp {
                // preroll はシークに割り込まれると false を返す。ここは普段からシークと重なる
                // 場所なので、結果は「暖まるのを待つ」ためだけに使い、成否で分岐しない。
                // 失敗を理由に止めてしまうと「次へ送ったのに何も起きない」になる。
                _ = await player.preroll(atRate: playbackRate)
                guard !Task.isCancelled,
                      self.playbackStartGeneration == generation,
                      self.player === player,
                      player.currentItem === item else { return }
            }
            player.playImmediately(atRate: playbackRate)
            self.isPlaybackPlaying = true
            self.refreshNowPlaying()
        }
    }

    /// 準備待ちの取り消し。待っている間に止めたのに、暖め終わってから走り出すのを防ぐ。
    private func cancelPendingPlaybackStart() {
        playbackStartGeneration &+= 1
        pendingStartTask?.cancel()
        pendingStartTask = nil
    }

    // MARK: - 字幕・音声トラック

    /// 音声・字幕トラック1件分。`AVMediaSelectionOption` をそのまま SwiftUI へ渡すと
    /// Identifiable/Hashable が扱いづらいので、グループ内の位置だけを持ち回る。
    struct MediaTrackChoice: Identifiable, Hashable {
        /// `AVMediaSelectionGroup.options` のインデックス。`offIndex` は「オフ」。
        let index: Int
        let displayName: String

        static let offIndex = -1
        var id: Int { index }
    }

    /// いま鳴っている item から選択肢を読み直す。読み込みは非同期なので、
    /// 戻ってきた時点で対象がまだ同じかを必ず確かめる。
    private func reloadMediaSelections(for video: VideoItem) {
        mediaSelectionTask?.cancel()
        audibleGroup = nil
        legibleGroup = nil
        audioTracks = []
        subtitleTracks = []
        selectedAudioIndex = MediaTrackChoice.offIndex
        selectedSubtitleIndex = MediaTrackChoice.offIndex

        guard let item = player?.currentItem else { return }
        let asset = item.asset
        let targetID = video.id

        mediaSelectionTask = Task { [weak self] in
            let audible = try? await asset.loadMediaSelectionGroup(for: .audible)
            let legible = try? await asset.loadMediaSelectionGroup(for: .legible)
            guard !Task.isCancelled else { return }
            guard let self, self.currentVideo.id == targetID, self.player?.currentItem === item else { return }
            self.applyMediaSelectionGroups(audible: audible, legible: legible, in: item)
        }
    }

    private func applyMediaSelectionGroups(
        audible: AVMediaSelectionGroup?,
        legible: AVMediaSelectionGroup?,
        in item: AVPlayerItem
    ) {
        audibleGroup = audible
        legibleGroup = legible

        // 音声に「オフ」は出さない（消したいならミュートを使う）。
        audioTracks = (audible?.options ?? []).enumerated().map { offset, option in
            MediaTrackChoice(index: offset, displayName: Self.trackName(option, fallbackIndex: offset))
        }

        let legibleOptions = legible?.options ?? []
        subtitleTracks = legibleOptions.isEmpty ? [] : [
            MediaTrackChoice(index: MediaTrackChoice.offIndex, displayName: "オフ")
        ] + legibleOptions.enumerated().map { offset, option in
            MediaTrackChoice(index: offset, displayName: Self.trackName(option, fallbackIndex: offset))
        }

        let selection = item.currentMediaSelection
        selectedAudioIndex = audible
            .flatMap { group in selection.selectedMediaOption(in: group).flatMap(group.options.firstIndex(of:)) }
            ?? (audioTracks.isEmpty ? MediaTrackChoice.offIndex : 0)
        selectedSubtitleIndex = legible
            .flatMap { group in selection.selectedMediaOption(in: group).flatMap(group.options.firstIndex(of:)) }
            ?? MediaTrackChoice.offIndex
        updateLoopQueue()
    }

    private static func trackName(_ option: AVMediaSelectionOption, fallbackIndex: Int) -> String {
        let name = option.displayName
        return name.isEmpty ? "トラック \(fallbackIndex + 1)" : name
    }

    func selectAudioTrack(index: Int) {
        guard let group = audibleGroup, let item = player?.currentItem,
              group.options.indices.contains(index) else { return }
        item.select(group.options[index], in: group)
        selectedAudioIndex = index
        updateLoopQueue()
    }

    func selectSubtitleTrack(index: Int) {
        guard let group = legibleGroup, let item = player?.currentItem else { return }
        if index == MediaTrackChoice.offIndex {
            // グループが空選択を許さない場合、この指示は無視される（字幕を消せない動画がある）。
            item.select(nil, in: group)
        } else if group.options.indices.contains(index) {
            item.select(group.options[index], in: group)
        } else {
            return
        }
        selectedSubtitleIndex = index
        updateLoopQueue()
    }

    // MARK: - コントロールセンター表示とメディアキー

    private func activateNowPlaying() {
        nowPlaying.activate(
            handlers: NowPlayingCenter.Handlers(
                play: { [weak self] in self?.play() },
                pause: { [weak self] in self?.pause() },
                toggle: { [weak self] in self?.playPause() },
                next: { [weak self] in self?.playNextVideo() },
                previous: { [weak self] in self?.playPreviousVideo() },
                seek: { [weak self] seconds in self?.seek(toSeconds: seconds) },
                skip: { [weak self] seconds in self?.seek(by: seconds) }
            )
        )
    }

    /// 再生・一時停止・シーク・動画の切り替えといった節目で呼ぶ
    /// （経過時間はシステムが再生速度から補間するので、毎秒は要らない）。
    private func refreshNowPlaying() {
        nowPlaying.update(
            title: (currentVideo.originalFilename as NSString).deletingPathExtension,
            duration: effectiveDuration,
            elapsed: currentTime,
            // 長押し中は実際の速度を渡す．渡さないとコントロールセンターの経過時間がずれていく．
            rate: isPlaybackPlaying ? effectiveRate : 0,
            artworkURL: dataManager.thumbnailStorageURL
                .appendingPathComponent(currentVideo.id.uuidString)
                .appendingPathExtension("jpg")
        )
    }

    // MARK: - 終端の処理（自動再生・リピート・シャッフル）

    /// 最後まで再生し終わったときの分岐。
    /// 「自動再生」が次へ進むかどうかの親スイッチで、「リストをリピート」は
    /// その上で末尾を先頭へ折り返すかを決める。1本リピートだけは進む話ではないので常に効く。
    private func handlePlaybackEnded() {
        // A-B ループの終わりが動画の終わりと重なるときは，次へ進まずループの始まりへ戻す（#147）．
        if let abLoop {
            seek(toSeconds: abLoop.lowerBound)
            player?.play()
            isPlaybackPlaying = true
            return
        }
        // 次の周回が予約済みなら，シークを挟まずキューの自動切り替えに任せる．
        if queuedLoopVideoID == currentVideo.id,
           let queuePlayer = player as? AVQueuePlayer,
           queuePlayer.items().count > 1 {
            return
        }
        // 最後まで観たので視聴位置は捨てる（次に開いたら頭から）。
        watchState.markFinished(videoID: currentVideo.id)
        watchState.publishPendingChanges()

        if settings.repeatMode == .one {
            restartCurrentVideoSmoothly()
            return
        }

        guard settings.autoPlayNext, let next = nextVideoForAutoPlay() else {
            player?.pause()
            isPlaybackPlaying = false
            // 最後まで再生して止まったので，長押しの一時的な速度もやめる．
            holdBoost.interrupt(.mediaChanged)
            return
        }
        if next.id == currentVideo.id {
            restartCurrentVideoSmoothly()
            return
        }
        changeVideo(to: next)
    }

    /// 終端のフレームを表示したまま先頭へ移動し，シーク完了後に再生を再開する．
    private func restartCurrentVideoSmoothly() {
        guard let player, let currentItem = player.currentItem else { return }
        let startTime = activeLoopPlaybackRange?.start ?? .zero
        currentTime = startTime.seconds
        isRestartingLoop = true
        refreshNowPlaying()

        player.seek(
            to: startTime,
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self, weak player] finished in
            Task { @MainActor [weak self, weak player] in
                guard let self else { return }
                guard self.isRestartingLoop else { return }
                self.isRestartingLoop = false
                guard finished,
                      let player,
                      self.player === player,
                      player.currentItem === currentItem else { return }
                // 速度はシークが終わった**ここで**読む．ループで先頭へ戻っても長押しは続けるので，
                // シーク中に長押しが始まったり終わったりしても，その時点の速度で再開できる．
                player.playImmediately(atRate: Float(self.effectiveRate))
                self.isPlaybackPlaying = true
                self.refreshNowPlaying()
            }
        }
    }

    /// 自動再生で次に流す動画。無ければ nil（＝その場で止まる）。
    /// シャッフル中は袋から1本取り出すので、**呼ぶと袋が減る**。
    /// 減らさずに「次があるか」だけ知りたいときは `hasNextVideo` を使う。
    private func nextVideoForAutoPlay() -> VideoItem? {
        guard allVideos.count > 1 else {
            return settings.repeatMode == .all ? currentVideo : nil
        }
        if settings.isShuffleEnabled {
            return takeNextShuffledVideo()
        }
        guard let index = allVideos.firstIndex(of: currentVideo) else { return allVideos.first }
        let nextIndex = index + 1
        if allVideos.indices.contains(nextIndex) { return allVideos[nextIndex] }
        return settings.repeatMode == .all ? allVideos.first : nil
    }

    /// 次に流せる動画があるか。ボタンの活性判定はビューの描画中に何度も読まれるので、
    /// 袋を減らさずに答える必要がある（`nextVideoForAutoPlay()` は取り出してしまう）。
    /// 判断の中身は `nextVideoForAutoPlay()` と必ず揃えること。ここがズレると
    /// 「ボタンは灰色なのに自動再生は次へ進む」が復活する。
    private var hasNextVideo: Bool {
        guard allVideos.count > 1 else { return settings.repeatMode == .all }
        if settings.isShuffleEnabled {
            // 袋を作る前＝まだ一巡していないので必ず次がある。
            // 使い切った後に続くのは、リストをリピートする時だけ。
            return !isShuffleBagPrepared || !shuffleBag.isEmpty || settings.repeatMode == .all
        }
        guard let index = allVideos.firstIndex(of: currentVideo) else { return true }
        return allVideos.indices.contains(index + 1) || settings.repeatMode == .all
    }

    /// 袋から次の1本を取り出す。袋が空になったのは「リストを一巡した」ということなので、
    /// 折り返すのは `リストをリピート` の時だけ。リピートなしのシャッフルは
    /// 全部流し終えたら止まるのが正しい（以前はここで無条件に抽選し続けていた）。
    private func takeNextShuffledVideo() -> VideoItem? {
        if !isShuffleBagPrepared {
            refillShuffleBag()
        } else if shuffleBag.isEmpty {
            guard settings.repeatMode == .all else { return nil }
            refillShuffleBag()
        }

        let itemByID = Dictionary(
            allVideos.lazy.map { ($0.id, $0) },
            uniquingKeysWith: { current, _ in current }
        )
        // 袋を作った後にリストから消えた動画は読み飛ばす。
        while let id = shuffleBag.popLast() {
            if let item = itemByID[id], item.id != currentVideo.id { return item }
        }
        return nil
    }

    /// 袋を詰め直す。いま流している動画は入れない（次の1本として選ばれてしまう）。
    private func refillShuffleBag() {
        let currentID = currentVideo.id
        shuffleBag = allVideos.lazy.map(\.id).filter { $0 != currentID }.shuffled()
        isShuffleBagPrepared = true
    }

    /// プレイヤーを開いている間ずっと見ておくもの。
    private func observeSessionState() {
        sessionObservers.removeAll()

        // PlaybackSettings は @Observable（#109）。@Published の購読と同じく，見張り始めに 1 回，
        // その後は変わるたびに（書き換わったあとで）呼ぶ。
        let settings = settings
        ObservationChangeWatcher.watch {
            _ = settings.repeatMode
            _ = settings.autoPlayNext
        } onChange: { [weak self] in
            self?.updateLoopQueue()
            self?.skipBlackLoopEdgesIfNeeded()
        }
        .store(in: &sessionObservers)

        // シャッフルを入れ直したら袋を作り直す。使いかけの袋を持ち越すと、
        // 入れ直した直後に「もう全部観た」と誤解して自動再生が止まる。
        // 見張り始めた時点で1回呼ばれるので、再生開始時にシャッフルが入っていればここで袋が用意される。
        // 同じ値の書き込みでは作り直さない（以前の `removeDuplicates` と同じ）。
        var lastShuffleState: Bool?
        ObservationChangeWatcher.watch {
            _ = settings.isShuffleEnabled
        } onChange: { [weak self] in
            guard let self else { return }
            let isEnabled = settings.isShuffleEnabled
            guard isEnabled != lastShuffleState else { return }
            lastShuffleState = isEnabled
            self.shuffleBag.removeAll()
            self.isShuffleBagPrepared = false
            if isEnabled { self.refillShuffleBag() }
        }
        .store(in: &sessionObservers)

        // iPhone やブラウザでお気に入りを付け外しすると、`/sync` の通知を受けて
        // ライブラリ側が書き換わる。その時に再生画面の表示も追従させる。
        // WatchStateStore は @Observable（#109）。見張り始めに 1 回，その後はお気に入りが変わるたびに呼ぶ。
        let watchState = watchState
        ObservationChangeWatcher.watch {
            _ = watchState.favorites
        } onChange: { [weak self] in
            self?.refreshFavoriteState()
        }
        .store(in: &sessionObservers)
    }

    // MARK: - 音量・ミュート

    /// 音量を1段変える。全画面再生中はメニューバーもウィンドウのツールバーも出ないので、
    /// キーで触れないと右上へカーソルを運ぶしかない。
    func adjustVolume(by delta: Float) {
        let updated = min(max(volume + delta, 0), 1)
        // 音を上げたのに無音のままだと操作が効いていないように見えるので、ミュートは解く。
        if isMuted, delta > 0 { isMuted = false }
        guard abs(updated - volume) > 0.0001 else { return }
        volume = updated
    }

    func toggleMute() { isMuted.toggle() }

    // MARK: - 映像の収め方

    func toggleFillsScreen() { fillsScreen.toggle() }

    // MARK: - コマ送り

    /// 1コマ進める／戻す。コマ送りは止めて確かめるための操作なので、まず止める。
    ///
    /// `isPlaybackPlaying` で分岐させないこと。切り替え直後の準備待ち（`startPlaybackWhenReady`）は
    /// まだ rate が 0 なのでここが false になり、分岐させると待ちが畳まれないまま
    /// コマを送った直後に再生が走り出す。`pause()` は待ちを畳んでから
    /// 実際に止まっているかを見るので、そのまま呼んで構わない。
    func stepFrame(by count: Int) {
        guard count != 0, let item = player?.currentItem else { return }
        pause()
        guard count > 0 ? item.canStepForward : item.canStepBackward else { return }
        item.step(byCount: count)
        // step 直後は currentTime がまだ動いていないことがあるので、次のループで表示を合わせる。
        Task { @MainActor [weak self] in
            guard let self, let item = self.player?.currentItem else { return }
            let seconds = item.currentTime().seconds
            guard seconds.isFinite else { return }
            self.currentTime = min(max(seconds, 0), self.duration)
            self.recordCurrentProgress(force: true)
            self.refreshNowPlaying()
        }
    }

    // MARK: - お気に入り

    /// 観ている最中に付け外しする。一覧側と同じ `LibraryViewModel.toggleFavorite` を通し、
    /// 書き込み先は置き場(`WatchStateStore`、iPhone・ブラウザと共有)ひとつだけ。
    func toggleCurrentVideoFavorite() {
        dataManager.toggleFavorite(videoIDs: [currentVideo.id])
        refreshFavoriteState()
        // 観ている最中にお気に入りへ入れたら，その前後を「よく見る区間」として記録する（#143）．
        if isCurrentVideoFavorite {
            recordEngagement(
                .favoriteMark,
                from: currentTime - favoriteMarkRadiusSeconds,
                to: currentTime + favoriteMarkRadiusSeconds
            )
        }
    }

    /// 置き場(`WatchStateStore`)を正として読み直す。
    private func refreshFavoriteState() {
        isCurrentVideoFavorite = watchState.isFavorite(currentVideo.id)
    }

    // MARK: - 再生速度

    /// 速度を変える。一時停止中は次に再生した時から効かせる（勝手に再生を始めない）。
    func applyRate(_ rate: Double) {
        settings.rate = PlaybackSettings.normalizedRate(rate)
        // 手で速度を選んだら，自動テンポより利用者の操作を優先して止める（#143）．
        if adaptiveTempo.isActive {
            adaptiveTempo.setMode(.off)
            tempoRate = nil
            showNotice("速度を選んだので自動テンポを止めました")
        }
        guard let player else { return }
        // 長押し中は選ばれた値を戻り先にするだけで，離すまで一時的な速度を続ける．
        guard rateOverride == nil else {
            refreshNowPlaying()
            return
        }
        player.defaultRate = Float(settings.rate)
        if player.rate != 0 { player.rate = Float(settings.rate) }
        refreshNowPlaying()
    }

    func stepRate(by steps: Int) {
        settings.stepRate(by: steps)
        applyRate(settings.rate)
    }

    /// 実際に再生へ使う速度．長押し中は一時的な速度，自動テンポ中はその速度，それ以外はユーザーが選んだ速度．
    var effectiveRate: Double { rateOverride ?? baseRate }

    /// 長押しを離したときに戻る速度．自動テンポ中はその速度．
    private var baseRate: Double { tempoRate ?? settings.rate }

    // MARK: - 視聴位置と再生履歴

    /// 履歴に積み、前回の続きがあればそこへ飛ばす。
    private func startWatching(_ video: VideoItem, on player: AVPlayer) {
        // A-B ループは動画ごとのもの。別の動画へ持ち越さない（#147）。
        abLoop = nil
        autoRecap.cancel()
        // 履歴に積む前に，前回いつまで観ていたかを控える（あらすじを流すかの判断に使う）。
        let lastWatchedAt = watchState.progressRecordedAt(for: video.id)
        loadClimaxScenes(for: video)
        watchState.recordHistory(videoID: video.id)
        reloadMediaSelections(for: video)
        // 取り込み時にコピーした動画には元のフォルダが無いので，隣の字幕は探さない（手で選べる）。
        externalSubtitles.prepare(
            for: video,
            siblingVideoURL: video.externalFilePath.map { URL(fileURLWithPath: $0) }
        )
        refreshFavoriteState()
        refreshNowPlaying()
        adaptiveTempo.prepare(
            videoID: video.id,
            durationSeconds: video.duration,
            fileURL: dataManager.fileURL(for: video)
        )

        // 位置を指定して開いたとき（続きからではない）は，あらすじを流さない。
        let isExplicitStart = pendingInitialStartTime != nil
        let savedResume = pendingInitialStartTime ?? watchState.resumeSeconds(for: video.id, duration: video.duration)
        pendingInitialStartTime = nil
        let resume: Double?
        if let range = activeLoopPlaybackRange {
            let requested = savedResume ?? 0
            resume = requested >= range.end.seconds ? range.start.seconds : max(requested, range.start.seconds)
        } else {
            resume = savedResume
        }
        guard let resume, resume > 0 else {
            // 続きのない動画へ移ったら、前の動画のシークを待っていた蓋をここで外す。
            // 前の seek 完了は動画 ID で弾かれるため、ここで外さないと開かずじまいになり、
            // 時刻通知が素通しされて再生位置がまったく進まなくなる。
            isRestoringPosition = false
            resumeNotice = nil
            return
        }
        // 続きから観るとき，しばらく空いていたら先に「前回までのあらすじ」を流す (#145)。
        // ループ再生の区間指定中は区間の外へ出られないので流さない。
        let recapPlan = (savedResume != nil && !isExplicitStart && activeLoopPlaybackRange == nil)
            ? makeRecapPlan(for: video, resume: resume, lastWatchedAt: lastWatchedAt)
            : nil
        let startSeconds = recapPlan?.segments.first?.startSeconds ?? resume
        // seek 完了を待たずに currentTime を進めておく。シークバーが一瞬 0 に戻るのを防ぐ。
        currentTime = startSeconds
        // 完了までの間に届く「移動前の再生位置」で視聴位置を上書きしないよう蓋をする。
        // 別のシークに割り込まれた場合も finished: false で必ず呼ばれるので開けっ放しにならない。
        isRestoringPosition = true
        player.seek(
            to: CMTime(seconds: startSeconds, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                // 連続で動画を切り替えたとき、古い seek の完了で次の動画の蓋を外さない。
                guard let self, self.currentVideo.id == video.id else { return }
                self.isRestoringPosition = false
            }
        }
        if let recapPlan {
            resumeNotice = nil
            autoRecap.begin(plan: recapPlan, player: player) { [weak self] seconds in
                guard let self, self.currentVideo.id == video.id else { return }
                self.seek(toSeconds: seconds)
                self.showResumeNotice(seconds: seconds)
            }
        } else if savedResume != nil {
            showResumeNotice(seconds: resume)
        }
    }

    /// 勝手に途中から始まったように見えないよう、再開位置を数秒だけ知らせる。
    private func showResumeNotice(seconds: Double) {
        showNotice("\(Self.timeLabel(seconds)) から再開しました")
    }

    /// 映像の上に短い知らせを数秒だけ出す．
    private func showNotice(_ text: String) {
        withAnimation(.easeOut(duration: 0.2)) {
            resumeNotice = text
        }
        resumeNoticeTask?.cancel()
        resumeNoticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                self?.resumeNotice = nil
            }
        }
    }

    /// いま観ている位置を保管庫へ書く。`force` でないと間引かれる。
    private func recordCurrentProgress(force: Bool) {
        // あらすじの間は，続きの位置のまま（あらすじの位置で視聴位置を巻き戻さない）。
        let seconds = autoRecap.resumeSeconds ?? currentTime
        guard seconds.isFinite, seconds > 0 else { return }
        watchState.recordProgress(
            videoID: currentVideo.id,
            seconds: seconds,
            duration: effectiveDuration,
            force: force
        )
    }

    /// VideoItem の duration は取り込み時の値。実ファイルから読めた尺があればそちらを優先する。
    private var effectiveDuration: TimeInterval {
        duration > defaultDuration ? duration : currentVideo.duration
    }

    static func timeLabel(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// シャッフル中は「実際に再生した順」を遡るので、リストの並びは関係ない。
    var canPlayPreviousVideo: Bool {
        if settings.isShuffleEnabled { return !playedStack.isEmpty }
        guard let currentIndex = allVideos.firstIndex(of: currentVideo) else { return false }
        if allVideos.indices.contains(currentIndex - 1) { return true }
        // 「次へ」が末尾で先頭へ折り返すなら、「前へ」も先頭で末尾へ回れないと辻褄が合わない。
        return settings.repeatMode == .all && allVideos.count > 1
    }

    /// 自動再生が次に進めるかどうかと同じ判断を使う。
    /// ここだけ配列の index で見ていたころは、リストの末尾で
    /// 「ボタンは押せないのに数秒後に勝手に先頭へ戻る」というズレが出ていた。
    var canPlayNextVideo: Bool { hasNextVideo }

    private func configurePlaybackMonitoring(for player: AVPlayer) {
        if let observer = playerTimeObserver, let observedPlayer {
            observedPlayer.removeTimeObserver(observer)
        }
        playerTimeObserver = nil
        observedPlayer = player
        monitoredItem = player.currentItem
        cancellables.removeAll()
        currentTime = 0
        duration = defaultDuration
        isPlaybackPlaying = player.rate != 0

        player.publisher(for: \.currentItem?.duration)
            .compactMap { $0?.seconds }
            .filter { $0.isFinite && $0 > 0 }
            .sink { [weak self] seconds in
                Task { @MainActor [weak self] in
                    self?.duration = seconds
                    self?.adaptiveTempo.updateDuration(seconds)
                    self?.updateLoopQueue()
                }
            }
            .store(in: &cancellables)

        player.publisher(for: \.currentItem)
            .compactMap { $0 }
            .sink { [weak self, weak player] item in
                Task { @MainActor [weak self, weak player] in
                    guard let self, let player, self.player === player,
                          player.currentItem === item else { return }
                    let didAdvanceLoop = self.queuedLoopVideoID == self.currentVideo.id
                        && self.monitoredItem != nil && self.monitoredItem !== item
                        && self.monitoredItem?.asset === item.asset
                    self.monitoredItem = item
                    if didAdvanceLoop {
                        self.watchState.markFinished(videoID: self.currentVideo.id)
                        self.watchState.publishPendingChanges()
                        self.isRestartingLoop = false
                        if !self.isSliderEditing, !self.isRestoringPosition {
                            let seconds = item.currentTime().seconds
                            self.currentTime = seconds.isFinite ? max(0, seconds) : 0
                        }
                        self.refreshNowPlaying()
                    }
                    self.updateLoopQueue()
                }
            }
            .store(in: &cancellables)

        player.publisher(for: \.rate)
            .sink { [weak self] rate in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isPlaybackPlaying = rate != 0
                    // play() 直後もここを通る。通さないとコントロールセンターが
                    // 「一時停止中」の表示のまま取り残される。
                    self.refreshNowPlaying()
                }
            }
            .store(in: &cancellables)

        // 終端の通知は object を絞らずに受け、いま鳴っている item かどうかで判定する。
        // replaceCurrentItem で item が入れ替わるため、購読し直すより取りこぼしが少ない。
        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)
            .compactMap { $0.object as? AVPlayerItem }
            .sink { [weak self] endedItem in
                Task { @MainActor [weak self] in
                    guard let self, endedItem === self.player?.currentItem else { return }
                    self.handlePlaybackEnded()
                }
            }
            .store(in: &cancellables)

        playerTimeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: playerTimeObserverInterval, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self, !self.isSliderEditing, !self.isRestoringPosition,
                      !self.isRestartingLoop,
                      let seconds = self.player?.currentTime().seconds,
                      seconds.isFinite else { return }
                // 周回前に届いた通知でも，現在の項目の時刻を読み直して表示する．
                self.currentTime = min(max(seconds, 0), self.duration)
                // A-B ループ（#147）．終わりを過ぎたら始まりへ戻す．
                if let abLoop = self.abLoop, self.isPlaybackPlaying, seconds >= abLoop.upperBound {
                    self.seek(toSeconds: abLoop.lowerBound)
                    return
                }
                // 保管庫側で間引くので、ここは毎回呼んでよい。
                self.recordCurrentProgress(force: false)
                self.applyAdaptiveTempo(atSeconds: seconds)
            }
        }
    }

    // MARK: - A-B ループ（#147）

    /// 手元の端末から指定された区間で A-B ループする。始まりへ移って再生する。
    /// 区間が壊れている・短すぎる・プレイヤーが無いときは何もしない（false）。
    @discardableResult
    func setABLoop(start: Double, end: Double) -> Bool {
        guard let player, start.isFinite, end.isFinite else { return false }
        let itemDuration = player.currentItem?.duration.seconds ?? .nan
        let lower = max(0, start)
        let upper = itemDuration.isFinite && itemDuration > 0 ? min(end, itemDuration) : end
        guard upper - lower >= Self.minimumABLoopSeconds else { return false }
        abLoop = lower...upper
        seek(toSeconds: lower)
        play()
        return true
    }

    func clearABLoop() {
        abLoop = nil
    }

    /// A-B ループとして受け付ける最短の長さ（秒）。
    static let minimumABLoopSeconds = 0.2

    func seek(toSeconds seconds: Double) {
        guard let player = player else { return }
        // 自分でシークしたなら、もう再開位置へ戻す途中ではない。あらすじもそこでやめる。
        autoRecap.cancel()
        isRestoringPosition = false
        isRestartingLoop = false
        let effectiveDuration = player.currentItem?.duration.seconds ?? duration
        let upperBound = effectiveDuration.isFinite && effectiveDuration > 0 ? effectiveDuration : duration
        let range = activeLoopPlaybackRange
        let lowerBound = range?.start.seconds ?? 0
        let loopUpperBound = range?.end.seconds ?? upperBound
        let clampedSeconds = min(max(seconds, lowerBound), max(loopUpperBound, lowerBound))
        let targetTime = CMTime(seconds: clampedSeconds, preferredTimescale: 600)
        currentTime = clampedSeconds
        player.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero)
        adaptiveTempo.resetFollower()
        refreshNowPlaying()
    }

    private func playerItem(for video: VideoItem) -> AVPlayerItem? {
        guard let url = dataManager.fileURL(for: video) else { return nil }
        let asset = cachedAsset(for: video, url: url)
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 1
        item.audioTimePitchAlgorithm = Self.timePitchAlgorithm
        stemMix.prepare(item)
        return item
    }

    /// 現在の周回を再生している間に，次の周回の読み込みとデコードを準備する．
    private func updateLoopQueue() {
      guard let queuePlayer = player as? AVQueuePlayer,
            let currentItem = queuePlayer.currentItem else { return }
      updateLoopBlackFrameAnalysis()
      let shouldLoop = settings.repeatMode == .one
        || (settings.repeatMode == .all && settings.autoPlayNext && allVideos.count == 1)
      guard shouldLoop, currentItem.status != .failed else {
        clearLoopQueue(restoresFullRange: false)
        configureLoopPlaybackRange(for: currentItem, preparesStart: false)
        return
      }
      // 尺が確定する前や空の動画をキューに積むと，空の項目を繰り返してしまう．
      let seconds = currentItem.duration.seconds
      guard seconds.isFinite, seconds > 0 else { return }

      queuedLoopVideoID = currentVideo.id
      queuePlayer.actionAtItemEnd = .advance
      configureLoopPlaybackRange(for: currentItem, preparesStart: false)
      for item in queuePlayer.items() where item !== currentItem {
        copyMediaSelections(from: currentItem, to: item)
        configureLoopPlaybackRange(for: item, preparesStart: true)
      }
      while queuePlayer.items().count < loopQueueItemCount {
        let nextItem = AVPlayerItem(asset: currentItem.asset)
        nextItem.preferredForwardBufferDuration = loopForwardBufferDuration
        // 周回ごとに item を作り直すので，ピッチのアルゴリズムも毎回指定する．
        nextItem.audioTimePitchAlgorithm = Self.timePitchAlgorithm
        copyMediaSelections(from: currentItem, to: nextItem)
        // ステムミキサーが元の音を下げる処理タップを，周回が始まる前に挟んでおく．
        stemMix.prepare(nextItem)
        guard queuePlayer.canInsert(nextItem, after: queuePlayer.items().last) else {
          // 追加できない場合は，既存の終端処理で先頭へ戻れる状態を保つ．
          if queuePlayer.items().count == 1 { clearLoopQueue() }
          return
        }
        queuePlayer.insert(nextItem, after: queuePlayer.items().last)
        configureLoopPlaybackRange(for: nextItem, preparesStart: true)
      }
    }

    /// 再生中の項目と位置を維持し，先読みしていた周回だけを取り除く．
    private func clearLoopQueue(restoresFullRange: Bool = true) {
      queuedLoopVideoID = nil
      guard let queuePlayer = player as? AVQueuePlayer else { return }
      queuePlayer.actionAtItemEnd = .none
      if restoresFullRange, let item = queuePlayer.currentItem, item.forwardPlaybackEndTime.isValid {
        item.forwardPlaybackEndTime = .invalid
      }
      for item in queuePlayer.items() where item !== queuePlayer.currentItem {
        queuePlayer.remove(item)
      }
    }

    /// 音声・字幕の選択を次の周回へ引き継ぐ．
    private func copyMediaSelections(from source: AVPlayerItem, to destination: AVPlayerItem) {
      for group in [audibleGroup, legibleGroup].compactMap({ $0 }) {
        let option = source.currentMediaSelection.selectedMediaOption(in: group)
        if destination.currentMediaSelection.selectedMediaOption(in: group) != option {
          destination.select(option, in: group)
        }
      }
    }

    private var activeLoopPlaybackRange: CMTimeRange? {
      settings.repeatMode == .off ? nil : loopPlaybackRanges[currentVideo.id]
    }

    /// ループ開始時だけ解析し，同じ再生セッション内では結果を再利用します．
    private func updateLoopBlackFrameAnalysis() {
      guard settings.repeatMode != .off else {
        cancelLoopBlackFrameAnalysis()
        return
      }
      let videoID = currentVideo.id
      guard !analyzedLoopVideoIDs.contains(videoID), loopAnalysisVideoID != videoID,
            let asset = player?.currentItem?.asset else { return }
      cancelLoopBlackFrameAnalysis()
      loopAnalysisVideoID = videoID
      isAnalyzingLoopEdges = true
      loopAnalysisNotice = "ループ用に冒頭・末尾の黒画面を解析中…"
      let generation = loopAnalysisGeneration
      loopAnalysisTask = Task.detached(priority: .utility) { [weak self] in
        do {
          let range = try await LoopBlackFrameAnalyzer().analyze(asset: asset)
          try Task.checkCancellation()
          await self?.finishLoopBlackFrameAnalysis(
            range: range, videoID: videoID, generation: generation, errorMessage: nil
          )
        } catch is CancellationError {
          return
        } catch {
          guard !Task.isCancelled else { return }
          await self?.finishLoopBlackFrameAnalysis(
            range: nil, videoID: videoID, generation: generation,
            errorMessage: error.localizedDescription
          )
        }
      }
    }

    private func cancelLoopBlackFrameAnalysis() {
      loopAnalysisGeneration &+= 1
      loopAnalysisTask?.cancel()
      loopAnalysisTask = nil
      loopAnalysisVideoID = nil
      isAnalyzingLoopEdges = false
      loopAnalysisNotice = nil
    }

    private func finishLoopBlackFrameAnalysis(
      range: CMTimeRange?, videoID: UUID, generation: Int, errorMessage: String?
    ) {
      guard loopAnalysisGeneration == generation, currentVideo.id == videoID,
            settings.repeatMode != .off else { return }
      loopAnalysisTask = nil
      loopAnalysisVideoID = nil
      isAnalyzingLoopEdges = false
      analyzedLoopVideoIDs.insert(videoID)
      loopPlaybackRanges[videoID] = range
      if let errorMessage {
        loopAnalysisNotice = "黒画面を省略せず再生します．\(errorMessage) ファイルの再生状態を確認してください．"
      } else if let range {
        let originalDuration = player?.currentItem?.duration.seconds ?? duration
        let trimmedTail = max(0, originalDuration - range.end.seconds)
        loopAnalysisNotice = String(
          format: "ループ中は冒頭%.2f秒・末尾%.2f秒の黒画面をスキップします．",
          range.start.seconds, trimmedTail
        )
      } else {
        loopAnalysisNotice = "冒頭・末尾に省略できる黒画面はありません．"
      }
      updateLoopQueue()
      skipBlackLoopEdgesIfNeeded()
    }

    private func skipBlackLoopEdgesIfNeeded() {
      guard let range = activeLoopPlaybackRange, let player else { return }
      let seconds = player.currentTime().seconds
      if seconds.isFinite, seconds < range.start.seconds || seconds >= range.end.seconds {
        seek(toSeconds: range.start.seconds)
      }
    }

    /// 次の周回はキューで待機中に頭出しし，切り替え時のシークを避けます．
    private func configureLoopPlaybackRange(for item: AVPlayerItem, preparesStart: Bool) {
      guard let range = activeLoopPlaybackRange else {
        if item.forwardPlaybackEndTime.isValid { item.forwardPlaybackEndTime = .invalid }
        return
      }
      let rangeChanged = CMTimeCompare(item.forwardPlaybackEndTime, range.end) != 0
      if rangeChanged { item.forwardPlaybackEndTime = range.end }
      if preparesStart, rangeChanged, range.start.seconds > 0 {
        let videoID = currentVideo.id
        item.seek(to: range.start, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak item] finished in
          guard !finished else { return }
          Task { @MainActor [weak self, weak item] in
            guard let self, let item, self.currentVideo.id == videoID,
                  self.activeLoopPlaybackRange == range,
                  let queue = self.player as? AVQueuePlayer,
                  queue.items().contains(where: { $0 === item }) else { return }
            // 頭出しに失敗した項目を使い回さず，通常の範囲で周回を準備し直します．
            self.loopPlaybackRanges[videoID] = nil
            self.clearLoopQueue()
            self.loopAnalysisNotice = "黒画面の頭出しに失敗したため，省略せずループします．動画を開き直して再試行してください．"
            self.updateLoopQueue()
          }
        }
      }
    }

    private func cachedAsset(for video: VideoItem, url: URL) -> AVURLAsset {
        if let cached = assetCache[video.id] { return cached }
        let asset = AVURLAsset(url: url)
        assetCache[video.id] = asset
        return asset
    }

    private func preloadNearbyAssets(around video: VideoItem) {
        guard let currentIndex = allVideos.firstIndex(of: video) else { return }
        let lowerBound = max(0, currentIndex - adjacentPreloadRadius)
        let upperBound = min(allVideos.count - 1, currentIndex + adjacentPreloadRadius)
        guard lowerBound <= upperBound else { return }

        let nearbyVideos = Array(allVideos[lowerBound...upperBound])
        let keepIDs = Set(nearbyVideos.map(\.id))

        for (id, task) in preloadTasks where !keepIDs.contains(id) {
            task.cancel()
            preloadTasks[id] = nil
        }
        assetCache = assetCache.filter { keepIDs.contains($0.key) }

        for item in nearbyVideos {
            preloadAsset(for: item)
        }
    }

    private func preloadAsset(for video: VideoItem) {
        guard preloadTasks[video.id] == nil,
              let url = dataManager.fileURL(for: video) else { return }

        let asset = cachedAsset(for: video, url: url)
        preloadTasks[video.id] = Task {
            _ = try? await asset.load(.isPlayable)
            if Task.isCancelled { return }
            _ = try? await asset.load(.duration)
            if Task.isCancelled { return }
            preloadTasks[video.id] = nil
        }
    }

    /// 「次へ」。自動再生と同じ選び方をする（シャッフル中は袋から、末尾では
    /// リピート設定に従って折り返す）。ボタンの活性も同じ判断なので食い違わない。
    func playNextVideo() {
        guard let next = nextVideoForAutoPlay() else { return }
        // 1本しか無いリストで「リストをリピート」のときだけ、次＝自分自身になる。
        // 自動再生の終端処理と同じく頭から流し直す。ここで黙って return すると
        // 「ボタンは押せるのに何も起きない」になり、`hasNextVideo` との約束が破れる。
        guard next.id != currentVideo.id else {
            restartCurrentVideoSmoothly()
            return
        }
        changeVideo(to: next)
    }

    /// 「前へ」。シャッフル中はリストの並びを遡っても意味がないので、
    /// 実際に再生した順を1つ戻る。
    func playPreviousVideo() {
        if settings.isShuffleEnabled {
            // 履歴はまだ減らさない（`last` で覗くだけ）。先に減らしてから差し替えに失敗すると、
            // 何も起きていないのに1つ分の履歴が消え、次の ← が2本ぶん飛んでしまう。
            guard let previousID = playedStack.last,
                  let previous = allVideos.first(where: { $0.id == previousID }) else { return }
            // いま観ていた1本は「まだ流していない」側へ戻す。戻さないと、← を押した時点で
            // その動画が今回の一巡から抜け落ちる（袋にも履歴にも居なくなる）。
            // 次に取り出される位置へ入れるので、→ を押せばそのまま元へ戻れる。
            let leavingID = currentVideo.id
            shuffleBag.removeAll { $0 == leavingID }
            shuffleBag.append(leavingID)
            guard changeVideo(to: previous, recordsPlayedStack: false) else {
                // 読めないファイルだった。袋を触る前に戻す
                // （戻さないと「いま流している動画が袋に入っている」状態になり、
                //   → が押せるのに何も起きなくなる）。
                shuffleBag.removeAll { $0 == leavingID }
                return
            }
            playedStack.removeLast()
            return
        }
        guard let currentIndex = allVideos.firstIndex(of: currentVideo) else { return }
        let previousIndex = currentIndex - 1
        if allVideos.indices.contains(previousIndex) {
            changeVideo(to: allVideos[previousIndex])
        } else if settings.repeatMode == .all, let last = allVideos.last, last.id != currentVideo.id {
            changeVideo(to: last)
        }
    }

    func playVideo(_ video: VideoItem) {
        guard video.id != currentVideo.id, allVideos.contains(video) else { return }
        changeVideo(to: video)
    }

    /// シークバーのホバープレビュー用。いま鳴っている素材。
    var currentAsset: AVAsset? { player?.currentItem?.asset }

    var otherVideos: [VideoItem] {
        allVideos.filter { $0.id != currentVideo.id }
    }
}

// MARK: - 視聴の記録と自動テンポ（#143 / #149）

extension VideoPlayerViewModel {
    /// いま観ている動画の視聴の記録．シークバーの帯に使う．
    var currentHeatmapProfile: VideoHeatmapProfile? {
        heatmapStore.profile(for: currentVideo.id)
    }

    /// 自動テンポを切り替える．オフにしたら選んでいる速度へ戻す．
    func setAdaptiveTempoMode(_ mode: AdaptiveTempoMode) {
        adaptiveTempo.setMode(mode)
        guard mode == .off, tempoRate != nil else { return }
        tempoRate = nil
        guard let player, rateOverride == nil else { return }
        player.defaultRate = Float(settings.rate)
        if player.rate != 0 { player.rate = Float(settings.rate) }
        refreshNowPlaying()
    }

    /// 再生位置の通知ごとに呼ぶ．自動テンポの速度を当てる．長押し中・止まっている間・シーク中は触らない．
    fileprivate func applyAdaptiveTempo(atSeconds seconds: Double) {
        guard let player, rateOverride == nil, player.rate != 0, !isRestoringPosition else { return }
        guard let rate = adaptiveTempo.nextRate(atSeconds: seconds, currentRate: Double(player.rate)) else {
            return
        }
        tempoRate = rate
        player.defaultRate = Float(rate)
        if abs(Double(player.rate) - rate) > 0.005 {
            player.rate = Float(rate)
        }
    }

    /// 前後への小さなシークを記録する．前へ飛ばした区間は「飛ばした」，戻って観直す区間は「見返した」．
    fileprivate func recordSeekEngagement(from start: Double, to end: Double) {
        guard start.isFinite, end.isFinite else { return }
        let distance = end - start
        guard abs(distance) >= 1, abs(distance) <= engagementSeekLimitSeconds else { return }
        if distance > 0 {
            recordEngagement(.holdBoostFastForward, from: start, to: end)
        } else {
            recordEngagement(.replayLoop, from: end, to: start)
        }
    }

    /// 視聴の記録へ書く（#143）．区間は動画の尺に収める．
    fileprivate func recordEngagement(_ signal: EngagementSignal, from start: Double, to end: Double) {
        let total = duration > 1 ? duration : currentVideo.duration
        guard total > 0, start.isFinite, end.isFinite else { return }
        let lower = min(max(0, min(start, end)), total)
        let upper = min(max(0, max(start, end)), total)
        guard upper > lower else { return }
        heatmapStore.record(videoID: currentVideo.id, duration: total, range: lower...upper, signal: signal)
    }
}

// MARK: - スペースキー長押しで一時的に速く再生

extension VideoPlayerViewModel: HoldBoostPlayer {
    var isReadyForHoldBoost: Bool {
        guard let item = player?.currentItem else { return false }
        // 前回の続きへシークしている間は位置が定まっていないので，速度を上げない．
        return item.status == .readyToPlay && item.canPlayFastForward && !isRestoringPosition
    }

    var isPlayingForHoldBoost: Bool { (player?.rate ?? 0) != 0 }

    var baseRateForHoldBoost: Double { baseRate }

    func togglePlayPause() {
        playPause()
    }

    func beginTemporaryRate(_ rate: Double) {
        rateOverride = rate
        guard let player else { return }
        // 押し始めの位置を覚えておき，離したときに「飛ばした区間」として記録する（#143）．
        let startSeconds = player.currentTime().seconds
        if startSeconds.isFinite {
            holdBoostStart = (videoID: currentVideo.id, seconds: startSeconds)
        } else {
            holdBoostStart = nil
        }
        // play() が使う速度も合わせておく．長押し中に再生ボタンで再開しても一時的な速度になる．
        player.defaultRate = Float(rate)
        if player.rate != 0 {
            player.rate = Float(rate)
        } else {
            // 一時停止中の長押しは，押している間だけ再生する．
            // 準備待ちが残っていると，暖め終わった時点で別の速度に上書きされるので畳んでおく．
            cancelPendingPlaybackStart()
            player.playImmediately(atRate: Float(rate))
            isPlaybackPlaying = true
        }
        refreshNowPlaying()
    }

    func endTemporaryRate(restoresPause: Bool) {
        guard rateOverride != nil else { return }
        rateOverride = nil
        guard let player else { return }
        if let start = holdBoostStart, start.videoID == currentVideo.id {
            let endSeconds = player.currentTime().seconds
            if endSeconds.isFinite {
                recordEngagement(.holdBoostFastForward, from: start.seconds, to: endSeconds)
            }
        }
        holdBoostStart = nil
        // 自動テンポ中は，離した位置からいまの速度で追従し直す．
        adaptiveTempo.resetFollower()
        player.defaultRate = Float(baseRate)
        if restoresPause {
            // 長押し前は一時停止していたので，進んだ位置のまま止める．
            pause()
        } else if player.rate != 0 {
            player.rate = Float(baseRate)
        }
        refreshNowPlaying()
    }
}
