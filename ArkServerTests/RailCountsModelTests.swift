import Foundation
import Observation
import Testing
@testable import ArkServer

/// サイドバーのレールの件数（#109）。
/// `@Observable` に移し，画面が `@State` で持つようにしたので，`init` では数えず，
/// `start()` で数え始めること，ライブラリの変化に追従して画面へ通知されることを確かめる。
@MainActor
struct RailCountsModelTests {
  /// onChange が呼ばれたかどうかを，Sendable な形で持つ箱。
  private final class ChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var changed = false

    var isChanged: Bool {
      lock.lock()
      defer { lock.unlock() }
      return changed
    }

    func markChanged() {
      lock.lock()
      changed = true
      lock.unlock()
    }
  }

  /// 保存先を持たないライブラリ（読み込みも保存もしない）。
  private func makeLibrary() -> LibraryViewModel {
    LibraryViewModel(storageEnvironment: LibraryStorageEnvironment(
      moviesDirectory: { nil },
      downloadsDirectory: { nil },
      createDirectory: { _ in }
    ))
  }

  /// 保存しない置き場。
  private func makeWatchState() -> WatchStateStore {
    WatchStateStore(store: WebSyncStore(
      rootURL: URL(fileURLWithPath: NSTemporaryDirectory()), persistenceEnabled: false
    ))
  }

  private func item(_ type: MediaType = .video, trashed: Bool = false) -> VideoItem {
    let id = UUID()
    return VideoItem(
      id: id, originalFilename: "\(id.uuidString).mp4", internalFilename: "", duration: 30,
      importDate: Date(timeIntervalSince1970: 1_700_000_000), creationDate: nil, fileHash: "",
      mediaType: type, isInTrash: trashed
    )
  }

  private func waitUntil(_ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(3)
    while Date() < deadline {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
  }

  @Test("作っただけでは数えない（@State が作り直しても，全件を数え直さない）")
  func initDoesNotCount() {
    let library = makeLibrary()
    library.videos = [item(), item(), item(.photo)]

    let model = RailCountsModel(dataManager: library, watchState: makeWatchState())

    #expect(model.counts == RailCountsModel.Counts())
  }

  @Test("start で数え，ゴミ箱は別に数える")
  func startCounts() {
    let library = makeLibrary()
    library.videos = [item(), item(), item(.photo), item(trashed: true)]
    let model = RailCountsModel(dataManager: library, watchState: makeWatchState())

    model.start()

    #expect(model.counts.trash == 1)
    #expect(model.counts.favorites == 0)
  }

  @Test("start のあとは，ライブラリの変化に追従して数え直し，件数を読む画面へ通知される")
  func followsLibraryChangesAndNotifies() async {
    let library = makeLibrary()
    let model = RailCountsModel(dataManager: library, watchState: makeWatchState())
    model.start()
    #expect(model.counts.trash == 0)

    let flag = ChangeFlag()
    withObservationTracking {
      _ = model.counts
    } onChange: {
      flag.markChanged()
    }

    library.videos = [item(trashed: true), item(trashed: true)]

    #expect(await waitUntil { model.counts.trash == 2 }, "少し待ってから（まとめて）数え直す")
    #expect(flag.isChanged)
  }

  @Test("start を 2 回呼んでも，購読は重ならず，数え直しの結果も同じ")
  func startIsIdempotent() async {
    let library = makeLibrary()
    let model = RailCountsModel(dataManager: library, watchState: makeWatchState())
    model.start()
    model.start()

    library.videos = [item(trashed: true)]

    #expect(await waitUntil { model.counts.trash == 1 })
  }
}
