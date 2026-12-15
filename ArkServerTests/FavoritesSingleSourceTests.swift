import Combine
import Foundation
import Observation
import Testing
@testable import ArkServer

/// お気に入りの置き場を `WatchStateStore`（websync.json）ひとつにしたことの確認（#100）。
@Suite(.serialized)
struct FavoritesSingleSourceTests {
  // MARK: - 補助

  /// 保存先を持たないライブラリ（読み込みも保存もしない）。
  @MainActor
  private func makeLibrary() -> LibraryViewModel {
    LibraryViewModel(storageEnvironment: LibraryStorageEnvironment(
      moviesDirectory: { nil },
      downloadsDirectory: { nil },
      createDirectory: { _ in }
    ))
  }

  /// 保存しない置き場。
  @MainActor
  private func makeStore() -> WatchStateStore {
    WatchStateStore(store: WebSyncStore(
      rootURL: URL(fileURLWithPath: NSTemporaryDirectory()), persistenceEnabled: false
    ))
  }

  @MainActor
  private func video(_ id: UUID = UUID(), trashed: Bool = false, legacyFavorite: Bool = false) -> VideoItem {
    var item = VideoItem(
      id: id, originalFilename: "\(id.uuidString).mp4", internalFilename: "", duration: 30,
      importDate: Date(timeIntervalSince1970: 1_700_000_000), creationDate: nil, fileHash: "",
      isInTrash: trashed
    )
    item.legacyIsFavorite = legacyFavorite
    return item
  }

  /// 旧データ欄にお気に入りが残っているか。
  @MainActor
  private func hasLegacyFavorites(_ library: LibraryViewModel) -> Bool {
    library.videos.contains { $0.legacyIsFavorite }
  }

  /// `Task` で次のループへ送られる移行の完了を待つ。
  @MainActor
  private func settle(until condition: @MainActor () -> Bool) async {
    let deadline = Date().addingTimeInterval(3)
    while !condition() && Date() < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  // MARK: - 保存の形（library.json）

  @Test @MainActor
  func oldLibraryFilesStillDecodeTheirFavoriteFlagForMigration() throws {
    let id = UUID()
    let json = """
    {"id":"\(id.uuidString)","originalFilename":"a.mp4","internalFilename":"a","duration":10,
     "importDate":0,"fileHash":"","isFavorite":true,"isInTrash":false}
    """
    let item = try JSONDecoder().decode(VideoItem.self, from: Data(json.utf8))
    #expect(item.legacyIsFavorite)
  }

  @Test @MainActor
  func libraryFilesNoLongerWriteTheFavoriteFlag() throws {
    let item = video(legacyFavorite: true)
    let data = try JSONEncoder().encode(item)
    let text = try #require(String(data: data, encoding: .utf8))
    #expect(!text.contains("isFavorite"))
    #expect(!text.contains("legacyIsFavorite"))
    // 読み戻しても，旧お気に入りは持ち越さない(置き場が正)。
    let decoded = try JSONDecoder().decode(VideoItem.self, from: data)
    #expect(!decoded.legacyIsFavorite)
    #expect(decoded.id == item.id)
  }

  // MARK: - 付け外し(置き場ひとつ)

  @Test @MainActor
  func togglingWritesOnlyToTheStore() {
    let library = makeLibrary()
    let store = makeStore()
    let a = UUID()
    library.videos = [video(a)]
    library.attachFavoriteStore(store)

    library.toggleFavorite(videoIDs: [a])
    #expect(store.isFavorite(a))
    #expect(library.isFavorite(a))
    #expect(library.favoriteIDs == [a])

    library.toggleFavorite(videoIDs: [a])
    #expect(!store.isFavorite(a))
    #expect(!library.isFavorite(a))
  }

  @Test @MainActor
  func togglingSeveralFavoritesAllIfAnyIsMissingElseUnfavoritesAll() {
    let library = makeLibrary()
    let store = makeStore()
    let (a, b) = (UUID(), UUID())
    library.videos = [video(a), video(b)]
    library.attachFavoriteStore(store)
    store.setFavorite(videoIDs: [a], isFavorite: true)

    // 1 つでも未登録(b)があれば，全部を登録する。
    library.toggleFavorite(videoIDs: [a, b])
    #expect(library.favoriteIDs == [a, b])
    // 全部登録済みなら，全部を外す。
    library.toggleFavorite(videoIDs: [a, b])
    #expect(library.favoriteIDs.isEmpty)
  }

  @Test @MainActor
  func favoritesMadeByOtherClientsShowUpWithoutAnySync() {
    let library = makeLibrary()
    let store = makeStore()
    let a = UUID()
    library.videos = [video(a)]
    library.attachFavoriteStore(store)

    // iPhone やブラウザが /sync で付けた分は，置き場に入った時点で一覧にも出る。
    store.setFavorite(videoIDs: [a], isFavorite: true)
    #expect(library.favoriteVideos.map(\.id) == [a])
  }

  /// 置き場（WatchStateStore）もライブラリも @Observable（#109）。一覧のセルは `library.isFavorite(id)` を読むので，
  /// 置き場が変わると，そのセルへ直接（同期で）知らせが届く（以前は，ライブラリ側で送り直していた）。
  @Test @MainActor
  func viewsAreToldWhenTheStoreChanges() {
    let library = makeLibrary()
    let store = makeStore()
    library.attachFavoriteStore(store)
    let id = UUID()
    let flag = ChangeFlag()
    withObservationTracking {
      _ = library.isFavorite(id)
    } onChange: {
      flag.markChanged()
    }

    store.setFavorite(videoIDs: [id], isFavorite: true)
    #expect(flag.isChanged)
    #expect(library.isFavorite(id))
  }

  private final class ChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var changed = false
    var isChanged: Bool { lock.withLock { changed } }
    func markChanged() { lock.withLock { changed = true } }
  }

  // MARK: - ゴミ箱

  @Test @MainActor
  func movingToTrashRemovesTheFavoriteFromTheStore() {
    let library = makeLibrary()
    let store = makeStore()
    let a = UUID()
    library.videos = [video(a)]
    library.attachFavoriteStore(store)
    library.toggleFavorite(videoIDs: [a])
    #expect(store.isFavorite(a))

    library.moveToTrash(videoIDs: [a])
    // 他の端末から復活しないよう，「外した」記録が置き場に残る。
    #expect(!store.isFavorite(a))
    #expect(store.favorites[a] == false)
    #expect(library.favoriteVideos.isEmpty)
  }

  @Test @MainActor
  func favoriteVideosExcludeTheTrash() {
    let library = makeLibrary()
    let store = makeStore()
    let (live, trashed) = (UUID(), UUID())
    library.videos = [video(live), video(trashed, trashed: true)]
    library.attachFavoriteStore(store)
    store.setFavorite(videoIDs: [live, trashed], isFavorite: true)

    #expect(library.favoriteVideos.map(\.id) == [live])
  }

  // MARK: - 旧データの移行

  @Test @MainActor
  func legacyFavoritesMoveToTheStoreOnce() async {
    let library = makeLibrary()
    let store = makeStore()
    let (legacy, plain) = (UUID(), UUID())
    library.videos = [video(legacy, legacyFavorite: true), video(plain)]

    library.attachFavoriteStore(store)
    await settle { store.isFavorite(legacy) }

    #expect(store.isFavorite(legacy))
    #expect(!store.isFavorite(plain))
    // 移したあとは旧データ欄を空にする(次回以降は読まない)。
    await settle { !hasLegacyFavorites(library) }
    #expect(!hasLegacyFavorites(library))
  }

  @Test @MainActor
  func migrationNeverOverridesWhatTheStoreAlreadyKnows() async {
    let library = makeLibrary()
    let store = makeStore()
    let (removedElsewhere, keptElsewhere) = (UUID(), UUID())
    // 置き場は「外した」記録を持つ(別の端末で外した)。旧データは「お気に入り」のまま。
    store.setFavorite(videoIDs: [removedElsewhere], isFavorite: false)
    store.setFavorite(videoIDs: [keptElsewhere], isFavorite: true)
    library.videos = [
      video(removedElsewhere, legacyFavorite: true),
      video(keptElsewhere, legacyFavorite: true)
    ]

    library.attachFavoriteStore(store)
    await settle { !hasLegacyFavorites(library) }

    #expect(!store.isFavorite(removedElsewhere))
    #expect(store.isFavorite(keptElsewhere))
  }

  @Test @MainActor
  func migrationSkipsItemsInTheTrash() async {
    let library = makeLibrary()
    let store = makeStore()
    let trashed = UUID()
    library.videos = [video(trashed, trashed: true, legacyFavorite: true)]

    library.attachFavoriteStore(store)
    await settle { !hasLegacyFavorites(library) }

    #expect(!store.isFavorite(trashed))
  }

  // MARK: - 置き場を繋ぐ前

  @Test @MainActor
  func withoutAStoreNothingIsKeptInMemoryAsASecondSource() {
    let library = makeLibrary()
    let a = UUID()
    library.videos = [video(a)]

    // 置き場が無いときに，メモリ上へ別のお気に入りを作らない(置き場が 2 つになるのを防ぐ)。
    library.toggleFavorite(videoIDs: [a])
    #expect(!library.isFavorite(a))
    #expect(library.favoriteIDs.isEmpty)

    // 繋いだあとは，何も持ち越さない。
    let store = makeStore()
    library.attachFavoriteStore(store)
    #expect(!library.isFavorite(a))
  }
}
