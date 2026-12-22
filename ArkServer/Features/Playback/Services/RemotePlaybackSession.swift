import Combine
import Foundation
import Observation

struct RemotePlaybackSnapshot: Codable, Sendable {
  let isAvailable: Bool
  let videoID: String?
  let title: String?
  let currentTime: Double
  let duration: Double
  let isPlaying: Bool
  let volume: Double
  let isMuted: Bool
  let canPlayPrevious: Bool
  let canPlayNext: Bool

  nonisolated static let idle = RemotePlaybackSnapshot(
    isAvailable: false,
    videoID: nil,
    title: nil,
    currentTime: 0,
    duration: 0,
    isPlaying: false,
    volume: 1,
    isMuted: false,
    canPlayPrevious: false,
    canPlayNext: false
  )
}

enum RemotePlaybackAction: String, Codable, Sendable {
  case play
  case pause
  case togglePlayback
  case seekTo
  case seekBy
  case previous
  case next
  case setVolume
  case toggleMute
  case close
}

struct RemotePlaybackCommandRequest: Codable, Sendable {
  let action: RemotePlaybackAction
  let value: Double?
}

struct RemotePlaybackOpenRequest: Codable, Sendable {
  let videoID: String
  let albumID: String?
  /// 再生を始める位置（秒）。手元で観ていた続きを Mac へ渡すとき（#153）。省けば前回の続きから。
  var startSeconds: Double?
}

/// `@Observable`（#109）．画面へは `.environment` で渡す．画面が読む値は無い（つなぐ・外すだけ）．
@MainActor
@Observable
final class RemotePlaybackSession {
  nonisolated let snapshot = LockedBox(RemotePlaybackSnapshot.idle)
  /// 手元の端末との連携（#147・#152・#153）が読む，再生位置の写し。HTTP のスレッドから読む。
  nonisolated let companionClock = LockedBox(CompanionPlaybackClock.idle)
  /// 手元の端末との連携の状態（聴き手の一覧とリアクション）。Mac の再生画面がリアクションを読む。
  let companion = CompanionSession()

  /// いま操作の対象にしている再生画面。手元の端末との連携（`RemotePlaybackSession+Companion.swift`）も使う。
  @ObservationIgnored private(set) weak var activeViewModel: VideoPlayerViewModel?
  @ObservationIgnored private weak var playbackCoordinator: PlaybackCoordinator?
  @ObservationIgnored private var subscriptions = Set<AnyCancellable>()

  init(playbackCoordinator: PlaybackCoordinator) {
    self.playbackCoordinator = playbackCoordinator
    // 聴き手のいなくなったことに時間切れで気づいたときも，Mac の消音を戻す（#152）。
    companion.onListenerTransition = { [weak self] transition in
      self?.applyListenerTransition(transition)
    }
  }

  func attach(_ viewModel: VideoPlayerViewModel) {
    activeViewModel = viewModel
    subscriptions.removeAll()

    // VideoPlayerViewModel は @Observable（#109）。リモコンに出す値のどれかが変わるたびに，
    // 書き換わったあとの値で写しを作り直す（以前の @Published の購読は，書き換えの直前の値を読んでいた）。
    // 再生画面は弱参照で持つ（閉じた画面を，この見張りが持ち続けないように）。
    ObservationChangeWatcher.watch { [weak viewModel] in
      guard let viewModel else { return }
      _ = viewModel.currentVideo
      _ = viewModel.currentTime
      _ = viewModel.duration
      _ = viewModel.isPlaybackPlaying
      _ = viewModel.volume
      _ = viewModel.isMuted
      _ = viewModel.effectiveRate
      _ = viewModel.abLoop
      _ = viewModel.isSubtitleOverlayHidden
    } onChange: { [weak self] in
      self?.refreshSnapshot()
    }
    .store(in: &subscriptions)

    refreshSnapshot()
  }

  func detach(_ viewModel: VideoPlayerViewModel) {
    guard activeViewModel === viewModel else { return }
    // 「手元で聴く」で消音していたなら，次に開いたときへ消音を持ち越さないよう戻してから外す（#152）。
    if let wasMuted = companion.endSession() {
      viewModel.isMuted = wasMuted
    }
    subscriptions.removeAll()
    activeViewModel = nil
    snapshot.value = .idle
    companionClock.value = .idle
  }

  func open(playlist: [VideoItem], current: VideoItem, startAt: Double? = nil) {
    playbackCoordinator?.playSingle(playlist: playlist, current: current, startAt: startAt)
  }

  @discardableResult
  func perform(_ request: RemotePlaybackCommandRequest) -> Bool {
    guard let viewModel = activeViewModel else { return false }

    switch request.action {
    case .play:
      viewModel.play()
    case .pause:
      viewModel.pause()
    case .togglePlayback:
      viewModel.playPause()
    case .seekTo:
      guard let value = request.value, value.isFinite else { return false }
      viewModel.seek(toSeconds: value)
    case .seekBy:
      guard let value = request.value, value.isFinite else { return false }
      viewModel.seek(by: value)
    case .previous:
      guard viewModel.canPlayPreviousVideo else { return false }
      viewModel.playPreviousVideo()
    case .next:
      guard viewModel.canPlayNextVideo else { return false }
      viewModel.playNextVideo()
    case .setVolume:
      guard let value = request.value, value.isFinite else { return false }
      viewModel.volume = Float(min(max(value, 0), 1))
    case .toggleMute:
      viewModel.isMuted.toggle()
    case .close:
      playbackCoordinator?.close()
    }

    refreshSnapshot()
    return true
  }

  private func refreshSnapshot() {
    guard let viewModel = activeViewModel else {
      snapshot.value = .idle
      companionClock.value = .idle
      return
    }

    let filename = viewModel.currentVideo.originalFilename
    let title = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
    snapshot.value = RemotePlaybackSnapshot(
      isAvailable: true,
      videoID: viewModel.currentVideo.id.uuidString,
      title: title,
      currentTime: viewModel.currentTime,
      duration: viewModel.duration,
      isPlaying: viewModel.isPlaybackPlaying,
      volume: Double(viewModel.volume),
      isMuted: viewModel.isMuted,
      canPlayPrevious: viewModel.canPlayPreviousVideo,
      canPlayNext: viewModel.canPlayNextVideo
    )
    companionClock.value = CompanionPlaybackClock(
      isAvailable: true,
      videoID: viewModel.currentVideo.id.uuidString,
      currentTime: viewModel.currentTime,
      duration: viewModel.duration,
      isPlaying: viewModel.isPlaybackPlaying,
      rate: viewModel.effectiveRate,
      capturedAt: Date().timeIntervalSince1970,
      isMuted: viewModel.isMuted,
      abLoop: viewModel.abLoop,
      isSubtitleOverlayHidden: viewModel.isSubtitleOverlayHidden
    )
  }
}
