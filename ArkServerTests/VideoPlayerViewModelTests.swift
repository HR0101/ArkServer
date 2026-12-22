import AVFoundation
import Foundation
import Testing
@testable import ArkServer

/// `VideoPlayerViewModel` の再生リスト遷移・音量/拡大・速度/シーク境界・お気に入り・後始末（#107）。
@MainActor
struct VideoPlayerViewModelTests {
  @MainActor
  private struct Fixture {
    let root: URL
    let library: LibraryViewModel
    let watchState: WatchStateStore
    let settings: PlaybackSettings
    let videos: [VideoItem]
    let savedDefaults: [String: Any?]

    static func make() throws -> Fixture {
      let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("VideoPlayerViewModelTests-\(UUID().uuidString)", isDirectory: true)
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
      for key in keys { savedDefaults[key] = defaults.object(forKey: key) }

      let library = LibraryViewModel(storageEnvironment: LibraryStorageEnvironment(
        moviesDirectory: { root.appendingPathComponent("Movies", isDirectory: true) },
        downloadsDirectory: { root.appendingPathComponent("Downloads", isDirectory: true) },
        createDirectory: { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
      ))
      let watchState = WatchStateStore(store: WebSyncStore(rootURL: root, persistenceEnabled: false))
      library.attachFavoriteStore(watchState)

      var videos: [VideoItem] = []
      for index in 1...3 {
        let wavURL = root.appendingPathComponent("track-\(index).wav")
        try makeSilentWav(at: wavURL, duration: 12.0)
        videos.append(VideoItem(
          id: UUID(),
          originalFilename: "track-\(index).mp4",
          internalFilename: "",
          duration: 12.0,
          importDate: Date(timeIntervalSince1970: Double(index * 100)),
          creationDate: nil,
          fileHash: "h\(index)",
          externalFilePath: wavURL.path
        ))
      }
      library.videos = videos

      let settings = PlaybackSettings()
      settings.repeatMode = .off
      settings.autoPlayNext = false
      settings.isShuffleEnabled = false
      settings.rate = 1.0

      return Fixture(
        root: root,
        library: library,
        watchState: watchState,
        settings: settings,
        videos: videos,
        savedDefaults: savedDefaults
      )
    }

    func cleanup() {
      let defaults = UserDefaults.standard
      for (key, value) in savedDefaults {
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
      }
      try? FileManager.default.removeItem(at: root)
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

  @Test func playlistNavigationAndRepeatAllWraparound() throws {
    let fixture = try Fixture.make()
    defer { fixture.cleanup() }

    let vm = VideoPlayerViewModel(
      videos: fixture.videos,
      currentVideo: fixture.videos[0],
      dataManager: fixture.library,
      watchState: fixture.watchState,
      settings: fixture.settings, heatmapStore: HoldBoostHeatmapStore(rootURL: FileManager.default.temporaryDirectory, persistenceEnabled: false)
    )
    vm.setupPlayer()
    defer { vm.cleanup() }

    #expect(!vm.canPlayPreviousVideo)
    #expect(vm.canPlayNextVideo)

    vm.playNextVideo()
    #expect(vm.currentVideo.id == fixture.videos[1].id)
    #expect(vm.canPlayPreviousVideo)
    #expect(vm.canPlayNextVideo)

    vm.playPreviousVideo()
    #expect(vm.currentVideo.id == fixture.videos[0].id)

    // playVideo で直接選択した動画へ遷移できる。
    vm.playVideo(fixture.videos[2])
    #expect(vm.currentVideo.id == fixture.videos[2].id)
    #expect(!vm.canPlayNextVideo)

    // リストリピート有効時は末尾 -> 先頭・先頭 -> 末尾へ折り返せる。
    fixture.settings.repeatMode = .all
    #expect(vm.canPlayNextVideo)
    vm.playNextVideo()
    #expect(vm.currentVideo.id == fixture.videos[0].id)
    #expect(vm.canPlayPreviousVideo)
    vm.playPreviousVideo()
    #expect(vm.currentVideo.id == fixture.videos[2].id)
  }

  /// 再生中にシャッフルを切り替えると，袋が作り直される（#109: 設定の @Published の購読を，
  /// @Observable の見張りに置き換えた．見張りが最初の 1 回で止まると，ここが失敗する）。
  @Test func togglingShuffleDuringPlaybackRebuildsTheBag() async throws {
    let fixture = try Fixture.make()
    defer { fixture.cleanup() }

    let vm = VideoPlayerViewModel(
      videos: fixture.videos,
      currentVideo: fixture.videos[0],
      dataManager: fixture.library,
      watchState: fixture.watchState,
      settings: fixture.settings, heatmapStore: HoldBoostHeatmapStore(rootURL: FileManager.default.temporaryDirectory, persistenceEnabled: false)
    )
    vm.setupPlayer()
    defer { vm.cleanup() }
    // プレイヤーと設定の見張りは，次のループで付く。
    try await settle { vm.player != nil }

    fixture.settings.isShuffleEnabled = true
    try await Task.sleep(for: .milliseconds(100))
    // 袋には，いま流している 1 本を除いた 2 本が入る。2 本流すと一巡する。
    vm.playNextVideo()
    vm.playNextVideo()
    #expect(!vm.canPlayNextVideo, "リピートなしのシャッフルは，一巡したら止まる")

    fixture.settings.isShuffleEnabled = false
    try await Task.sleep(for: .milliseconds(100))
    fixture.settings.isShuffleEnabled = true
    try await Task.sleep(for: .milliseconds(100))
    #expect(vm.canPlayNextVideo, "入れ直すと袋が作り直され，また次がある")
    vm.playNextVideo()
    #expect(vm.canPlayNextVideo, "作り直した袋には 2 本ある")
  }

  private func settle(until condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(3)
    while !condition(), Date() < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  @Test func volumeGravityRateSeekAndFavoriteControls() throws {
    let fixture = try Fixture.make()
    defer { fixture.cleanup() }

    let vm = VideoPlayerViewModel(
      videos: fixture.videos,
      currentVideo: fixture.videos[0],
      dataManager: fixture.library,
      watchState: fixture.watchState,
      settings: fixture.settings, heatmapStore: HoldBoostHeatmapStore(rootURL: FileManager.default.temporaryDirectory, persistenceEnabled: false)
    )
    vm.setupPlayer()
    defer { vm.cleanup() }

    // 音量クランプとミュート解除
    vm.volume = 0.5
    vm.isMuted = true
    vm.adjustVolume(by: 0.2)
    #expect(!vm.isMuted)
    #expect(abs(vm.volume - 0.7) < 0.001)

    vm.adjustVolume(by: 5.0)
    #expect(vm.volume == 1.0)
    vm.adjustVolume(by: -5.0)
    #expect(vm.volume == 0.0)

    vm.toggleMute()
    #expect(vm.isMuted)

    // 画面フィッティング切替
    let initialFills = vm.fillsScreen
    vm.toggleFillsScreen()
    #expect(vm.fillsScreen == !initialFills)
    #expect(vm.videoGravity == (vm.fillsScreen ? .resizeAspectFill : .resizeAspect))

    // 再生速度と一時速度
    vm.applyRate(1.5)
    #expect(vm.effectiveRate == 1.5)
    vm.beginTemporaryRate(2.0)
    #expect(vm.effectiveRate == 2.0)
    vm.endTemporaryRate(restoresPause: true)
    #expect(vm.effectiveRate == 1.5)
    #expect(!vm.isPlaybackPlaying)

    // シーク境界の安全性（負数や過大な秒数でも NaN/範囲外にならない）
    vm.seek(toSeconds: -100)
    #expect(vm.currentTime == 0)
    vm.seek(toSeconds: 5.0)
    #expect(vm.currentTime >= 0 && vm.currentTime.isFinite)

    // お気に入りの付け外しは WatchStateStore / LibraryViewModel と一致する。
    #expect(!vm.isCurrentVideoFavorite)
    vm.toggleCurrentVideoFavorite()
    #expect(vm.isCurrentVideoFavorite)
    #expect(fixture.library.isFavorite(fixture.videos[0].id))

    vm.cleanup()
    #expect(vm.player == nil)
    #expect(!vm.isPlaybackPlaying)
  }
}
