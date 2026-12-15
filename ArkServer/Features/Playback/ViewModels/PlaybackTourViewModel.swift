import AppKit
import AVKit
import Combine
import Foundation
import Observation
import SwiftUI

// MARK: - 巡回・シーン再生（通常の履歴や視聴位置は更新しません）

/// `@Observable` で，ツアーの画面は `@State` で持つ（#109）。`init` は空のプレイヤーを作って音量を合わせるだけで，
/// 再生は画面が出たときの `start()` で始める（作り直しで作られても再生は重ならない）。
@MainActor
@Observable
final class PlaybackTourViewModel {
  let session: PlaybackTourSession
  let player = AVPlayer()
  var volume: Double {
    didSet { player.volume = Float(volume) }
  }
  var isMuted: Bool {
    didSet { player.isMuted = isMuted }
  }
  private(set) var channelEntry: PlaybackTourEntry?
  private(set) var index = 0
  private(set) var currentTime = 0.0
  private(set) var isPlaying = false
  private(set) var isLoading = false
  private(set) var isFinished = false
  private(set) var errorMessage: String?
  @ObservationIgnored private let dataManager: LibraryViewModel
  @ObservationIgnored private var loadTask: Task<Void, Never>?
  @ObservationIgnored private var observer: Any?
  @ObservationIgnored private var endObserver: AnyCancellable?
  @ObservationIgnored private var statusObserver: AnyCancellable?
  @ObservationIgnored private var playbackObserver: AnyCancellable?
  @ObservationIgnored private var generation = UUID()
  private var rangeStart = 0.0
  private var rangeEnd = 0.0
  @ObservationIgnored private let observerInterval = CMTime(seconds: 0.1, preferredTimescale: 600)

  init(session: PlaybackTourSession, dataManager: LibraryViewModel) {
    self.session = session
    self.dataManager = dataManager
    self.volume = min(1, max(0, UserDefaults.standard.object(forKey: VideoPlayerViewModel.volumeDefaultsKey) as? Double ?? 1))
    self.isMuted = UserDefaults.standard.bool(forKey: VideoPlayerViewModel.mutedDefaultsKey)
    player.volume = Float(volume)
    player.isMuted = isMuted
  }

  var currentEntry: PlaybackTourEntry? {
    channelEntry ?? (session.entries.indices.contains(index) ? session.entries[index] : nil)
  }

  var isChannelMode: Bool { session.kind == .channels }

  var channelName: String? {
    session.channels.indices.contains(index) ? session.channels[index].name : nil
  }

  var sessionRemaining: Double {
    guard session.kind == .timed else { return remaining }
    return remaining + session.entries.dropFirst(index + 1).reduce(0) { $0 + $1.end - $1.start }
  }

  var progress: Double {
    guard rangeEnd > rangeStart else { return 0 }
    return min(1, max(0, (currentTime - rangeStart) / (rangeEnd - rangeStart)))
  }

  var remaining: Double { max(0, rangeEnd - currentTime) }

  func start() {
    guard observer == nil else { return }
    observer = player.addPeriodicTimeObserver(forInterval: observerInterval, queue: .main) { [weak self] time in
      Task { @MainActor [weak self] in
        guard let self, !self.isLoading, time.seconds.isFinite else { return }
        self.currentTime = time.seconds
      }
    }
    playbackObserver = player.publisher(for: \.timeControlStatus)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] status in self?.isPlaying = status != .paused }
    loadCurrentEntry()
  }

  func togglePlayback() {
    guard !isLoading, !isFinished, errorMessage == nil else { return }
    if isPlaying { player.pause() } else { player.play() }
  }

  func next() {
    if isChannelMode {
      index = (index + 1) % session.entries.count
      channelEntry = nil
      loadCurrentEntry()
      return
    }
    guard index + 1 < session.entries.count else {
      finish()
      return
    }
    index += 1
    loadCurrentEntry()
  }

  func previous() {
    if isChannelMode {
      index = (index + session.entries.count - 1) % session.entries.count
      channelEntry = nil
      loadCurrentEntry()
      return
    }
    guard index > 0 else { return }
    index -= 1
    loadCurrentEntry()
  }

  func restart() {
    index = 0
    channelEntry = nil
    loadCurrentEntry()
  }

  func retry() { loadCurrentEntry() }

  func cleanup() {
    generation = UUID()
    loadTask?.cancel()
    loadTask = nil
    player.pause()
    if let observer { player.removeTimeObserver(observer) }
    observer = nil
    endObserver = nil
    statusObserver = nil
    playbackObserver = nil
    player.replaceCurrentItem(with: nil)
    isPlaying = false
  }

  private func advanceChannelProgram() {
    guard session.channels.indices.contains(index) else { finish(); return }
    let videos = session.channels[index].videos
    let alternatives = videos.filter { $0.id != currentEntry?.video.id }
    guard let video = (alternatives.isEmpty ? videos : alternatives).randomElement() else { finish(); return }
    channelEntry = PlaybackTourEntry(id: UUID(), video: video, start: 0, end: video.duration)
    loadCurrentEntry()
  }

  private func finish() {
    generation = UUID()
    loadTask?.cancel()
    player.pause()
    isLoading = false
    isFinished = true
    errorMessage = nil
  }

  private func loadCurrentEntry() {
    loadTask?.cancel()
    player.pause()
    endObserver = nil
    statusObserver = nil
    player.replaceCurrentItem(with: nil)
    errorMessage = nil
    isFinished = false
    isLoading = true
    let token = UUID()
    generation = token
    guard let entry = currentEntry else { finish(); return }
    currentTime = entry.start
    loadTask = Task { [weak self] in
      guard let self else { return }
      do {
        guard let url = self.dataManager.fileURL(for: entry.video),
              FileManager.default.fileExists(atPath: url.path) else { throw PlaybackTourError.missingFile }
        let asset = AVURLAsset(url: url)
        guard try await asset.load(.isPlayable) else { throw PlaybackTourError.unplayable }
        let duration = try await asset.load(.duration).seconds
        try Task.checkCancellation()
        guard self.generation == token else { return }
        guard duration.isFinite, duration > 0 else { throw PlaybackTourError.invalidRange }
        let start = min(max(0, entry.start), duration)
        let end = min(entry.end, duration)
        guard end > start else { throw PlaybackTourError.invalidRange }
        self.rangeStart = start
        self.rangeEnd = end
        let item = AVPlayerItem(asset: asset)
        // メディア時刻で終端を指定するため，一時停止や読み込み時間で区間が短くなりません．
        item.forwardPlaybackEndTime = CMTime(seconds: end, preferredTimescale: 600)
        self.player.replaceCurrentItem(with: item)
        self.endObserver = NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)
          .receive(on: DispatchQueue.main)
          .sink { [weak self] _ in
            guard let self, self.generation == token else { return }
            if self.isChannelMode { self.advanceChannelProgram() }
            else { self.next() }
          }
        self.statusObserver = item.publisher(for: \.status)
          .receive(on: DispatchQueue.main)
          .sink { [weak self, weak item] status in
            guard let self, self.generation == token, status == .failed else { return }
            self.player.pause()
            self.isLoading = false
            self.errorMessage = item?.error?.localizedDescription ?? PlaybackTourError.unplayable.localizedDescription
          }
        let succeeded = await self.player.seek(to: CMTime(seconds: start, preferredTimescale: 600),
          toleranceBefore: .zero, toleranceAfter: .zero)
        try Task.checkCancellation()
        guard self.generation == token else { return }
        guard succeeded else { throw PlaybackTourError.unplayable }
        self.currentTime = start
        self.isLoading = false
        self.player.play()
      } catch is CancellationError {
        // 次の区間へ移った処理や，画面を閉じた処理からのキャンセルです．
      } catch {
        guard self.generation == token else { return }
        self.isLoading = false
        self.errorMessage = error.localizedDescription
      }
    }
  }
}
