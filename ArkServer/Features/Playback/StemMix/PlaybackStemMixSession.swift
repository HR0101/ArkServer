import AVFoundation
import Foundation
import Observation

/// 通常再生の画面のステムミキサー（#144）：声 / BGM / 環境音のフェーダー、声オートフォーカス、Living Pause。
///
/// `VideoPlayerViewModel` が持ち、プレイヤーの生成・項目の作成・後片付けのときに呼ぶ。
/// フェーダー・オートフォーカス・Living Pause の設定は保存して次回も使う。分離のオン・オフは、
/// 重い処理を勝手に始めないよう保存しない（プレイヤーを開くたびにオフから始まる）。
@MainActor
@Observable
final class PlaybackStemMixSession {
  var levels: StemFaderLevels {
    didSet { save() }
  }
  var isAutoFocusEnabled: Bool {
    didSet { save() }
  }
  var isLivingPauseEnabled: Bool {
    get { livingPause.isEnabled }
    set {
      livingPause.isEnabled = newValue
      if !newValue { pauseAudio.stop() }
      save()
    }
  }
  /// 分けた音を使うか。オンにすると、いまの動画の分離を始める。
  var isSeparationEnabled: Bool {
    get { mixer.isSeparationEnabled }
    set { mixer.setSeparationEnabled(newValue) }
  }

  let mixer: StemPlaybackMixer
  let livingPause: LivingPauseController
  @ObservationIgnored private let pauseAudio = LivingPauseAudioPlayer()
  @ObservationIgnored private var pauseTask: Task<Void, Never>?

  /// 一時停止してから Living Pause に入るまで（秒）。動画の切り替えなどの一瞬の停止では入らない。
  private static let pauseEntryDelayNanoseconds: UInt64 = 700_000_000

  static let levelsDefaultsKey = "player.stemMix.levels"
  static let autoFocusDefaultsKey = "player.stemMix.autoFocus"
  static let livingPauseDefaultsKey = "player.stemMix.livingPause"

  init(defaults: UserDefaults = .standard) {
    if let data = defaults.data(forKey: Self.levelsDefaultsKey),
       let stored = try? JSONDecoder().decode(StemFaderLevels.self, from: data) {
      levels = stored
    } else {
      levels = StemFaderLevels()
    }
    isAutoFocusEnabled = defaults.bool(forKey: Self.autoFocusDefaultsKey)
    // 一時停止の見た目が変わるので、既定はオフ（自分で入れた人だけに効かせる）。
    livingPause = LivingPauseController(isEnabled: defaults.bool(forKey: Self.livingPauseDefaultsKey))
    mixer = StemPlaybackMixer(attachesSourceTap: true)
    mixer.targetProvider = { [weak self] sample in
      guard let self else { return .passthrough }
      return self.target(for: sample)
    }
  }

  /// フェーダーとオートフォーカスから、再生位置での目標値を決める。
  func target(for sample: StemActivitySample) -> StemMixTarget {
    StemMixTarget(dynamic: StemDynamicMixer.resolve(
      levels: levels,
      autoFocusEnabled: isAutoFocusEnabled,
      speechActivity: sample.speech,
      climaxEnergy: sample.climax
    ))
  }

  // MARK: - プレイヤーとのつなぎ

  func bind(player: AVPlayer) { mixer.bind(player: player) }

  func prepare(_ item: AVPlayerItem) { mixer.prepare(item) }

  func unbind() {
    leavePause()
    mixer.unbind()
  }

  /// 再生・一時停止が切り替わったとき（画面から呼ぶ）。
  func playbackStateChanged(isPlaying: Bool, reduceMotion: Bool) {
    if isPlaying {
      leavePause()
      return
    }
    guard livingPause.isEnabled else { return }
    pauseTask?.cancel()
    pauseTask = Task { [weak self] in
      try? await Task.sleep(nanoseconds: Self.pauseEntryDelayNanoseconds)
      guard let self, !Task.isCancelled else { return }
      self.enterPause(reduceMotion: reduceMotion)
    }
  }

  private func enterPause(reduceMotion: Bool) {
    livingPause.enterPause(reduceMotion: reduceMotion)
    guard livingPause.isActive else { return }
    // 音の余韻は、止めた位置の分離が済んでいるときだけ。済んでいなければ微ズームだけにする
    // （元の音をループさせると声まで繰り返してしまう）。
    guard let time = mixer.mainTime, let source = mixer.livingPauseSource(at: time) else { return }
    pauseAudio.start(
      files: source.files,
      start: source.start,
      duration: source.duration,
      musicLevel: levels.bgm,
      ambienceLevel: levels.ambience,
      volume: livingPause.ambientLoopGain * mixer.mainVolume
    )
  }

  private func leavePause() {
    pauseTask?.cancel()
    pauseTask = nil
    if livingPause.isActive { livingPause.exitPause() }
    pauseAudio.stop()
  }

  private func save(defaults: UserDefaults = .standard) {
    if let data = try? JSONEncoder().encode(levels) {
      defaults.set(data, forKey: Self.levelsDefaultsKey)
    }
    defaults.set(isAutoFocusEnabled, forKey: Self.autoFocusDefaultsKey)
    defaults.set(livingPause.isEnabled, forKey: Self.livingPauseDefaultsKey)
  }
}
