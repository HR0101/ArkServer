import AVFoundation
import Foundation
import Observation
import Testing
@testable import ArkServer

/// 同時再生の ViewModel（#109: @Observable）．
/// 画面は `@State` で持つので，作っただけではプレイヤーを作らず，`start()` で 1 回だけ画面へ出すこと，
/// 再生・一時停止で画面へ通知されること（以前は objectWillChange.send() だった）を確かめる．
@MainActor
@Suite(.serialized)
struct MultiVideoPlayerViewModelTests {
  private final class ChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var changed = false
    var isChanged: Bool { lock.withLock { changed } }
    func markChanged() { lock.withLock { changed = true } }
  }

  private struct Fixture {
    let root: URL
    let library: LibraryViewModel
    let videos: [VideoItem]
  }

  /// 無音の WAV を 3 本作り，ライブラリの外のファイルとして持つ。
  private func makeFixture(count: Int = 3) throws -> Fixture {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("MultiVideoPlayerViewModelTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let library = LibraryViewModel(storageEnvironment: LibraryStorageEnvironment(
      moviesDirectory: { root.appendingPathComponent("Movies", isDirectory: true) },
      downloadsDirectory: { root.appendingPathComponent("Downloads", isDirectory: true) },
      createDirectory: { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
    ))
    var videos: [VideoItem] = []
    for index in 1...count {
      let url = root.appendingPathComponent("clip-\(index).wav")
      let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1))
      let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000 * 4))
      buffer.frameLength = 8_000 * 4
      try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
      videos.append(VideoItem(
        id: UUID(), originalFilename: "clip-\(index).mp4", internalFilename: "", duration: 4,
        importDate: Date(timeIntervalSince1970: 1_700_000_000), creationDate: nil, fileHash: "h\(index)",
        externalFilePath: url.path
      ))
    }
    return Fixture(root: root, library: library, videos: videos)
  }

  @Test("作っただけでは，プレイヤーを作らない（@State が作り直しても，動画の数だけ AVPlayer を作らない）")
  func initCreatesNoPlayers() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    let viewModel = MultiVideoPlayerViewModel(videos: fixture.videos, dataManager: fixture.library)
    #expect(viewModel.players.isEmpty)
    #expect(viewModel.tileAudio.count == 3, "タイルの音声設定は，作った時点で決まる")
    viewModel.cleanup()   // 一度も作っていなければ，片付けのためだけに作らない（落ちない）
  }

  @Test("start で動画の数だけプレイヤーを画面へ出し，通知される．2 回目は何もしない")
  func startPublishesPlayersOnce() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let viewModel = MultiVideoPlayerViewModel(videos: fixture.videos, dataManager: fixture.library)
    defer { viewModel.cleanup() }

    let flag = ChangeFlag()
    withObservationTracking { _ = viewModel.players } onChange: { flag.markChanged() }
    viewModel.start()
    #expect(viewModel.players.count == 3)
    #expect(flag.isChanged)

    let first = viewModel.players.map(ObjectIdentifier.init)
    viewModel.start()
    #expect(viewModel.players.map(ObjectIdentifier.init) == first)
  }

  @Test("タイルの音量・ミュートの変更が，コンソールへ通知される")
  func tileAudioChangesNotify() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let viewModel = MultiVideoPlayerViewModel(videos: fixture.videos, dataManager: fixture.library)
    defer { viewModel.cleanup() }

    let flag = ChangeFlag()
    withObservationTracking { _ = viewModel.tileAudio } onChange: { flag.markChanged() }
    viewModel.soloTile(at: 1)
    #expect(flag.isChanged)
    #expect(viewModel.tileAudio.map(\.isMuted) == [true, false, true])
  }

  /// 再生状態はプレイヤーの組の中にあって追跡できないので，以前は objectWillChange.send() で描き直させていた。
  @Test(
    "再生・一時停止で，再生ボタン（isPlaying を読む）へ通知される",
    .disabled(if: isRunningOnCIOrInVirtualMachine(), "音声デバイスのない仮想環境(CI)では，再生の後始末で固まることがある")
  )
  func playAndPauseNotifyThePlayButton() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let viewModel = MultiVideoPlayerViewModel(videos: fixture.videos, dataManager: fixture.library)
    defer { viewModel.cleanup() }
    viewModel.start()

    let played = ChangeFlag()
    withObservationTracking { _ = viewModel.isPlaying } onChange: { played.markChanged() }
    viewModel.playAll()
    #expect(played.isChanged)
    #expect(viewModel.isPlaying, "押した直後から再生中の扱い（揃えて走らせる準備の間も）")

    let paused = ChangeFlag()
    withObservationTracking { _ = viewModel.isPlaying } onChange: { paused.markChanged() }
    viewModel.pauseAll()
    #expect(paused.isChanged)
    #expect(!viewModel.isPlaying)
  }
}
