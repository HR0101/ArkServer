import AVFoundation
import Foundation
import Testing
@testable import ArkServer

/// スライドショーの ViewModel（#109）。
/// `@State` は画面を作り直すたびに ViewModel を作るので，作った時点では再生を始めず，
/// 画面が出たときの `start()` で 1 回だけ始めることを確かめる。
/// 実際のライブラリには触れず，一時フォルダに作ったライブラリと，存在しない動画の `AVPlayerItem` だけを使う。
@MainActor
struct SlideshowPlayerViewModelTests {
  /// 動画 1 本あたりの長さ（秒）。
  private let clipDuration: TimeInterval = 15
  /// 同じ動画から ViewModel を作り直す回数（画面が何度も作り直される状況の代わり）。
  private let rebuildCount = 5

  private func makeLibrary() -> LibraryViewModel {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("SlideshowPlayerViewModelTests-\(UUID().uuidString)", isDirectory: true)
    return LibraryViewModel(storageEnvironment: LibraryStorageEnvironment(
      moviesDirectory: { root.appendingPathComponent("Movies", isDirectory: true) },
      downloadsDirectory: { root.appendingPathComponent("Downloads", isDirectory: true) },
      createDirectory: { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
    ))
  }

  private func makeVideo(_ name: String) -> VideoItem {
    VideoItem(
      id: UUID(),
      originalFilename: name,
      internalFilename: name,
      duration: clipDuration,
      importDate: Date(),
      creationDate: nil,
      fileHash: ""
    )
  }

  private func makePlayerItem() -> AVPlayerItem {
    AVPlayerItem(url: FileManager.default.temporaryDirectory
      .appendingPathComponent("missing-\(UUID().uuidString).mp4"))
  }

  private func makeViewModel(
    playerItem: AVPlayerItem,
    videos: [VideoItem],
    library: LibraryViewModel
  ) -> SlideshowPlayerViewModel {
    SlideshowPlayerViewModel(
      playerItem: playerItem,
      videos: videos,
      clipDurations: Array(repeating: clipDuration, count: videos.count),
      dataManager: library
    )
  }

  @Test("作った時点では，動画をプレイヤーに渡さず，再生も始めない")
  func doesNotAttachItemOrPlayOnInit() {
    let item = makePlayerItem()
    let viewModel = makeViewModel(playerItem: item, videos: [makeVideo("a.mp4")], library: makeLibrary())

    #expect(viewModel.player.currentItem == nil)
    #expect(viewModel.player.rate == 0)
  }

  @Test("チャプターは，動画ごとの開始時刻が積み上がり，題名は拡張子を除く")
  func buildsChaptersWithAccumulatedStartTimes() {
    let videos = [makeVideo("first.mp4"), makeVideo("second.mov"), makeVideo("third.mkv")]
    let viewModel = makeViewModel(playerItem: makePlayerItem(), videos: videos, library: makeLibrary())

    #expect(viewModel.chapters.map(\.title) == ["first", "second", "third"])
    #expect(viewModel.chapters.map(\.startTime) == [0, clipDuration, clipDuration * 2])
    #expect(viewModel.chapters.map(\.id) == videos.map(\.id))
  }

  @Test("start() で動画をプレイヤーに渡す")
  func startAttachesItem() {
    let item = makePlayerItem()
    let viewModel = makeViewModel(playerItem: item, videos: [makeVideo("a.mp4")], library: makeLibrary())

    viewModel.start()
    defer { viewModel.cleanup() }

    #expect(viewModel.player.currentItem === item)
  }

  @Test("start() を何度呼んでも，動画は 1 回だけ渡される")
  func startIsIdempotent() {
    let item = makePlayerItem()
    let viewModel = makeViewModel(playerItem: item, videos: [makeVideo("a.mp4")], library: makeLibrary())

    viewModel.start()
    viewModel.start()
    viewModel.start()
    defer { viewModel.cleanup() }

    #expect(viewModel.player.currentItem === item)
  }

  @Test("同じ動画から ViewModel を何度作り直しても落ちず，start() した 1 つだけが動画を持つ")
  func rebuildingDoesNotStealOrCrash() {
    let item = makePlayerItem()
    let library = makeLibrary()
    let videos = [makeVideo("a.mp4")]

    // 画面が作り直されたときの状況。作られただけの ViewModel は，動画に触れない。
    let discarded = (0..<rebuildCount).map { _ in makeViewModel(playerItem: item, videos: videos, library: library) }
    let kept = makeViewModel(playerItem: item, videos: videos, library: library)

    kept.start()
    defer { kept.cleanup() }

    #expect(kept.player.currentItem === item)
    #expect(discarded.allSatisfy { $0.player.currentItem == nil })
  }

  @Test("cleanup() のあとは一時停止し，start() し直しても再生を再開しない")
  func cleanupStopsAndDoesNotRestart() {
    let item = makePlayerItem()
    let viewModel = makeViewModel(playerItem: item, videos: [makeVideo("a.mp4")], library: makeLibrary())

    viewModel.start()
    viewModel.cleanup()
    viewModel.start()

    #expect(viewModel.player.rate == 0)
  }
}
