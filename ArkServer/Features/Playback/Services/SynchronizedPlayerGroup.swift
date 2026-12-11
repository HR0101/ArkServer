import AVKit
import Combine
import Foundation

// MARK: - 複数プレイヤーの完全同期
//
// AVPlayer を並べて個別に play() すると、デコードの準備ができた順にバラバラと動き出すので、
// まったく同じ動画を並べても開始が数フレームずれる。ずれを無くすために
// 「目的位置へシーク（並列） → 全員が再生可能になるまで待つ（失敗アイテムは即除外） →
// preroll でバッファを用意（並列） → 共通のホストタイムを指定して一斉に setRate」という順で揃える。
//
// 同時再生（グリッドに並べて見比べる）と差分切り替え再生（1本だけ見せて差し替える）は
// 見せ方こそ違うが、必要な「揃え方」は同じなので、その手順はここ1か所に置く。
@MainActor
final class SynchronizedPlayerGroup {
  let players: [AVPlayer]

  /// いちばん長い動画を基準にした共通の現在位置／総尺。
  var onTimeUpdate: (@MainActor (Double) -> Void)?
  var onDurationUpdate: (@MainActor (Double) -> Void)?
  /// 基準の動画が最後まで再生された。
  var onPlayToEnd: (@MainActor () -> Void)?
  /// 読み込みや再生に失敗したプレイヤーを検出したとき（インデックスとエラー）。
  var onPlayerFailed: (@MainActor (Int, Error?) -> Void)?

  /// 失敗・無効として同期対象から除外されたプレイヤーのインデックス。
  private(set) var failedPlayerIndices: Set<Int> = []
  /// ユーザーが設定した基本再生速度（0.25〜4.0）。
  private(set) var playbackRate: Double = 1.0
  /// 長押しブースト等による一時的な再生速度の上書き。nil のときは `playbackRate` を使う。
  private(set) var temporaryRate: Double?
  /// 実効再生速度。
  var effectiveRate: Double { temporaryRate ?? playbackRate }

  /// 一斉スタートを予約するときの猶予。全プレイヤーへ setRate を配り終える前に
  /// その時刻が過ぎてしまうと、結局バラバラに動き出す。
  ///
  /// この猶予はそのまま「再生を押してから絵が動き出すまで」の待ち時間になる。
  /// 4K60 を6本並べて実測したところ、配り終えるのにかかるのは 2ms 程度で、
  /// 待ち時間は 0.08 秒以下にすると 82ms 前後で頭打ちになった（0.15 秒だと 153ms）。
  /// 配布コストの40倍の余裕を残しつつ、頭打ちの手前まで詰めた値。
  private static let syncStartLeadSeconds: Double = 0.08
  /// 再生可能になるまで待つ上限。応答しないアイテムがあってもハングしないようにする。
  private static let readyTimeoutSeconds: Double = 5
  /// 自動ドリフト監視のチェック間隔（秒）。
  private static let driftMonitorIntervalNanoseconds: UInt64 = 500_000_000

  private var leadPlayer: AVPlayer?
  private var leadPlayerIndex: Int?
  private var leadTimeObserver: Any?
  private var endObserver: NSObjectProtocol?
  private var syncStartTask: Task<Void, Never>?
  private var leadElectionTask: Task<Void, Never>?
  private var driftMonitorTask: Task<Void, Never>?
  /// 同期準備中は全プレイヤーの rate が一時的に0になるため，利用者が望む再生状態を別に持つ．
  private var shouldBePlaying = false
  /// 相対シークを連打したとき，途中まで移動した各プレイヤーの現在位置を基準にしないための目標値．
  private var pendingRelativeSeekSeconds: Double?
  private var relativeSeekRequestID = 0
  private var statusCancellables = Set<AnyCancellable>()
  private var leadDurationCancellable: AnyCancellable?
  /// 共通タイムラインと各動画内の類似ポイントを結ぶ時刻変換．
  private(set) var timelineMappings: [VariantTimelineMapping?]
  /// 内容で位置合わせした場合の共通再生尺．nilなら従来どおり各動画の尺を使う．
  private(set) var commonTimelineDuration: TimeInterval?
  private var hasPositionedOnTimeline = false
  private var didSignalTimelineEnd = false

  init(
    urls: [URL],
    timelineMappings: [VariantTimelineMapping]? = nil,
    commonTimelineDuration: TimeInterval? = nil
  ) {
    self.players = urls.map { url in
      let item = AVPlayerItem(url: url)
      // 倍速再生や長押し2倍速でもピッチが変わらないようスペクトラル補正を使う。
      item.audioTimePitchAlgorithm = .spectral
      let player = AVPlayer(playerItem: item)
      // 一斉スタート（setRate(_:time:atHostTime:)）を使うための前提。
      // 既定のままだとプレイヤーが自分の判断で再生開始を遅らせるので同期が崩れる。
      player.automaticallyWaitsToMinimizeStalling = false
      // 各プレイヤーの時間軸を共通のホストクロックに合わせる。
      player.sourceClock = CMClockGetHostTimeClock()
      return player
    }
    if let timelineMappings, timelineMappings.count == urls.count {
      self.timelineMappings = timelineMappings.map(Optional.some)
    } else {
      self.timelineMappings = Array(repeating: nil, count: urls.count)
    }
    self.commonTimelineDuration = commonTimelineDuration.flatMap {
      $0.isFinite && $0 > 0 ? $0 : nil
    }
    observeItemStatuses()
    observeLeadPlayer()
  }

  // MARK: - 状態

  var isEmpty: Bool { players.isEmpty }

  var isPlaying: Bool { shouldBePlaying }

  /// テスト・デバッグ用の現在の代表プレイヤーインデックス。
  var currentLeadPlayerIndex: Int? { leadPlayerIndex }

  /// 失敗していない有効なプレイヤー（元の配列上のインデックス付き）。
  private var activePlayers: [(index: Int, player: AVPlayer)] {
    players.enumerated().compactMap { index, player in
      guard !failedPlayerIndices.contains(index),
            let item = player.currentItem,
            item.status != .failed else {
        return nil
      }
      return (index: index, player: player)
    }
  }

  var isReadyForPlayback: Bool {
    activePlayers.contains { $0.player.currentItem?.status == .readyToPlay }
  }

  var canPlayFastForward: Bool {
    activePlayers.contains {
      $0.player.currentItem?.status == .readyToPlay
        && ($0.player.currentItem?.canPlayFastForward ?? false)
    }
  }

  /// いちばん進んでいるプレイヤーと遅れているプレイヤーの開き（秒）。
  /// 長く流していると、デコードの取りこぼしぶんだけ少しずつ開いていく。
  /// 既に終端に達した短い動画や失敗アイテムは除外する。
  var drift: Double {
    let times = activePlayers.compactMap { entry -> Double? in
      let seconds = entry.player.currentTime().seconds
      guard seconds.isFinite else { return nil }
      if let duration = entry.player.currentItem?.duration.seconds,
         duration.isFinite, duration > 0, seconds >= duration - 0.05 {
        return nil
      }
      return logicalTime(forVideoTime: seconds, playerIndex: entry.index)
    }
    guard let earliest = times.min(), let latest = times.max() else { return 0 }
    return latest - earliest
  }

  // MARK: - 再生速度・一時ブースト

  func setPlaybackRate(_ rate: Double) {
    let clamped = min(max(rate, 0.25), 4.0)
    playbackRate = clamped
    let effective = Float(effectiveRate)
    for entry in activePlayers {
      entry.player.defaultRate = effective
      if shouldBePlaying && temporaryRate == nil && syncStartTask == nil && !hasReachedEnd(entry.player) {
        entry.player.rate = effective
      }
    }
  }

  func beginTemporaryRate(_ rate: Double) {
    let clamped = min(max(rate, 0.25), 4.0)
    temporaryRate = clamped
    let rateFloat = Float(clamped)
    for entry in activePlayers {
      entry.player.defaultRate = rateFloat
    }
    if shouldBePlaying {
      if syncStartTask == nil {
        for entry in activePlayers where !hasReachedEnd(entry.player) {
          entry.player.rate = rateFloat
        }
      }
    } else {
      play()
    }
  }

  func endTemporaryRate(restoresPause: Bool) {
    guard temporaryRate != nil else { return }
    temporaryRate = nil
    let baseFloat = Float(playbackRate)
    for entry in activePlayers {
      entry.player.defaultRate = baseFloat
    }
    if restoresPause {
      pause()
    } else if shouldBePlaying {
      if syncStartTask == nil {
        for entry in activePlayers where !hasReachedEnd(entry.player) {
          entry.player.rate = baseFloat
        }
      }
    }
  }

  private func hasReachedEnd(_ player: AVPlayer) -> Bool {
    guard let duration = player.currentItem?.duration.seconds,
          duration.isFinite, duration > 0 else { return false }
    let current = player.currentTime().seconds
    return current.isFinite && current >= duration - 0.05
  }

  // MARK: - 再生

  func play() {
    invalidatePendingRelativeSeek()
    if hasPositionedOnTimeline {
      startInSync()
    } else {
      hasPositionedOnTimeline = true
      startInSync { [weak self] player in
        guard let self else { return nil }
        return self.targetTime(for: player, logicalTime: 0)
      }
    }
  }

  /// 共通タイムラインの指定位置から，全プレイヤーを一斉に再生する．
  func startInSync(
    atTimelineTime seconds: Double,
    onStarted: (@MainActor () -> Void)? = nil
  ) {
    let upperBound = commonTimelineDuration ?? shortestFiniteDuration() ?? seconds
    let targetSeconds = min(max(0, seconds), max(0, upperBound))
    hasPositionedOnTimeline = true
    didSignalTimelineEnd = false
    startInSync(
      seek: { [weak self] player in
        guard let self else { return nil }
        return self.targetTime(for: player, logicalTime: targetSeconds)
      },
      onStarted: onStarted
    )
  }

  func pause() {
    shouldBePlaying = false
    invalidatePendingRelativeSeek()
    syncStartTask?.cancel()
    syncStartTask = nil
    stopDriftMonitor()
    players.forEach { $0.pause() }
  }

  /// 全プレイヤーを同じ瞬間に走らせる。`seek` を渡すと、まずその位置へ揃えてから開始する。
  func startInSync(
    seek target: (@MainActor (AVPlayer) -> CMTime?)? = nil,
    onStarted: (@MainActor () -> Void)? = nil
  ) {
    syncStartTask?.cancel()
    stopDriftMonitor()
    scanFailedPlayers()
    let initialActive = activePlayers
    guard !initialActive.isEmpty else {
      shouldBePlaying = false
      return
    }
    shouldBePlaying = true

    // 走ったまま準備を進めると、その間に各プレイヤーが進んでしまって揃わない。
    for entry in initialActive {
      entry.player.pause()
      entry.player.currentItem?.cancelPendingSeeks()
    }

    syncStartTask = Task { @MainActor [weak self] in
      guard let self else { return }

      // 1. Ready 待ちを先に行い、.failed / nil アイテムを 5 秒待たずに即座に除外する。
      //    未読み込み・失敗アイテムへ先に seek を投げると完了ハンドラが返らず詰まることがある。
      await self.waitUntilAllReady()
      if Task.isCancelled { return }

      let readyActive = self.activePlayers
      guard !readyActive.isEmpty else {
        self.shouldBePlaying = false
        self.syncStartTask = nil
        onStarted?()
        return
      }

      // 2. 有効かつ再生準備済みのプレイヤーのみシーク先を計算し、並列にシーク実行
      let seekTargets: [(index: Int, player: AVPlayer, time: CMTime?)] = readyActive.map { entry in
        (index: entry.index, player: entry.player, time: target?(entry.player))
      }
      await withTaskGroup(of: Void.self) { group in
        for entry in seekTargets {
          guard let time = entry.time else { continue }
          let playerIndex = entry.index
          group.addTask { @MainActor [weak self] in
            guard let self, self.players.indices.contains(playerIndex) else { return }
            await self.players[playerIndex].seek(
              to: time,
              toleranceBefore: .zero,
              toleranceAfter: .zero
            )
          }
        }
      }
      if Task.isCancelled { return }

      let prerollActive = self.activePlayers
      guard !prerollActive.isEmpty else {
        self.shouldBePlaying = false
        self.syncStartTask = nil
        onStarted?()
        return
      }

      // 3. 全有効プレイヤーの preroll を現在の実効速度で並列実行
      let prerollRate = Float(self.effectiveRate)
      await withTaskGroup(of: Void.self) { group in
        for entry in prerollActive {
          let playerIndex = entry.index
          group.addTask { @MainActor [weak self] in
            guard let self, self.players.indices.contains(playerIndex) else { return }
            _ = await self.players[playerIndex].preroll(atRate: prerollRate)
          }
        }
      }
      if Task.isCancelled { return }

      let finalActive = self.activePlayers
      guard !finalActive.isEmpty else {
        self.shouldBePlaying = false
        self.syncStartTask = nil
        onStarted?()
        return
      }

      let finalPlayers = finalActive.map(\.player)
      let finalSeekTargets = seekTargets.filter { candidate in
        finalActive.contains { $0.index == candidate.index }
      }.map { (player: $0.player, time: $0.time) }

      // `pause()` は1本ずつ止まるので、止まった位置が数十ミリ秒ばらつく（実測 0.03 秒）。
      // ここで `.invalid`（＝各自がいま指している位置から）で走らせると、そのばらつきが
      // 固定されたうえ一時停止のたびに積み上がる（実測: 一時停止と再生を5往復して 0.34 秒）。
      // 開始位置を明示して揃えれば、同じ5往復でも 0.07 秒に収まる。
      let alignment = Self.alignmentTime(
        for: finalSeekTargets,
        players: finalPlayers
      )

      let activeRate = Float(self.effectiveRate)
      let startHostTime =
        CMClockGetTime(CMClockGetHostTimeClock())
        + CMTime(seconds: Self.syncStartLeadSeconds, preferredTimescale: 600)
      for entry in finalActive {
        entry.player.defaultRate = activeRate
        entry.player.setRate(activeRate, time: alignment, atHostTime: startHostTime)
      }
      self.syncStartTask = nil
      self.startDriftMonitor()
      onStarted?()
    }
  }

  /// 全員へ同じ絶対時刻を指定したシークなら，再開位置にもその時刻を明示する．
  /// 動画ごとに異なる割合シークでは，それぞれのシーク先を維持するため `.invalid` を使う．
  private static func alignmentTime(
    for seekTargets: [(player: AVPlayer, time: CMTime?)],
    players: [AVPlayer]
  ) -> CMTime {
    let requestedSeconds = seekTargets.compactMap { entry -> Double? in
      guard let time = entry.time, time.seconds.isFinite else { return nil }
      return time.seconds
    }
    guard !requestedSeconds.isEmpty else { return commonStartTime(of: players) }
    guard requestedSeconds.count == players.count,
      let earliest = requestedSeconds.min(),
      let latest = requestedSeconds.max(),
      latest - earliest <= 1.0 / 600.0
    else {
      return .invalid
    }
    return CMTime(seconds: earliest, preferredTimescale: 600)
  }

  /// そろえにいく開きの上限。これを超えていたら位置には触らない。
  ///
  /// そろえるのは「一時停止のたびに出る数十ミリ秒のばらつき」を消すため。
  /// 同時再生は動画ごとに尺が違い、短いものが終われば位置が何十秒も開くが、
  /// それは直すべきずれではない（そこへ巻き戻すと長いほうが逆再生したように見える）。
  private static let maxAlignableSpread: Double = 1.0

  /// 一斉スタートの基準にする位置。いちばん遅れているものに合わせる
  /// （進んでいるほうへ合わせると、遅れている側が前へ飛んで数フレーム抜ける）。
  /// そろえる根拠がないときは `.invalid`＝各自がいま指している位置のまま走らせる。
  private static func commonStartTime(of players: [AVPlayer]) -> CMTime {
    // 最後まで行ったものはそこで止まったままなので、基準から外す。
    let seconds = players.compactMap { player -> Double? in
      let value = player.currentTime().seconds
      guard value.isFinite else { return nil }
      if let duration = player.currentItem?.duration.seconds, duration.isFinite,
        value >= duration - 0.05
      {
        return nil
      }
      return value
    }
    guard let earliest = seconds.min(), let latest = seconds.max() else { return .invalid }
    guard latest - earliest <= maxAlignableSpread else { return .invalid }
    return CMTime(seconds: earliest, preferredTimescale: 600)
  }

  // MARK: - 自動ドリフト監視と補正

  enum DriftCorrectionAction: Equatable {
    case none
    case microAdjustRates([Int: Float])
    case hardResync
  }

  /// 基準プレイヤーのタイムライン時刻と各プレイヤーの時刻・尺から、
  /// 速度微調整で追いつかせるか再同期するかを判定する。
  static func evaluateDrift(
    referenceTimelineTime: TimeInterval,
    playerTimelineTimes: [Int: TimeInterval],
    playerDurations: [Int: TimeInterval?],
    baseRate: Double,
    microThreshold: TimeInterval = 0.03,
    hardResyncThreshold: TimeInterval = 0.15,
    maxRateAdjustmentFraction: Double = 0.03
  ) -> DriftCorrectionAction {
    guard referenceTimelineTime.isFinite, baseRate > 0 else { return .none }

    var drifts: [Int: TimeInterval] = [:]
    var maxAbsDrift: TimeInterval = 0

    for (index, playerTime) in playerTimelineTimes {
      guard playerTime.isFinite else { continue }
      if let maybeDuration = playerDurations[index],
         let duration = maybeDuration,
         duration.isFinite, duration > 0,
         referenceTimelineTime >= duration - 0.05 {
        continue
      }
      let delta = playerTime - referenceTimelineTime
      drifts[index] = delta
      maxAbsDrift = max(maxAbsDrift, abs(delta))
    }

    guard !drifts.isEmpty else { return .none }
    if maxAbsDrift >= hardResyncThreshold {
      return .hardResync
    }
    guard maxAbsDrift >= microThreshold else {
      return .none
    }

    var rates: [Int: Float] = [:]
    for (index, delta) in drifts {
      if abs(delta) < microThreshold * 0.5 {
        rates[index] = Float(baseRate)
      } else {
        let ratio = min(1.0, abs(delta) / max(hardResyncThreshold, 1e-6))
        let fraction = ratio * maxRateAdjustmentFraction
        // 進んでいれば少し遅く（-）、遅れていれば少し速く（+）して滑らかに寄せる。
        let sign: Double = delta > 0 ? -1.0 : 1.0
        let adjusted = max(0.1, baseRate * (1.0 + sign * fraction))
        rates[index] = Float(adjusted)
      }
    }
    return .microAdjustRates(rates)
  }

  private func startDriftMonitor() {
    driftMonitorTask?.cancel()
    guard activePlayers.count > 1 else { return }
    driftMonitorTask = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: Self.driftMonitorIntervalNanoseconds)
        guard let self, !Task.isCancelled else { return }
        guard self.shouldBePlaying, self.syncStartTask == nil else { continue }
        self.applyDriftCorrectionTick()
      }
    }
  }

  private func stopDriftMonitor() {
    driftMonitorTask?.cancel()
    driftMonitorTask = nil
  }

  private func applyDriftCorrectionTick() {
    scanFailedPlayers()
    let active = activePlayers
    guard active.count > 1 else { return }

    let referenceTime = referenceCurrentTime()
    var times: [Int: TimeInterval] = [:]
    var durations: [Int: TimeInterval?] = [:]
    for entry in active {
      let seconds = entry.player.currentTime().seconds
      if seconds.isFinite {
        times[entry.index] = logicalTime(forVideoTime: seconds, playerIndex: entry.index)
      }
      if let itemDuration = entry.player.currentItem?.duration.seconds, itemDuration.isFinite, itemDuration > 0 {
        durations[entry.index] = max(0, logicalTime(forVideoTime: itemDuration, playerIndex: entry.index))
      } else {
        durations[entry.index] = nil
      }
    }

    switch Self.evaluateDrift(
      referenceTimelineTime: referenceTime,
      playerTimelineTimes: times,
      playerDurations: durations,
      baseRate: effectiveRate
    ) {
    case .none:
      let target = Float(effectiveRate)
      for entry in active where !hasReachedEnd(entry.player) {
        if abs(entry.player.rate - target) > 0.001 {
          entry.player.rate = target
        }
      }
    case .microAdjustRates(let rates):
      for entry in active where !hasReachedEnd(entry.player) {
        if let nudged = rates[entry.index] {
          entry.player.rate = nudged
        }
      }
    case .hardResync:
      startInSync(atTimelineTime: referenceTime)
    }
  }

  /// ずれが `threshold` 秒を超えていたら、いちばん進んでいる位置へ全員を揃え直す。
  ///
  /// 揃え直すと preroll のぶんだけ一瞬引っかかるので、
  /// 見て分かるほど開いたときにだけ呼ぶ（普段のわずかなずれは放っておくほうが滑らか）。
  @discardableResult
  func resyncIfDrifting(threshold: Double) -> Bool {
    guard isPlaying, drift > threshold else { return false }
    let latest =
      activePlayers.compactMap { entry -> Double? in
        let seconds = entry.player.currentTime().seconds
        return seconds.isFinite ? logicalTime(forVideoTime: seconds, playerIndex: entry.index) : nil
      }.max() ?? 0
    startInSync(atTimelineTime: latest)
    return true
  }

  // MARK: - Failed 検知と Ready 待ち

  private func observeItemStatuses() {
    for (index, player) in players.enumerated() {
      guard let item = player.currentItem else {
        markPlayerFailed(at: index)
        continue
      }
      item.publisher(for: \.status)
        .sink { [weak self] status in
          guard let self, status == .failed else { return }
          self.markPlayerFailed(at: index)
        }
        .store(in: &statusCancellables)
    }
  }

  private func scanFailedPlayers() {
    for (index, player) in players.enumerated() where !failedPlayerIndices.contains(index) {
      if player.currentItem == nil || player.currentItem?.status == .failed {
        markPlayerFailed(at: index)
      }
    }
  }

  private func markPlayerFailed(at index: Int) {
    guard players.indices.contains(index), !failedPlayerIndices.contains(index) else { return }
    failedPlayerIndices.insert(index)
    let player = players[index]
    player.pause()
    player.currentItem?.cancelPendingSeeks()
    onPlayerFailed?(index, player.currentItem?.error)
    if leadPlayerIndex == index {
      reelectLeadPlayerSynchronously()
    }
  }

  /// 全有効プレイヤーの `currentItem` が再生可能になるまで待つ（上限つき）。
  /// `.failed` や `currentItem == nil` は 5 秒待たずに即座に除外して抜ける。
  private func waitUntilAllReady() async {
    let deadline = Date().addingTimeInterval(Self.readyTimeoutSeconds)
    while Date() < deadline {
      if Task.isCancelled { return }
      scanFailedPlayers()
      let remaining = activePlayers
      if remaining.isEmpty { return }
      if remaining.allSatisfy({ $0.player.currentItem?.status == .readyToPlay }) { return }
      try? await Task.sleep(nanoseconds: 25_000_000)
    }
  }

  // MARK: - シーク

  /// 再生中なら一斉スタートし直し、停止中ならシークだけして止まったままにする。
  func applySeek(
    _ target: @escaping @MainActor (AVPlayer) -> CMTime?,
    onCompleted: (@MainActor () -> Void)? = nil
  ) {
    invalidatePendingRelativeSeek()
    hasPositionedOnTimeline = true
    didSignalTimelineEnd = false
    performSeek(target, onCompleted: onCompleted)
  }

  /// 内容で位置合わせした動画を，共通タイムライン上の同じ時刻へ移動する．
  func seekAll(
    toTimelineTime seconds: Double,
    onCompleted: (@MainActor () -> Void)? = nil
  ) {
    let upperBound = commonTimelineDuration ?? shortestFiniteDuration() ?? seconds
    let targetSeconds = min(max(0, seconds), max(0, upperBound))
    applySeek(
      { [weak self] player in
        guard let self else { return nil }
        return self.targetTime(for: player, logicalTime: targetSeconds)
      },
      onCompleted: onCompleted
    )
  }

  private func performSeek(
    _ target: @escaping @MainActor (AVPlayer) -> CMTime?,
    onCompleted: (@MainActor () -> Void)? = nil
  ) {
    guard !shouldBePlaying else {
      startInSync(seek: target, onStarted: onCompleted)
      return
    }
    syncStartTask?.cancel()
    scanFailedPlayers()
    let active = activePlayers
    for entry in active {
      entry.player.currentItem?.cancelPendingSeeks()
    }
    let seekTargets = active.map { entry in (index: entry.index, time: target(entry.player)) }
    syncStartTask = Task { @MainActor [weak self] in
      guard let self else { return }
      await withTaskGroup(of: Void.self) { group in
        for entry in seekTargets {
          guard let time = entry.time else { continue }
          let playerIndex = entry.index
          group.addTask { @MainActor [weak self] in
            guard let self, self.players.indices.contains(playerIndex) else { return }
            await self.players[playerIndex].seek(
              to: time,
              toleranceBefore: .zero,
              toleranceAfter: .zero
            )
          }
        }
      }
      if Task.isCancelled { return }
      self.syncStartTask = nil
      onCompleted?()
    }
  }

  func seekAll(by seconds: Double) {
    let base = pendingRelativeSeekSeconds ?? referenceCurrentTime()
    guard base.isFinite else { return }

    let unclampedTarget = max(0, base + seconds)
    let targetSeconds: Double
    if let shortestDuration = shortestFiniteDuration() {
      targetSeconds = min(unclampedTarget, shortestDuration)
    } else {
      targetSeconds = unclampedTarget
    }

    relativeSeekRequestID &+= 1
    let requestID = relativeSeekRequestID
    pendingRelativeSeekSeconds = targetSeconds
    hasPositionedOnTimeline = true
    didSignalTimelineEnd = false
    performSeek({ [weak self] player in
      guard let self else { return nil }
      return self.targetTime(for: player, logicalTime: targetSeconds)
    }) { [weak self] in
      guard let self, self.relativeSeekRequestID == requestID else { return }
      self.pendingRelativeSeekSeconds = nil
    }
  }

  /// シークバーの監視対象と同じ代表動画を基準にし，全員の微小なずれを持ち越さない．
  /// 差分切り替えの拍同期など，再生中の共通タイムライン時刻を正確に読む．
  func currentTimelineTime() -> Double {
    referenceCurrentTime()
  }

  private func referenceCurrentTime() -> Double {
    if let leadPlayer,
      let index = leadPlayerIndex,
      !failedPlayerIndices.contains(index)
    {
      let seconds = leadPlayer.currentTime().seconds
      if seconds.isFinite {
        return max(0, logicalTime(forVideoTime: seconds, playerIndex: index))
      }
    }
    return activePlayers.compactMap { entry -> Double? in
      let seconds = entry.player.currentTime().seconds
      return seconds.isFinite
        ? max(0, logicalTime(forVideoTime: seconds, playerIndex: entry.index))
        : nil
    }.min() ?? 0
  }

  private func shortestFiniteDuration() -> Double? {
    if let commonTimelineDuration { return commonTimelineDuration }
    return activePlayers.compactMap { entry -> Double? in
      guard let seconds = entry.player.currentItem?.duration.seconds,
        seconds.isFinite,
        seconds > 0
      else { return nil }
      return max(0, logicalTime(forVideoTime: seconds, playerIndex: entry.index))
    }.min()
  }

  private func invalidatePendingRelativeSeek() {
    relativeSeekRequestID &+= 1
    pendingRelativeSeekSeconds = nil
  }

  func seekAll(toPercentage percentage: Double) {
    if let commonTimelineDuration {
      seekAll(toTimelineTime: commonTimelineDuration * min(max(percentage, 0), 1))
      return
    }
    applySeek { player in
      guard let duration = player.currentItem?.duration, duration.seconds > 0 else { return nil }
      return CMTime(seconds: duration.seconds * percentage, preferredTimescale: 600)
    }
  }

  /// 全動画を同じ秒数（最短動画の範囲内）へランダムシークする。
  func seekAllToRandomTime() {
    let shortestDuration = shortestFiniteDuration() ?? 0
    guard shortestDuration > 0 else { return }
    seekAll(toTimelineTime: Double.random(in: 0..<shortestDuration))
  }

  // MARK: - 代表プレイヤー選出と監視・後始末

  /// 共通シークバーの基準にすべき代表プレイヤー（最も長い有効動画）を選ぶ純粋関数。
  static func selectLeadPlayerIndex(
    durations: [TimeInterval?],
    failedIndices: Set<Int>
  ) -> Int? {
    var bestIndex: Int?
    var bestDuration: TimeInterval = -1
    var firstValidIndex: Int?

    for (index, rawDuration) in durations.enumerated() where !failedIndices.contains(index) {
      if firstValidIndex == nil {
        firstValidIndex = index
      }
      if let duration = rawDuration, duration.isFinite, duration > 0, duration > bestDuration {
        bestDuration = duration
        bestIndex = index
      }
    }
    return bestIndex ?? firstValidIndex
  }

  /// 共通シークバーは1本ぶんの時間軸で足りるので、いちばん長い動画だけを見張る。
  /// 初期化直後は `duration` が NaN のことが多いため、まず暫定で取り付けてから
  /// 非同期で全アセットの `duration` を読み込み、最長の有効動画へ差し替える。
  private func observeLeadPlayer() {
    reelectLeadPlayerSynchronously()
    guard commonTimelineDuration == nil, players.count > 1 else { return }

    leadElectionTask?.cancel()
    let playerCount = players.count
    leadElectionTask = Task { @MainActor [weak self] in
      guard let self else { return }
      var loadedDurations: [TimeInterval?] = Array(repeating: nil, count: playerCount)

      await withTaskGroup(of: (Int, TimeInterval?).self) { group in
        for index in 0..<playerCount {
          guard !self.failedPlayerIndices.contains(index),
                let item = self.players[index].currentItem,
                item.status != .failed else {
            continue
          }
          let asset = item.asset
          group.addTask {
            guard let cmDuration = try? await asset.load(.duration) else {
              return (index, nil)
            }
            let seconds = cmDuration.seconds
            return (index, seconds.isFinite && seconds > 0 ? seconds : nil)
          }
        }
        for await (index, duration) in group {
          loadedDurations[index] = duration
        }
      }

      if Task.isCancelled { return }
      self.scanFailedPlayers()

      // 既に AVPlayerItem 側で判明している尺も合算する
      for (index, player) in self.players.enumerated() where loadedDurations[index] == nil {
        if let seconds = player.currentItem?.duration.seconds, seconds.isFinite, seconds > 0 {
          loadedDurations[index] = seconds
        }
      }

      if let bestIndex = Self.selectLeadPlayerIndex(
        durations: loadedDurations,
        failedIndices: self.failedPlayerIndices
      ), bestIndex != self.leadPlayerIndex {
        self.attachLeadPlayer(at: bestIndex, knownDuration: loadedDurations[bestIndex])
      } else if let currentIndex = self.leadPlayerIndex,
                let knownDuration = loadedDurations[currentIndex] {
        self.onDurationUpdate?(self.commonTimelineDuration ?? knownDuration)
      }
      self.leadElectionTask = nil
    }
  }

  private func reelectLeadPlayerSynchronously() {
    let durations = players.map { $0.currentItem?.duration.seconds }
    guard let chosen = Self.selectLeadPlayerIndex(
      durations: durations,
      failedIndices: failedPlayerIndices
    ) else {
      detachLeadPlayer()
      return
    }
    if chosen != leadPlayerIndex {
      attachLeadPlayer(at: chosen, knownDuration: durations[chosen])
    }
  }

  private func detachLeadPlayer() {
    leadDurationCancellable?.cancel()
    leadDurationCancellable = nil
    if let leadTimeObserver {
      leadPlayer?.removeTimeObserver(leadTimeObserver)
      self.leadTimeObserver = nil
    }
    if let endObserver {
      NotificationCenter.default.removeObserver(endObserver)
      self.endObserver = nil
    }
    leadPlayer = nil
    leadPlayerIndex = nil
  }

  private func attachLeadPlayer(at index: Int, knownDuration: TimeInterval?) {
    guard players.indices.contains(index) else { return }
    detachLeadPlayer()

    let leadPlayer = players[index]
    self.leadPlayer = leadPlayer
    self.leadPlayerIndex = index

    if let knownDuration, knownDuration.isFinite, knownDuration > 0 {
      onDurationUpdate?(commonTimelineDuration ?? knownDuration)
    }

    leadDurationCancellable = leadPlayer.publisher(for: \.currentItem?.duration)
      .compactMap { $0?.seconds }
      .filter { !$0.isNaN && $0 > 0 }
      .sink { [weak self] duration in
        guard let self else { return }
        self.onDurationUpdate?(self.commonTimelineDuration ?? duration)
      }

    leadTimeObserver = leadPlayer.addPeriodicTimeObserver(
      forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
    ) { [weak self] time in
      Task { @MainActor [weak self] in
        guard let self else { return }
        let logicalTime = max(
          0,
          self.logicalTime(forVideoTime: time.seconds, playerIndex: index)
        )
        self.onTimeUpdate?(logicalTime)
        if let duration = self.commonTimelineDuration,
          logicalTime >= duration - 0.05,
          !self.didSignalTimelineEnd
        {
          self.didSignalTimelineEnd = true
          self.onPlayToEnd?()
        }
      }
    }

    if commonTimelineDuration == nil {
      endObserver = NotificationCenter.default.addObserver(
        forName: .AVPlayerItemDidPlayToEndTime,
        object: leadPlayer.currentItem,
        queue: .main
      ) { [weak self] _ in
        Task { @MainActor [weak self] in
          self?.onPlayToEnd?()
        }
      }
    }
  }

  /// 再生中でも後から音声相関（GCC-PHAT）などのタイムラインアライメントを差し替え適用する．
  func applyTimelineAlignment(
    mappings: [VariantTimelineMapping?],
    commonTimelineDuration: TimeInterval?,
    seekTo logicalTime: TimeInterval = 0
  ) {
    if mappings.count == players.count {
      self.timelineMappings = mappings
    } else {
      self.timelineMappings = (0..<players.count).map { index in
        mappings.indices.contains(index) ? mappings[index] : nil
      }
    }
    self.commonTimelineDuration = commonTimelineDuration.flatMap {
      $0.isFinite && $0 > 0 ? $0 : nil
    }
    hasPositionedOnTimeline = !self.timelineMappings.allSatisfy { $0 == nil }
    didSignalTimelineEnd = false

    if let leadPlayerIndex {
      let currentLeadDuration = players[leadPlayerIndex].currentItem?.duration.seconds
      attachLeadPlayer(at: leadPlayerIndex, knownDuration: currentLeadDuration)
    } else {
      observeLeadPlayer()
    }
    if let resolvedDuration = self.commonTimelineDuration ?? shortestFiniteDuration() {
      onDurationUpdate?(resolvedDuration)
    }
    if !players.isEmpty {
      seekAll(toTimelineTime: logicalTime)
    }
  }

  /// タイムラインアライメントを解除し，全動画を各ファイルの 0 秒基準へ戻す．
  func resetTimelineAlignment(seekTo logicalTime: TimeInterval = 0) {
    applyTimelineAlignment(
      mappings: Array(repeating: nil, count: players.count),
      commonTimelineDuration: nil,
      seekTo: logicalTime
    )
  }

  private func targetTime(for player: AVPlayer, logicalTime: TimeInterval) -> CMTime? {
    guard let index = players.firstIndex(where: { $0 === player }) else { return nil }
    return CMTime(
      seconds: videoTime(forLogicalTime: logicalTime, playerIndex: index),
      preferredTimescale: 600
    )
  }

  private func videoTime(
    forLogicalTime logicalTime: TimeInterval,
    playerIndex: Int
  ) -> TimeInterval {
    timelineMappings[playerIndex]?.videoTime(forLogicalTime: logicalTime)
      ?? logicalTime
  }

  private func logicalTime(
    forVideoTime videoTime: TimeInterval,
    playerIndex: Int
  ) -> TimeInterval {
    timelineMappings[playerIndex]?.logicalTime(forVideoTime: videoTime)
      ?? videoTime
  }

  func cleanup() {
    shouldBePlaying = false
    invalidatePendingRelativeSeek()
    syncStartTask?.cancel()
    syncStartTask = nil
    leadElectionTask?.cancel()
    leadElectionTask = nil
    stopDriftMonitor()
    statusCancellables.removeAll()
    detachLeadPlayer()
    onTimeUpdate = nil
    onDurationUpdate = nil
    onPlayToEnd = nil
    onPlayerFailed = nil
    players.forEach { $0.pause() }
  }
}
