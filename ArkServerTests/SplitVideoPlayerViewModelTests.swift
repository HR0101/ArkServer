import AVFoundation
import Foundation
import Observation
import Testing
@testable import ArkServer

/// 分割再生の ViewModel（#109: @Observable）．
/// 画面は `@State` で持つので，作っただけではプレイヤーを作らず，`start()` で 1 回だけ作ることを確かめる．
@MainActor
struct SplitVideoPlayerViewModelTests {
  private let url = URL(fileURLWithPath: "/tmp/no-such-video-for-split-tests.mp4")

  private final class ChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var changed = false
    var isChanged: Bool { lock.withLock { changed } }
    func markChanged() { lock.withLock { changed = true } }
  }

  @Test("作っただけでは，プレイヤーを作らない（@State が作り直しても，N 個の AVPlayer を作らない）")
  func initCreatesNoPlayers() {
    let viewModel = SplitVideoPlayerViewModel(url: url, splitCount: 4, duration: 120)
    #expect(viewModel.players.isEmpty)
    #expect(viewModel.splitCount == 4)
    #expect(viewModel.commonDuration == 30, "区間の長さは作った時点で決まる")
    #expect(viewModel.totalDuration == 120)
  }

  @Test("start で分割数ぶんのプレイヤーを作り，画面へ通知される．2 回目は何もしない")
  func startCreatesPlayersOnce() {
    let viewModel = SplitVideoPlayerViewModel(url: url, splitCount: 3, duration: 90)
    let flag = ChangeFlag()
    withObservationTracking { _ = viewModel.players } onChange: { flag.markChanged() }

    viewModel.start()
    #expect(viewModel.players.count == 3)
    #expect(flag.isChanged, "グリッドはプレイヤーの一覧を読むので，作ったら描き直される")

    let first = viewModel.players.map(ObjectIdentifier.init)
    viewModel.start()
    #expect(viewModel.players.map(ObjectIdentifier.init) == first, "2 回目は作り直さない")
    viewModel.cleanup()
  }

  @Test("分割数は 2〜9 に収める")
  func splitCountIsClamped() {
    #expect(SplitVideoPlayerViewModel(url: url, splitCount: 1, duration: 60).splitCount == 2)
    #expect(SplitVideoPlayerViewModel(url: url, splitCount: 20, duration: 60).splitCount == 9)
  }

  @Test("後片付けで，プレイヤーを止めて手放す")
  func cleanupReleasesPlayers() {
    let viewModel = SplitVideoPlayerViewModel(url: url, splitCount: 2, duration: 60)
    viewModel.start()
    viewModel.cleanup()
    #expect(viewModel.players.isEmpty)
    #expect(!viewModel.isPlaying)
  }

  @Test("シークバーの位置（束縛で書き換える値）の変更が通知される")
  func commonTimeNotifies() {
    let viewModel = SplitVideoPlayerViewModel(url: url, splitCount: 2, duration: 60)
    let flag = ChangeFlag()
    withObservationTracking { _ = viewModel.commonCurrentTime } onChange: { flag.markChanged() }
    viewModel.commonCurrentTime = 12
    #expect(flag.isChanged)
  }
}
