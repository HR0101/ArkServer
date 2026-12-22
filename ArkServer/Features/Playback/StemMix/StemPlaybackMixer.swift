import AVFoundation
import CoreMedia
import Foundation
import Observation

/// 再生中の 1 本の動画の音を、声・音楽・効果音に分けた音（ステム）で鳴らす（#138 / #144 共通の土台）。
///
/// 映像を流しているプレイヤー（`mainPlayer`）には手を付けず、分けた音だけを流す別のプレイヤーを横に置いて、
/// 再生位置・速度・一時停止をそちらへ追従させる。元の音は処理タップ（`AudioTapSettings`）で下げる。
/// こうすると、ループ・字幕・音声トラックの選択など、映像側の仕組みはそのまま動く。
///
/// 分離が済んでいない区間では元の音で鳴らし、済んだ区間に入ったら元の音から分けた音へ滑らかに移る
/// （`StemDynamicMixer.fallbackCrossfadeGains`）。分離は `StemSeparationJob` が裏で区間ごとに進める。
@MainActor
@Observable
final class StemPlaybackMixer {
  enum Phase: Equatable {
    /// 分けた音を使っていない。
    case off
    /// 分離を始める準備中（動画の長さを調べている）。
    case preparing
    /// 分離中。値は済んだ区間の割合（0〜1）。
    case separating(progress: Double)
    /// 全区間の分離が済んだ。
    case ready
    /// 分けられなかった。
    case failed(String)
  }

  private(set) var phase: Phase = .off
  private(set) var isSeparationEnabled = false
  /// いま分けた音で鳴っているか（false なら元の音）。
  private(set) var isPlayingStems = false
  /// 再生位置の区間の分離が済んでいるか。
  private(set) var isPlayheadReady = false

  /// 再生位置の声・盛り上がりの度合いから、目標値を決める。画面ごとに差し替える。
  @ObservationIgnored var targetProvider: (StemActivitySample) -> StemMixTarget = { _ in .passthrough }

  /// 元の音の音量・定位・割合。分けた音にも同じ音量・定位を掛ける。
  let channel: AudioTapSettings
  /// 元の動画の項目へ、元の音を下げる処理タップを自分で挟むか（同時再生では画面側が先に挟んでいる）。
  @ObservationIgnored private let attachesSourceTap: Bool
  @ObservationIgnored private let voiceGain: StemTrackGain
  @ObservationIgnored private let musicGain: StemTrackGain
  @ObservationIgnored private let effectsGain: StemTrackGain

  @ObservationIgnored private weak var mainPlayer: AVPlayer?
  @ObservationIgnored private var sourceURL: URL?
  @ObservationIgnored private(set) var job: StemSeparationJob?
  @ObservationIgnored private var jobSetupTask: Task<Void, Never>?
  @ObservationIgnored private var stemPlayer: AVPlayer?
  /// いまの分けた音の項目に入っている区間。
  @ObservationIgnored private var builtChunks: Set<Int> = []
  @ObservationIgnored private var isBuilding = false
  /// 分けた音が鳴っている間に項目を作り直すときは、いったん元の音へ戻してから差し替える。
  @ObservationIgnored private var isSwapPending = false
  /// 0 = 元の音だけ、1 = 分けた音だけ。
  @ObservationIgnored private var fallbackProgress: Double = 0
  @ObservationIgnored private var stemSyncedAt: Date?
  @ObservationIgnored private var lastDriftCheck: Date = .distantPast
  @ObservationIgnored private var lastTick: Date?
  @ObservationIgnored private var timer: Timer?
  @ObservationIgnored private var observations: [NSKeyValueObservation] = []
  @ObservationIgnored private var stemItemObservation: NSKeyValueObservation?
  @ObservationIgnored private var timeJumpObserver: NSObjectProtocol?
  @ObservationIgnored private let tappedItems = NSHashTable<AVPlayerItem>.weakObjects()

  /// 元の音から分けた音へ（またはその逆へ）移る時間（秒）。
  private static let crossfadeSeconds: Double = 0.3
  /// 分けた音が追従しているかを見直す間隔と、ずれとして直す大きさ（秒）。
  private static let driftCheckInterval: TimeInterval = 1
  private static let driftTolerance: Double = 0.05
  /// 分けた音の項目の終わりに近づいたら、先の区間を足して作り直す（秒）。
  private static let rebuildLookahead: Double = 4
  private static let tickInterval: TimeInterval = 0.05

  init(channel: AudioTapSettings = AudioTapSettings(), attachesSourceTap: Bool) {
    self.channel = channel
    self.attachesSourceTap = attachesSourceTap
    self.voiceGain = StemTrackGain(channel: channel)
    self.musicGain = StemTrackGain(channel: channel)
    self.effectsGain = StemTrackGain(channel: channel)
  }

  // MARK: - 映像側のプレイヤーへの追従

  /// 映像を流しているプレイヤーに付く。動画の切り替え（項目の差し替え）は自分で追う。
  func bind(player: AVPlayer) {
    guard mainPlayer !== player else { return }
    unbind()
    mainPlayer = player
    observations = [
      player.observe(\.timeControlStatus, options: []) { [weak self] _, _ in
        Task { @MainActor in self?.resync() }
      },
      player.observe(\.rate, options: []) { [weak self] _, _ in
        Task { @MainActor in self?.resync() }
      },
      player.observe(\.currentItem, options: []) { [weak self] _, _ in
        Task { @MainActor in self?.currentItemChanged() }
      },
    ]
    currentItemChanged()
    let timer = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] firedTimer in
      MainActor.assumeIsolated {
        guard let self else {
          firedTimer.invalidate()
          return
        }
        self.tick()
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  /// 追従をやめ、分けた音を止め、元の音を元どおりに鳴らす。
  func unbind() {
    timer?.invalidate()
    timer = nil
    observations.removeAll()
    if let timeJumpObserver { NotificationCenter.default.removeObserver(timeJumpObserver) }
    timeJumpObserver = nil
    isSeparationEnabled = false
    stopStems()
    channel.setSourceLevel(1)
    mainPlayer = nil
    sourceURL = nil
    lastTick = nil
  }

  /// 映像側の新しい項目（次の動画・ループの次の周回）に、元の音を下げる処理タップを先に挟んでおく。
  /// 再生が始まってから挟むと、最初の一瞬だけ元の音と分けた音が二重に鳴る。
  func prepare(_ item: AVPlayerItem) {
    guard attachesSourceTap, isSeparationEnabled, item.audioMix == nil, !tappedItems.contains(item) else { return }
    tappedItems.add(item)
    let settings = channel
    Task { @MainActor in
      guard let tracks = try? await item.asset.loadTracks(withMediaType: .audio), !tracks.isEmpty,
            item.audioMix == nil else { return }
      item.audioMix = MultiPlayerAudio.makeSourceAudioMix(for: tracks, settings: settings)
    }
  }

  // MARK: - 分離の開始・停止

  /// 分けた音を使うかを切り替える。オンにすると、まだ分けていない区間の分離を裏で始める。
  func setSeparationEnabled(_ enabled: Bool) {
    guard enabled != isSeparationEnabled else { return }
    isSeparationEnabled = enabled
    if enabled {
      if let queue = mainPlayer as? AVQueuePlayer {
        // ループ用に先読みしている次の周回にも挟んでおく。
        queue.items().forEach { prepare($0) }
      } else if let item = mainPlayer?.currentItem {
        prepare(item)
      }
      startJob()
    } else {
      stopStems()
      applyGains(target: targetProvider(.neutral))
    }
  }

  /// `time` の区間の分離が済んでいるか（分離をしていなければ false）。
  func isReady(at time: Double) -> Bool {
    job?.isReady(at: time) ?? false
  }

  /// 再生位置で、分けた音をすぐ鳴らせる状態か（分離が済み、分けた音の項目に入っていて、読み込みも済んでいる）。
  var canPlayStemsAtPlayhead: Bool {
    guard isSeparationEnabled, let time = mainTime else { return false }
    return covers(time) && stemPlayer?.currentItem?.status == .readyToPlay
  }

  /// 映像側の音量（ミュートなら 0）。Living Pause の音量に使う。
  var mainVolume: Float {
    guard let mainPlayer else { return 0 }
    return mainPlayer.isMuted ? 0 : mainPlayer.volume
  }

  /// 映像側の再生位置（秒）。
  var mainTime: Double? {
    guard let seconds = mainPlayer?.currentTime().seconds, seconds.isFinite else { return nil }
    return seconds
  }

  /// Living Pause でループさせる、`time` の直前の分けた音。その区間の分離が済んでいなければ nil。
  func livingPauseSource(at time: Double) -> (files: SourceAudioComponentFiles, start: Double, duration: Double)? {
    guard let job, let index = job.plan.index(containing: time), let files = job.completedChunks[index] else { return nil }
    let range = job.plan.range(at: index)
    guard let window = StemLivingPauseLoop.window(pauseTime: time, chunkStart: range.start, chunkEnd: range.end) else {
      return nil
    }
    return (files, window.start, window.duration)
  }

  private func startJob() {
    jobSetupTask?.cancel()
    guard let url = sourceURL else {
      phase = .failed("再生中の動画のファイルが見つかりません．")
      return
    }
    phase = .preparing
    jobSetupTask = Task { [weak self] in
      let duration = (try? await AVURLAsset(url: url).load(.duration))?.seconds ?? 0
      guard let self, !Task.isCancelled, self.sourceURL == url, self.isSeparationEnabled else { return }
      guard duration.isFinite, duration > 0 else {
        self.phase = .failed("動画の長さが分かりません．")
        return
      }
      let job = StemSeparationJob(sourceURL: url, duration: duration)
      job.priorityTime = self.mainTime ?? 0
      job.onChunkReady = { [weak self] in self?.updatePhase() }
      self.job = job
      job.start()
      self.updatePhase()
    }
  }

  private func stopStems() {
    jobSetupTask?.cancel()
    jobSetupTask = nil
    job?.cancel()
    job = nil
    stemItemObservation = nil
    stemPlayer?.pause()
    stemPlayer?.replaceCurrentItem(with: nil)
    builtChunks = []
    isBuilding = false
    isSwapPending = false
    stemSyncedAt = nil
    fallbackProgress = 0
    if isPlayingStems { isPlayingStems = false }
    if isPlayheadReady { isPlayheadReady = false }
    if phase != .off { phase = .off }
  }

  private func updatePhase() {
    guard isSeparationEnabled else {
      if phase != .off { phase = .off }
      return
    }
    guard let job else { return }
    let next: Phase
    if let message = job.failureMessage, job.completedChunks.isEmpty {
      next = .failed(message)
    } else if job.isFinished {
      next = .ready
    } else {
      next = .separating(progress: job.progress)
    }
    if phase != next { phase = next }
  }

  // MARK: - 項目の切り替え・シーク

  private func currentItemChanged() {
    let item = mainPlayer?.currentItem
    if let timeJumpObserver { NotificationCenter.default.removeObserver(timeJumpObserver) }
    timeJumpObserver = nil
    if let item {
      timeJumpObserver = NotificationCenter.default.addObserver(
        forName: AVPlayerItem.timeJumpedNotification, object: item, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.mainTimeJumped() }
      }
      prepare(item)
    }
    let url = (item?.asset as? AVURLAsset)?.url
    if url != sourceURL {
      // 別の動画になった。分けた音は作り直す（同じ動画を前に分けていれば、保存したファイルからすぐ揃う）。
      sourceURL = url
      let wasEnabled = isSeparationEnabled
      stopStems()
      isSeparationEnabled = wasEnabled
      if wasEnabled { startJob() }
    } else {
      // ループの次の周回など、同じ動画のまま項目だけ替わった。
      resync()
    }
  }

  private func mainTimeJumped() {
    if let time = mainTime { job?.priorityTime = time }
    resync()
  }

  // MARK: - 毎回の更新

  private func tick() {
    guard let main = mainPlayer else { return }
    let now = Date()
    let elapsed = lastTick.map { now.timeIntervalSince($0) } ?? Self.tickInterval
    lastTick = now
    let time = mainTime ?? 0
    let playheadReady = job?.isReady(at: time) ?? false
    if isPlayheadReady != playheadReady { isPlayheadReady = playheadReady }

    considerRebuild(at: time, mainIsPlaying: main.timeControlStatus == .playing)
    if isSwapPending, fallbackProgress <= 0, !isBuilding {
      isSwapPending = false
      rebuild()
    }

    let sample = job?.timeline.sample(at: time) ?? .neutral
    let target = targetProvider(sample)
    let usable = isSeparationEnabled && target.useStems && !isBuilding && !isSwapPending
      && covers(time) && isStemPlayerInSync(now: now, mainIsPlaying: main.timeControlStatus == .playing)
    let desired: Double = usable ? 1 : 0
    let step = min(max(elapsed, 0), 0.25) / Self.crossfadeSeconds
    fallbackProgress = desired > fallbackProgress
      ? min(desired, fallbackProgress + step)
      : max(desired, fallbackProgress - step)
    applyGains(target: target)
    let playingStems = fallbackProgress > 0.5
    if isPlayingStems != playingStems { isPlayingStems = playingStems }

    if let stem = stemPlayer {
      if stem.volume != main.volume { stem.volume = main.volume }
      if stem.isMuted != main.isMuted { stem.isMuted = main.isMuted }
      checkDrift(now: now, main: main, stem: stem)
    }
    updatePhase()
  }

  private func applyGains(target: StemMixTarget) {
    let crossfade = StemDynamicMixer.fallbackCrossfadeGains(stemReadyProgress: fallbackProgress)
    channel.setSourceLevel(target.original * crossfade.originalGain)
    voiceGain.set(gain: target.voice * crossfade.stemGain, stereoWidth: 1)
    musicGain.set(gain: target.music * crossfade.stemGain, stereoWidth: target.stereoWidth)
    effectsGain.set(gain: target.effects * crossfade.stemGain, stereoWidth: target.stereoWidth)
  }

  private func isStemPlayerInSync(now: Date, mainIsPlaying: Bool) -> Bool {
    guard let stemSyncedAt, stemPlayer?.currentItem?.status == .readyToPlay else { return false }
    // 再生中は、走り出す予定の時刻（resync の先読み分）を過ぎるまで待ってから分けた音へ移る。
    return !mainIsPlaying || now.timeIntervalSince(stemSyncedAt) > 0.2
  }

  private func checkDrift(now: Date, main: AVPlayer, stem: AVPlayer) {
    guard main.timeControlStatus == .playing, let stemSyncedAt,
          now.timeIntervalSince(stemSyncedAt) > Self.driftCheckInterval,
          now.timeIntervalSince(lastDriftCheck) > Self.driftCheckInterval else { return }
    lastDriftCheck = now
    let mainSeconds = main.currentTime().seconds
    let stemSeconds = stem.currentTime().seconds
    guard mainSeconds.isFinite, stemSeconds.isFinite else { return }
    if stem.timeControlStatus != .playing || abs(mainSeconds - stemSeconds) > Self.driftTolerance {
      resync()
    }
  }

  /// 分けた音のプレイヤーを、映像側の位置・速度・再生状態に合わせ直す。
  private func resync() {
    guard let main = mainPlayer, let stem = stemPlayer,
          let item = stem.currentItem, item.status == .readyToPlay else { return }
    let mainCurrent = main.currentTime()
    guard mainCurrent.isValid, mainCurrent.isNumeric else { return }
    stem.volume = main.volume
    stem.isMuted = main.isMuted
    if main.timeControlStatus == .playing, main.rate != 0 {
      // 少し先の時刻を約束して一斉に走らせる（その場で seek → play すると、準備の分だけ遅れる）。
      let lead = 0.12
      let rate = main.rate
      let hostTime = CMTimeAdd(
        CMClockGetTime(CMClockGetHostTimeClock()),
        CMTime(seconds: lead, preferredTimescale: 1_000_000_000)
      )
      let itemTime = CMTimeAdd(mainCurrent, CMTime(seconds: lead * Double(rate), preferredTimescale: 1_000_000_000))
      stem.setRate(rate, time: itemTime, atHostTime: hostTime)
    } else {
      stem.pause()
      stem.seek(to: mainCurrent, toleranceBefore: .zero, toleranceAfter: .zero)
    }
    stemSyncedAt = Date()
  }

  // MARK: - 分けた音の項目づくり

  private func covers(_ time: Double) -> Bool {
    guard let job, let index = job.plan.index(containing: time) else { return false }
    return builtChunks.contains(index)
  }

  /// 新しく分け終わった区間があり、それが要るとき（いま・もうすぐ鳴らす区間、または止まっているとき）に作り直す。
  private func considerRebuild(at time: Double, mainIsPlaying: Bool) {
    guard isSeparationEnabled, let job, !isBuilding, !isSwapPending else { return }
    let available = Set(job.completedChunks.keys)
    guard !available.subtracting(builtChunks).isEmpty else { return }
    let ahead = time + Self.rebuildLookahead
    let needsNow = !covers(time) && job.isReady(at: time)
    let needsSoon = covers(time) && !covers(ahead) && job.isReady(at: ahead)
    guard needsNow || needsSoon || !mainIsPlaying else { return }
    if fallbackProgress > 0 {
      // 分けた音が鳴っている。元の音へ戻りきってから差し替える（差し替えの途切れを聞かせない）。
      isSwapPending = true
    } else {
      rebuild()
    }
  }

  private func rebuild() {
    guard let job else { return }
    isBuilding = true
    let chunks = job.completedChunks
    let plan = job.plan
    let gains = [voiceGain, musicGain, effectsGain]
    Task { [weak self] in
      let built = await Self.makeStemItem(chunks: chunks, plan: plan, gains: gains)
      guard let self else { return }
      self.isBuilding = false
      guard self.isSeparationEnabled, self.job === job, let built else { return }
      self.install(built.item)
      self.builtChunks = built.chunks
    }
  }

  private func install(_ item: AVPlayerItem) {
    let player: AVPlayer
    if let stemPlayer {
      player = stemPlayer
    } else {
      player = AVPlayer()
      // setRate(_:time:atHostTime:) を使う前提。
      player.automaticallyWaitsToMinimizeStalling = false
      player.actionAtItemEnd = .pause
      stemPlayer = player
    }
    stemSyncedAt = nil
    player.replaceCurrentItem(with: item)
    stemItemObservation = item.observe(\.status, options: []) { [weak self] _, _ in
      Task { @MainActor in self?.resync() }
    }
    resync()
  }

  /// 分け終わった区間のファイルを、元の動画と同じ時間軸に並べた項目を作る。
  /// 声・音楽・効果音を 1 本ずつの音声トラックにし、それぞれに処理タップを挟む。分けていない区間は無音。
  private static func makeStemItem(
    chunks: [Int: SourceAudioComponentFiles],
    plan: StemChunkPlan,
    gains: [StemTrackGain]
  ) async -> (item: AVPlayerItem, chunks: Set<Int>)? {
    let composition = AVMutableComposition()
    var tracks: [AVMutableCompositionTrack] = []
    for _ in 0..<3 {
      guard let track = composition.addMutableTrack(
        withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid
      ) else { return nil }
      tracks.append(track)
    }
    let scale: CMTimeScale = 44_100
    var included = Set<Int>()
    for index in chunks.keys.sorted() {
      guard let files = chunks[index] else { continue }
      let range = plan.range(at: index)
      let start = CMTime(seconds: range.start, preferredTimescale: scale)
      let length = CMTime(seconds: range.end - range.start, preferredTimescale: scale)
      var sources: [(track: AVAssetTrack, duration: CMTime)] = []
      for url in [files.voice, files.music, files.effects] {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let duration = try? await asset.load(.duration) else { break }
        sources.append((track, duration))
      }
      guard sources.count == 3 else { continue }
      do {
        for (kind, source) in sources.enumerated() {
          let track = tracks[kind]
          let end = track.timeRange.end.isValid ? track.timeRange.end : .zero
          if end < start {
            track.insertEmptyTimeRange(CMTimeRange(start: end, end: start))
          }
          let usable = CMTimeMinimum(source.duration, length)
          try track.insertTimeRange(CMTimeRange(start: .zero, duration: usable), of: source.track, at: start)
          if usable < length {
            track.insertEmptyTimeRange(CMTimeRange(start: CMTimeAdd(start, usable), end: CMTimeAdd(start, length)))
          }
        }
        included.insert(index)
      } catch {
        // 途中まで入れたトラックだけ長さがずれるので、この項目はあきらめる（次の区間が済んだら作り直す）。
        return nil
      }
    }
    guard !included.isEmpty else { return nil }
    // 動画の最後まで無音でつなぎ、どこへシークしても追従できるようにする。
    let total = CMTime(seconds: plan.duration, preferredTimescale: scale)
    for track in tracks {
      let end = track.timeRange.end.isValid ? track.timeRange.end : .zero
      if end < total { track.insertEmptyTimeRange(CMTimeRange(start: end, end: total)) }
    }

    let parameters = zip(tracks, gains).compactMap { track, gain in
      StemAudioTap.makeInputParameters(for: track, gain: gain)
    }
    guard parameters.count == tracks.count else { return nil }
    let mix = AVMutableAudioMix()
    mix.inputParameters = parameters
    let item = AVPlayerItem(asset: composition)
    item.audioMix = mix
    // 映像側と同じく、速度を変えても音程を保つ。
    item.audioTimePitchAlgorithm = VideoPlayerViewModel.timePitchAlgorithm
    item.preferredForwardBufferDuration = 2
    return (item, included)
  }
}
