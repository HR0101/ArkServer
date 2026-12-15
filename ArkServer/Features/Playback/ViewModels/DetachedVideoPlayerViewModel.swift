import AVFoundation
import Combine
import Foundation
import Observation

/// 独立ウィンドウごとの再生状態・音量・ミュート・速度・ループを保持する ViewModel（#124）。
/// 複数ウィンドウを開いても設定が干渉しないよう、グローバルの UserDefaults やメインプレイヤー状態には書き込まない。
/// `@Observable` で，画面は `@State` で持つ（#109）。`init` では何もしない（プレイヤーを作るのは `setupPlayer()`）。
@MainActor
@Observable
final class DetachedVideoPlayerViewModel {
  let request: DetachedPlaybackRequest
  @ObservationIgnored private let registry: DetachedPlaybackRegistry

  private(set) var player: AVPlayer?
  var currentTime: Double = 0
  var duration: Double
  var isPlaying = false
  var volume: Float = 1.0 {
    didSet {
      let clamped = min(max(volume, 0), 1)
      if volume != clamped {
        volume = clamped
        return
      }
      player?.volume = clamped
    }
  }
  var isMuted: Bool = false {
    didSet {
      player?.isMuted = isMuted
    }
  }
  private(set) var playbackRate: Double = 1.0
  var isLoopEnabled: Bool = false
  var fillsScreen: Bool = false

  var videoGravity: AVLayerVideoGravity {
    fillsScreen ? .resizeAspectFill : .resizeAspect
  }

  @ObservationIgnored private var timeObserver: Any?
  @ObservationIgnored private var observedPlayer: AVPlayer?
  @ObservationIgnored private var endObserver: NSObjectProtocol?
  @ObservationIgnored private var cancellables = Set<AnyCancellable>()
  @ObservationIgnored private var isRegistered = false

  init(
    request: DetachedPlaybackRequest,
    registry: DetachedPlaybackRegistry = .shared
  ) {
    self.request = request
    self.registry = registry
    self.duration = request.duration > 0 ? request.duration : 1.0
  }

  func setupPlayer() {
    guard player == nil else { return }

    let url = URL(fileURLWithPath: request.filePath)
    let item = AVPlayerItem(url: url)
    item.audioTimePitchAlgorithm = .spectral

    let newPlayer = AVPlayer(playerItem: item)
    newPlayer.automaticallyWaitsToMinimizeStalling = false
    newPlayer.volume = volume
    newPlayer.isMuted = isMuted
    newPlayer.defaultRate = Float(playbackRate)
    self.player = newPlayer

    registry.register(request)
    isRegistered = true

    observe(newPlayer, item: item)

    if let start = request.initialStartTime, start.isFinite, start > 0 {
      seek(toSeconds: start)
    }
    play()
  }

  func play() {
    guard let player else { return }
    player.playImmediately(atRate: Float(playbackRate))
    isPlaying = true
  }

  func pause() {
    guard let player else { return }
    player.pause()
    isPlaying = false
  }

  func togglePlayPause() {
    if isPlaying {
      pause()
    } else {
      play()
    }
  }

  func seek(toSeconds seconds: Double) {
    let validDuration = max(duration, 0)
    let clamped = seconds.isFinite ? min(max(seconds, 0), validDuration) : 0
    currentTime = clamped
    player?.seek(
      to: CMTime(seconds: clamped, preferredTimescale: 600),
      toleranceBefore: .zero,
      toleranceAfter: .zero
    )
  }

  func seek(by deltaSeconds: Double) {
    guard deltaSeconds.isFinite else { return }
    let base = player?.currentTime().seconds
    let origin = (base?.isFinite == true) ? base! : currentTime
    seek(toSeconds: origin + deltaSeconds)
  }

  func adjustVolume(by delta: Float) {
    guard delta.isFinite else { return }
    let updated = min(max(volume + delta, 0), 1)
    if isMuted, delta > 0 { isMuted = false }
    volume = updated
  }

  func toggleMute() {
    isMuted.toggle()
  }

  func setPlaybackRate(_ rate: Double) {
    let clamped = min(max(rate, 0.25), 4.0)
    playbackRate = clamped
    guard let player else { return }
    player.defaultRate = Float(clamped)
    if player.rate != 0 {
      player.rate = Float(clamped)
    }
  }

  func toggleLoop() {
    isLoopEnabled.toggle()
  }

  func toggleFillsScreen() {
    fillsScreen.toggle()
  }

  func cleanup() {
    if let observer = timeObserver, let observedPlayer {
      observedPlayer.removeTimeObserver(observer)
    }
    timeObserver = nil
    observedPlayer = nil
    if let endObserver {
      NotificationCenter.default.removeObserver(endObserver)
      self.endObserver = nil
    }
    cancellables.removeAll()
    player?.pause()
    player = nil
    isPlaying = false
    if isRegistered {
      registry.unregister(windowID: request.id)
      isRegistered = false
    }
  }

  private func observe(_ player: AVPlayer, item: AVPlayerItem) {
    observedPlayer = player

    item.publisher(for: \.duration)
      .compactMap(\.seconds)
      .filter { $0.isFinite && $0 > 0 }
      .sink { [weak self] seconds in
        Task { @MainActor [weak self] in
          self?.duration = seconds
        }
      }
      .store(in: &cancellables)

    player.publisher(for: \.rate)
      .sink { [weak self] rate in
        Task { @MainActor [weak self] in
          self?.isPlaying = rate != 0
        }
      }
      .store(in: &cancellables)

    timeObserver = player.addPeriodicTimeObserver(
      forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
      queue: .main
    ) { [weak self] time in
      Task { @MainActor [weak self] in
        guard let self else { return }
        let sec = time.seconds
        if sec.isFinite {
          self.currentTime = max(0, sec)
        }
      }
    }

    endObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime,
      object: item,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self else { return }
        if self.isLoopEnabled {
          self.seek(toSeconds: 0)
          self.play()
        } else {
          self.isPlaying = false
        }
      }
    }
  }
}
