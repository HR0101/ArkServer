import AVFoundation
import Foundation
import Observation
import Testing
@testable import ArkServer

/// 差分切り替え再生の ViewModel（#109: @Observable）．
/// 画面は `@State` で持つので，作っただけではプレイヤーを作らず，`start()` で作ること，
/// その前に「再生する動画がありません」を一瞬出さないことを確かめる．
@MainActor
@Suite(.serialized)
struct VariantSwitchPlayerViewModelTests {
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

  /// 無音の WAV をライブラリの外のファイルとして作る。
  private func makeFixture(count: Int = 2) throws -> Fixture {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("VariantSwitchPlayerViewModelTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let library = LibraryViewModel(storageEnvironment: LibraryStorageEnvironment(
      moviesDirectory: { root.appendingPathComponent("Movies", isDirectory: true) },
      downloadsDirectory: { root.appendingPathComponent("Downloads", isDirectory: true) },
      createDirectory: { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
    ))
    var videos: [VideoItem] = []
    for index in 0..<count {
      let url = root.appendingPathComponent("v-\(index).wav")
      let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1))
      let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000 * 4))
      buffer.frameLength = 8_000 * 4
      try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
      videos.append(VideoItem(
        id: UUID(), originalFilename: "v-\(index).mp4", internalFilename: "", duration: 4,
        importDate: Date(timeIntervalSince1970: 1_700_000_000), creationDate: nil, fileHash: "h\(index)",
        externalFilePath: url.path
      ))
    }
    return Fixture(root: root, library: library, videos: videos)
  }

  @Test("作っただけでは，プレイヤーを作らず，「再生する動画がありません」も出さない")
  func initCreatesNoPlayersAndDoesNotFlashTheEmptyMessage() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    let viewModel = VariantSwitchPlayerViewModel(videos: fixture.videos, dataManager: fixture.library)
    #expect(viewModel.players.isEmpty, "@State が作り直しても，動画の数だけ AVPlayer を作らない")
    #expect(viewModel.variantCount == 2, "差分の一覧は作った時点で決まる")
    #expect(!viewModel.showsNothingToPlay, "動画があるなら，準備の前に空の案内を出さない")
    viewModel.cleanup()
  }

  @Test("再生できる動画が 1 本も無ければ，準備の前から空の案内を出す")
  func emptyMessageWhenThereIsNothingToPlay() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let missing = VideoItem(
      id: UUID(), originalFilename: "missing.mp4", internalFilename: "", duration: 4,
      importDate: Date(timeIntervalSince1970: 1_700_000_000), creationDate: nil, fileHash: "x",
      externalFilePath: fixture.root.appendingPathComponent("missing.mp4").path
    )
    let viewModel = VariantSwitchPlayerViewModel(videos: [missing], dataManager: fixture.library)
    #expect(viewModel.showsNothingToPlay)
    viewModel.cleanup()
  }

  @Test(
    "start で動画の数だけプレイヤーを作り，プレイヤーを読む画面へ通知される．2 回目は作り直さない",
    .disabled(if: isRunningOnCIOrInVirtualMachine(), "音声デバイスのない仮想環境(CI)では，再生の後始末で固まることがある")
  )
  func startCreatesPlayersOnce() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let viewModel = VariantSwitchPlayerViewModel(videos: fixture.videos, dataManager: fixture.library)
    defer { viewModel.cleanup() }

    let flag = ChangeFlag()
    withObservationTracking { _ = viewModel.players } onChange: { flag.markChanged() }
    viewModel.start()
    #expect(viewModel.players.count == 2)
    #expect(flag.isChanged, "プレイヤーの組を作り直すと，グリッドへ通知される")
    #expect(!viewModel.showsNothingToPlay)

    let first = viewModel.players.map(ObjectIdentifier.init)
    viewModel.start()
    #expect(viewModel.players.map(ObjectIdentifier.init) == first)
  }

  @Test("差分の切り替えと削除モードの印が，画面へ通知される")
  func switchingAndMarkingNotify() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let viewModel = VariantSwitchPlayerViewModel(videos: fixture.videos, dataManager: fixture.library)
    defer { viewModel.cleanup() }

    let switched = ChangeFlag()
    withObservationTracking { _ = viewModel.activeIndex } onChange: { switched.markChanged() }
    viewModel.showVariant(at: 1)
    #expect(switched.isChanged)
    #expect(viewModel.activeIndex == 1)

    let marked = ChangeFlag()
    withObservationTracking { _ = viewModel.markedForDeletionIDs } onChange: { marked.markChanged() }
    viewModel.isDeleteMode = true
    viewModel.toggleMarkOnActiveVariant()
    #expect(marked.isChanged)
    viewModel.isDeleteMode = false
    #expect(viewModel.markedForDeletionIDs.isEmpty, "削除モードを抜けると印を外す（didSet が働く）")
  }
}
