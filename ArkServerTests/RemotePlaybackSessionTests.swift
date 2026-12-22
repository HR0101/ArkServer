import AVFoundation
import Foundation
import Testing
@testable import ArkServer

/// Mac リモコンのセッション状態管理（`RemotePlaybackSession`）と状態遷移（#17）。
@MainActor
struct RemotePlaybackSessionTests {
  @MainActor
  private struct Fixture {
    let root: URL
    let library: LibraryViewModel
    let watchState: WatchStateStore
    let settings: PlaybackSettings
    let coordinator: PlaybackCoordinator
    let session: RemotePlaybackSession
    let videos: [VideoItem]
    let savedDefaults: [String: Any?]

    static func make() throws -> Fixture {
      let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("RemotePlaybackSessionTests-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

      let keys = [
        VideoPlayerViewModel.volumeDefaultsKey,
        VideoPlayerViewModel.mutedDefaultsKey,
        VideoPlayerViewModel.fillsScreenDefaultsKey,
        "playback.repeatMode",
        "playback.autoPlayNext",
        "playback.rate",
        "playback.isShuffleEnabled"
      ]
      let defaults = UserDefaults.standard
      var savedDefaults: [String: Any?] = [:]
      for key in keys {
        savedDefaults[key] = defaults.object(forKey: key)
      }

      let library = LibraryViewModel(storageEnvironment: LibraryStorageEnvironment(
        moviesDirectory: { root.appendingPathComponent("Movies", isDirectory: true) },
        downloadsDirectory: { root.appendingPathComponent("Downloads", isDirectory: true) },
        createDirectory: { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
      ))

      var videos: [VideoItem] = []
      for index in 1...3 {
        let wavURL = root.appendingPathComponent("clip-\(index).wav")
        try makeSilentWav(at: wavURL, duration: 10.0)
        videos.append(VideoItem(
          id: UUID(),
          originalFilename: "clip-\(index).mp4",
          internalFilename: "",
          duration: 10.0,
          importDate: Date(timeIntervalSince1970: Double(index * 100)),
          creationDate: nil,
          fileHash: "h\(index)",
          externalFilePath: wavURL.path
        ))
      }
      library.videos = videos

      let watchState = WatchStateStore(store: WebSyncStore(rootURL: root, persistenceEnabled: false))
      let settings = PlaybackSettings()
      settings.repeatMode = .off
      settings.autoPlayNext = false
      settings.isShuffleEnabled = false
      settings.rate = 1.0

      let coordinator = PlaybackCoordinator()
      let session = RemotePlaybackSession(playbackCoordinator: coordinator)
      return Fixture(
        root: root,
        library: library,
        watchState: watchState,
        settings: settings,
        coordinator: coordinator,
        session: session,
        videos: videos,
        savedDefaults: savedDefaults
      )
    }

    func cleanup() {
      let defaults = UserDefaults.standard
      for (key, value) in savedDefaults {
        if let value {
          defaults.set(value, forKey: key)
        } else {
          defaults.removeObject(forKey: key)
        }
      }
      try? FileManager.default.removeItem(at: root)
    }

    func makePlayer(currentIndex: Int = 0) async -> VideoPlayerViewModel {
      let model = VideoPlayerViewModel(
        videos: videos,
        currentVideo: videos[currentIndex],
        dataManager: library,
        watchState: watchState,
        settings: settings, heatmapStore: HoldBoostHeatmapStore(rootURL: FileManager.default.temporaryDirectory, persistenceEnabled: false)
      )
      model.setupPlayer()
      let deadline = ContinuousClock.now + .seconds(2)
      while ContinuousClock.now < deadline {
        if model.player != nil && model.duration > 1.5 { break }
        try? await Task.sleep(for: .milliseconds(10))
      }
      return model
    }

    private static func makeSilentWav(at url: URL, duration: TimeInterval) throws {
      let sampleRate = 8_000.0
      let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
      let frames = AVAudioFrameCount(sampleRate * duration)
      let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
      buffer.frameLength = frames
      let file = try AVAudioFile(forWriting: url, settings: format.settings)
      try file.write(from: buffer)
    }
  }

  @Test func idleOpenAttachAndDetachLifecycle() async throws {
    let fixture = try Fixture.make()
    defer { fixture.cleanup() }

    #expect(!fixture.session.snapshot.value.isAvailable)
    #expect(fixture.session.snapshot.value.videoID == nil)
    #expect(!fixture.session.snapshot.value.canPlayPrevious)
    #expect(!fixture.session.snapshot.value.canPlayNext)

    // open() は PlaybackCoordinator に再生要求を渡す。
    fixture.session.open(playlist: fixture.videos, current: fixture.videos[1])
    #expect(fixture.coordinator.mode == .single(playlist: fixture.videos, current: fixture.videos[1]))

    // attach() で即座にスナップショットが埋まる。
    let activePlayer = await fixture.makePlayer(currentIndex: 1)
    defer { activePlayer.cleanup() }
    fixture.session.attach(activePlayer)

    let attached = fixture.session.snapshot.value
    #expect(attached.isAvailable)
    #expect(attached.videoID == fixture.videos[1].id.uuidString)
    #expect(attached.title == "clip-2")
    #expect(attached.canPlayPrevious)
    #expect(attached.canPlayNext)

    // 別インスタンスの detach は無視される。
    let otherPlayer = await fixture.makePlayer(currentIndex: 0)
    defer { otherPlayer.cleanup() }
    fixture.session.detach(otherPlayer)
    #expect(fixture.session.snapshot.value.isAvailable)
    #expect(fixture.session.snapshot.value.videoID == fixture.videos[1].id.uuidString)

    // 一致するインスタンスを detach すると idle へ戻る。
    fixture.session.detach(activePlayer)
    #expect(!fixture.session.snapshot.value.isAvailable)
    #expect(fixture.session.snapshot.value.videoID == nil)
  }

  /// Mac の画面で直接（リモコンを通さずに）音量やミュートを変えても，リモコンの写しが新しい値へ追従する（#109）。
  /// 以前は @Published の購読で，書き換えの直前の値を読んでいた。今は書き換わったあとの値で作り直す。
  @Test func snapshotFollowsChangesMadeOnTheMac() async throws {
    let fixture = try Fixture.make()
    defer { fixture.cleanup() }
    let playerVM = await fixture.makePlayer(currentIndex: 0)
    defer { playerVM.cleanup() }
    fixture.session.attach(playerVM)

    playerVM.volume = 0.42
    playerVM.isMuted = true

    let deadline = ContinuousClock.now + .seconds(2)
    while ContinuousClock.now < deadline {
      let snapshot = fixture.session.snapshot.value
      if abs(snapshot.volume - 0.42) < 0.001, snapshot.isMuted { break }
      try? await Task.sleep(for: .milliseconds(10))
    }
    #expect(abs(fixture.session.snapshot.value.volume - 0.42) < 0.001)
    #expect(fixture.session.snapshot.value.isMuted)

    // 外したあとは追従しない（見張りが残らない）。
    fixture.session.detach(playerVM)
    playerVM.volume = 0.9
    try? await Task.sleep(for: .milliseconds(100))
    #expect(!fixture.session.snapshot.value.isAvailable)
  }

  @Test func playbackCommandsTransitionPlayerAndRejectInvalidValues() async throws {
    let fixture = try Fixture.make()
    defer { fixture.cleanup() }

    let playerVM = await fixture.makePlayer(currentIndex: 0)
    defer { playerVM.cleanup() }
    fixture.session.open(playlist: fixture.videos, current: fixture.videos[0])
    fixture.session.attach(playerVM)

    // 再生 / 一時停止 / トグル
    #expect(fixture.session.perform(RemotePlaybackCommandRequest(action: .pause, value: nil)))
    #expect(!fixture.session.snapshot.value.isPlaying)

    #expect(fixture.session.perform(RemotePlaybackCommandRequest(action: .play, value: nil)))
    #expect(fixture.session.snapshot.value.isPlaying)

    #expect(fixture.session.perform(RemotePlaybackCommandRequest(action: .togglePlayback, value: nil)))
    #expect(!fixture.session.snapshot.value.isPlaying)

    // シーク（絶対・相対・境界・不正値）
    #expect(fixture.session.perform(RemotePlaybackCommandRequest(action: .seekTo, value: 4.5)))
    #expect(abs(playerVM.currentTime - 4.5) < 0.01)
    #expect(abs(fixture.session.snapshot.value.currentTime - 4.5) < 0.01)

    #expect(fixture.session.perform(RemotePlaybackCommandRequest(action: .seekBy, value: 2.0)))
    #expect(!fixture.session.perform(RemotePlaybackCommandRequest(action: .seekTo, value: nil)))
    #expect(!fixture.session.perform(RemotePlaybackCommandRequest(action: .seekTo, value: .nan)))
    #expect(!fixture.session.perform(RemotePlaybackCommandRequest(action: .seekTo, value: .infinity)))
    #expect(!fixture.session.perform(RemotePlaybackCommandRequest(action: .seekBy, value: nil)))
    #expect(!fixture.session.perform(RemotePlaybackCommandRequest(action: .seekBy, value: .nan)))

    // 音量・ミュート（0...1 クランプ + 不正値拒否）
    #expect(fixture.session.perform(RemotePlaybackCommandRequest(action: .setVolume, value: 0.35)))
    #expect(abs(playerVM.volume - 0.35) < 0.001)
    #expect(abs(fixture.session.snapshot.value.volume - 0.35) < 0.001)

    #expect(fixture.session.perform(RemotePlaybackCommandRequest(action: .setVolume, value: 2.5)))
    #expect(playerVM.volume == 1.0)
    #expect(fixture.session.perform(RemotePlaybackCommandRequest(action: .setVolume, value: -0.5)))
    #expect(playerVM.volume == 0.0)
    #expect(!fixture.session.perform(RemotePlaybackCommandRequest(action: .setVolume, value: nil)))
    #expect(!fixture.session.perform(RemotePlaybackCommandRequest(action: .setVolume, value: .nan)))

    let initialMuted = playerVM.isMuted
    #expect(fixture.session.perform(RemotePlaybackCommandRequest(action: .toggleMute, value: nil)))
    #expect(playerVM.isMuted == !initialMuted)
    #expect(fixture.session.snapshot.value.isMuted == !initialMuted)

    // 先頭動画での previous は拒否される。
    #expect(!fixture.session.snapshot.value.canPlayPrevious)
    #expect(fixture.session.snapshot.value.canPlayNext)
    #expect(!fixture.session.perform(RemotePlaybackCommandRequest(action: .previous, value: nil)))
    #expect(playerVM.currentVideo.id == fixture.videos[0].id)

    // 次へ -> 次へ -> 末尾での next は拒否される。
    #expect(fixture.session.perform(RemotePlaybackCommandRequest(action: .next, value: nil)))
    #expect(playerVM.currentVideo.id == fixture.videos[1].id)
    #expect(fixture.session.snapshot.value.canPlayPrevious)
    #expect(fixture.session.snapshot.value.canPlayNext)

    #expect(fixture.session.perform(RemotePlaybackCommandRequest(action: .next, value: nil)))
    #expect(playerVM.currentVideo.id == fixture.videos[2].id)
    #expect(!fixture.session.snapshot.value.canPlayNext)
    #expect(!fixture.session.perform(RemotePlaybackCommandRequest(action: .next, value: nil)))

    // 前へ戻り、最後に close で PlaybackCoordinator が閉じる。
    #expect(fixture.session.perform(RemotePlaybackCommandRequest(action: .previous, value: nil)))
    #expect(playerVM.currentVideo.id == fixture.videos[1].id)

    #expect(fixture.session.perform(RemotePlaybackCommandRequest(action: .close, value: nil)))
    #expect(fixture.coordinator.mode == nil)
  }
}
