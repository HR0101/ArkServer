import Foundation
import Observation
import Testing
@testable import ArkServer

/// 再生の切り替え役（#109: @Observable）．
/// プレイヤーを開く・閉じる（mode）と，ミニプレイヤー・一覧への戻り先の変更が，画面へ通知されることを確かめる．
@MainActor
struct PlaybackCoordinatorObservationTests {
  private final class ChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var changed = false
    var isChanged: Bool { lock.withLock { changed } }
    func markChanged() { lock.withLock { changed = true } }
  }

  private func track(_ read: @escaping () -> Void) -> ChangeFlag {
    let flag = ChangeFlag()
    withObservationTracking(read) { flag.markChanged() }
    return flag
  }

  private func video() -> VideoItem {
    VideoItem(
      id: UUID(), originalFilename: "a.mp4", internalFilename: "", duration: 10,
      importDate: Date(timeIntervalSince1970: 1_700_000_000), creationDate: nil, fileHash: "h"
    )
  }

  @Test("プレイヤーを開く・閉じると，再生画面を出し分ける画面（ContentView）へ通知される")
  func openingAndClosingNotify() {
    let coordinator = PlaybackCoordinator()
    let item = video()

    let opened = track { _ = coordinator.mode }
    coordinator.playSingle(playlist: [item], current: item)
    #expect(opened.isChanged)
    #expect(coordinator.isPresenting)

    let closed = track { _ = coordinator.isPresenting }
    coordinator.close()
    #expect(closed.isChanged)
    #expect(!coordinator.isPresenting)
  }

  @Test("ミニプレイヤーの切り替えが通知される")
  func miniPlayerNotifies() {
    let coordinator = PlaybackCoordinator()
    let flag = track { _ = coordinator.isMiniPlayerActive }
    coordinator.isMiniPlayerActive = true
    #expect(flag.isChanged)
  }

  @Test("差分動画を探す画面の開閉が通知される")
  func variantFinderNotifies() {
    let coordinator = PlaybackCoordinator()
    let flag = track { _ = coordinator.variantFinderAlbumID }
    coordinator.openVariantFinder(albumID: UUID(), itemIDs: [], hostSize: nil)
    #expect(flag.isChanged)
    coordinator.closeVariantFinder()
    #expect(coordinator.variantFinderAlbumID == nil)
  }
}
