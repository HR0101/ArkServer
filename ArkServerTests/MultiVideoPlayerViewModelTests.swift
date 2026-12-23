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

  @Test("空間フォーカス：入れるとカーソルのあるタイルを聴き，カーソルを動かすと追い，切ると外れる（#150）")
  func spatialFocusFollowsCursor() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let viewModel = MultiVideoPlayerViewModel(videos: fixture.videos, dataManager: fixture.library)
    defer { viewModel.cleanup() }

    // 3 本は上に 2 枚，下に 1 枚。切っている間のカーソル位置は覚えるだけ。
    viewModel.updateSpatialFocus(normalizedCursor: CGPoint(x: 0.8, y: 0.2))
    #expect(viewModel.spatialFocusedIndex == nil)

    viewModel.setSpatialFocusEnabled(true)
    #expect(viewModel.spatialFocusedIndex == 1, "入れた時点で，最後のカーソル位置のタイルを聴く")

    let flag = ChangeFlag()
    withObservationTracking { _ = viewModel.spatialFocusedIndex } onChange: { flag.markChanged() }
    viewModel.updateSpatialFocus(normalizedCursor: CGPoint(x: 0.5, y: 0.9))
    #expect(viewModel.spatialFocusedIndex == 2)
    #expect(flag.isChanged, "枠の光るタイルが画面で変わる")

    viewModel.setSpatialFocusEnabled(false)
    #expect(viewModel.spatialFocusedIndex == nil)
  }

  @Test("オートディレクター：入れると 1 本を大きく映す並びになり，切るとグリッドに戻る（#151）")
  func autoDirectorSwitchesStageLayout() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let viewModel = MultiVideoPlayerViewModel(videos: fixture.videos, dataManager: fixture.library)
    defer { viewModel.cleanup() }

    #expect(viewModel.directorLayout == nil)
    #expect(viewModel.tileFrames == MultiViewStageLayout.gridFrames(rows: [[0, 1], [2]], count: 3))

    viewModel.setAutoDirectorEnabled(true)
    #expect(viewModel.directorLayout == .single(playerIndex: 0), "まだ誰も話していなければ 1 番から")
    #expect(viewModel.vocalEnvelopes.count == 3, "声の解析を始める")
    #expect(viewModel.tileFrames[0].height > viewModel.tileFrames[1].height)

    // 無音のあいだは並びを変えない。
    viewModel.tickDirector(timestamp: 100)
    #expect(viewModel.directorLayout == .single(playerIndex: 0))

    viewModel.setAutoDirectorEnabled(false)
    #expect(viewModel.directorLayout == nil)
    #expect(viewModel.tileFrames == MultiViewStageLayout.gridFrames(rows: [[0, 1], [2]], count: 3))
  }

  @Test("分割比較を入れると自動切替は切れ，画面は分割比較の表示になる．切ったことを知らせる（#138 #151）")
  func compareModeTurnsOffAutoDirector() throws {
    let fixture = try makeFixture(count: 2)
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let viewModel = MultiVideoPlayerViewModel(videos: fixture.videos, dataManager: fixture.library)
    defer { viewModel.cleanup() }
    viewModel.start()
    #expect(viewModel.canCompare)

    viewModel.setAutoDirectorEnabled(true)
    #expect(viewModel.directorLayout != nil)
    #expect(viewModel.stageModeNotice == nil, "ほかを切っていなければ知らせない")

    viewModel.setCompareMode(true)
    #expect(viewModel.isCompareMode)
    #expect(!viewModel.isAutoDirectorEnabled)
    #expect(viewModel.directorLayout == nil, "並びが残っていると，画面は分割比較より自動切替の並びを優先して描いてしまう")
    #expect(viewModel.stageModeNotice == "分割比較にしたので，自動切替を切りました")

    // 自動切替のループが止まっていて，あとから並びを戻さない。
    viewModel.tickDirector(timestamp: 100)
    #expect(viewModel.directorLayout == nil)

    viewModel.dismissStageModeNotice()
    #expect(viewModel.stageModeNotice == nil)
  }

  @Test("自動切替を入れると分割比較はやめ，元の定位へ戻す．やめたことを知らせる（#138 #151）")
  func autoDirectorTurnsOffCompareMode() throws {
    let fixture = try makeFixture(count: 2)
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let viewModel = MultiVideoPlayerViewModel(videos: fixture.videos, dataManager: fixture.library)
    defer { viewModel.cleanup() }
    viewModel.start()
    let pansBefore = viewModel.tileAudio.map(\.pan)

    viewModel.setCompareMode(true)
    #expect(viewModel.isCompareMode)
    #expect(viewModel.stageModeNotice == nil, "自動切替が切れていれば知らせない")

    viewModel.setAutoDirectorEnabled(true)
    #expect(viewModel.isAutoDirectorEnabled)
    #expect(!viewModel.isCompareMode)
    #expect(viewModel.stemMixers.isEmpty)
    #expect(viewModel.directorLayout != nil)
    #expect(viewModel.tileAudio.map(\.pan) == pansBefore, "比較中に中央へ寄せた定位を元に戻す")
    #expect(viewModel.stageModeNotice == "自動切替にしたので，分割比較をやめました")
  }

  @Test("声紋レーダー：レーンの高さは dB から 0〜1 に収まる（#151）")
  func voiceLaneHeightIsClamped() {
    #expect(MultiVideoPlayerViewModel.laneHeight(decibels: -80) == 0)
    #expect(MultiVideoPlayerViewModel.laneHeight(decibels: -30) == 0.5)
    #expect(MultiVideoPlayerViewModel.laneHeight(decibels: 6) == 1)
  }
}
