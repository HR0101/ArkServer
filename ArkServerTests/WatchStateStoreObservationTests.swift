import Foundation
import Observation
import Testing
@testable import ArkServer

/// 視聴の記録（#109: @Observable）．
/// 再生中の記録は保管庫へ送るだけで画面へは知らせず，区切りの良い所（publishPendingChanges）でだけ知らせる，
/// という作りが @Observable でも保たれることを確かめる（一覧が数秒おきに描き直されないため）．
@MainActor
@Suite(.serialized)
struct WatchStateStoreObservationTests {
  private final class ChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var changed = false
    var isChanged: Bool { lock.withLock { changed } }
    func markChanged() { lock.withLock { changed = true } }
  }

  private func makeStore() -> WatchStateStore {
    WatchStateStore(store: WebSyncStore(rootURL: URL(fileURLWithPath: NSTemporaryDirectory()), persistenceEnabled: false))
  }

  private func track(_ read: @escaping () -> Void) -> ChangeFlag {
    let flag = ChangeFlag()
    withObservationTracking(read) { flag.markChanged() }
    return flag
  }

  @Test("再生中の記録では，視聴済みバー（progress を読む画面）へ知らせず，区切りで知らせる")
  func progressIsPublishedOnlyAtCheckpoints() {
    let store = makeStore()
    let id = UUID()

    let duringPlayback = track { _ = store.watchedFraction(for: id, duration: 600) }
    store.recordProgress(videoID: id, seconds: 120, duration: 600, force: true)
    #expect(!duringPlayback.isChanged, "再生中の記録では，一覧を描き直さない")
    #expect(store.resumeSeconds(for: id, duration: 600) == 120, "保管庫の最新値は，すぐ読める")

    let atCheckpoint = track { _ = store.watchedFraction(for: id, duration: 600) }
    store.publishPendingChanges()
    #expect(atCheckpoint.isChanged, "区切りの良い所で，画面へ知らせる")
    #expect(store.watchedFraction(for: id, duration: 600) > 0)
  }

  @Test("お気に入りの付け外しは，すぐ画面へ知らせる")
  func favoritesNotifyImmediately() {
    let store = makeStore()
    let id = UUID()
    let flag = track { _ = store.isFavorite(id) }
    store.setFavorite(videoIDs: [id], isFavorite: true)
    #expect(flag.isChanged)
    #expect(store.isFavorite(id))
  }

  @Test("お気に入りを付けると，サイドバーのレールの件数が数え直される")
  func railCountsFollowFavorites() async {
    let library = LibraryViewModel(storageEnvironment: LibraryStorageEnvironment(
      moviesDirectory: { nil }, downloadsDirectory: { nil }, createDirectory: { _ in }
    ))
    let id = UUID()
    library.videos = [VideoItem(
      id: id, originalFilename: "a.mp4", internalFilename: "", duration: 30,
      importDate: Date(timeIntervalSince1970: 1_700_000_000), creationDate: nil, fileHash: ""
    )]
    let store = makeStore()
    let rail = RailCountsModel(dataManager: library, watchState: store)
    rail.start()
    #expect(rail.counts.favorites == 0)

    store.setFavorite(videoIDs: [id], isFavorite: true)
    let deadline = Date().addingTimeInterval(3)
    while Date() < deadline, rail.counts.favorites != 1 {
      try? await Task.sleep(for: .milliseconds(20))
    }
    #expect(rail.counts.favorites == 1, "少し待ってから（まとめて）数え直す")
  }
}
