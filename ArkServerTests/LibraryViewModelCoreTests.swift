import Foundation
import MediaServerKit
import Testing
@testable import ArkServer

/// `LibraryViewModel` のアルバム操作・ゴミ箱・お気に入り・欠損整理・ヘルススナップショット（#107）。
@MainActor
struct LibraryViewModelCoreTests {
  private func makeLibrary() throws -> (library: LibraryViewModel, root: URL, store: WatchStateStore) {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("LibraryViewModelCoreTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    let library = LibraryViewModel(storageEnvironment: LibraryStorageEnvironment(
      moviesDirectory: { root.appendingPathComponent("Movies", isDirectory: true) },
      downloadsDirectory: { root.appendingPathComponent("Downloads", isDirectory: true) },
      createDirectory: { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
    ))
    let store = WatchStateStore(store: WebSyncStore(rootURL: root, persistenceEnabled: false))
    library.attachFavoriteStore(store)
    return (library, root, store)
  }

  private func makeItem(
    name: String,
    isInTrash: Bool = false,
    trashedDate: Date? = nil,
    internalFilename: String? = nil
  ) -> VideoItem {
    VideoItem(
      id: UUID(),
      originalFilename: name,
      internalFilename: internalFilename ?? name,
      duration: 15,
      importDate: Date(timeIntervalSince1970: 1_000),
      creationDate: nil,
      fileHash: "h-\(name)",
      isInTrash: isInTrash,
      trashedDate: trashedDate
    )
  }

  @Test func albumCreationAdditionMoveRenameAndProtection() throws {
    let (library, root, _) = try makeLibrary()
    defer { try? FileManager.default.removeItem(at: root) }

    // システム予約名のアルバム作成は拒否される。
    #expect(library.createAlbum(name: LibraryViewModel.allVideosAlbumName, type: .video) == nil)
    #expect(library.createAlbum(name: LibraryViewModel.allPhotosAlbumName, type: .photo) == nil)

    let allAlbum = Album(id: UUID(), name: LibraryViewModel.allVideosAlbumName, videoIDs: [], type: .video)
    library.albums = [allAlbum]

    let aID = try #require(library.createAlbum(name: "Album A", type: .video))
    let bID = try #require(library.createAlbum(name: "Album B", type: .video))

    let v1 = makeItem(name: "v1.mp4")
    let v2 = makeItem(name: "v2.mp4")
    library.videos = [v1, v2]
    library.addVideosToAlbum(videoIDs: [v1.id, v2.id], albumID: allAlbum.id)

    // 既に入っている ID の重複追加は無視される。
    library.addVideosToAlbum(videoIDs: [v1.id, v2.id], albumID: aID)
    library.addVideosToAlbum(videoIDs: [v1.id], albumID: aID)
    let albumA = try #require(library.albums.first { $0.id == aID })
    #expect(albumA.videoIDs == [v1.id, v2.id])

    // システムアルバムから別アルバムへの移動では、システムアルバム側の所属を残す。
    library.moveVideos(videoIDs: [v1.id], from: allAlbum.id, to: bID)
    #expect(library.albums.first { $0.id == allAlbum.id }?.videoIDs == [v1.id, v2.id])
    #expect(library.albums.first { $0.id == bID }?.videoIDs == [v1.id])

    // カスタムアルバム間移動では移動元から外れ、重複しない。
    library.moveVideos(videoIDs: [v1.id, v2.id], from: aID, to: bID)
    #expect(library.albums.first { $0.id == aID }?.videoIDs.isEmpty == true)
    #expect(library.albums.first { $0.id == bID }?.videoIDs == [v1.id, v2.id])

    // リネーム・削除でシステムアルバムは保護される。
    library.renameAlbums([allAlbum.id: "HACKED", bID: "Renamed B"])
    #expect(library.albums.first { $0.id == allAlbum.id }?.name == LibraryViewModel.allVideosAlbumName)
    #expect(library.albums.first { $0.id == bID }?.name == "Renamed B")

    library.deleteAlbums(albumIDs: [allAlbum.id, aID], contentDisposal: .keep)
    #expect(library.albums.contains { $0.id == allAlbum.id })
    #expect(!library.albums.contains { $0.id == aID })
  }

  @Test func trashRestorePurgeAndFavoritesTransitions() throws {
    let (library, root, _) = try makeLibrary()
    defer { try? FileManager.default.removeItem(at: root) }

    let defaults = UserDefaults.standard
    let previousDays = defaults.object(forKey: "trashAutoDeleteDays")
    defer {
      if let previousDays { defaults.set(previousDays, forKey: "trashAutoDeleteDays") }
      else { defaults.removeObject(forKey: "trashAutoDeleteDays") }
    }
    library.trashAutoDeleteDays = 7

    let fresh = makeItem(name: "fresh.mp4")
    let expired = makeItem(
      name: "expired.mp4",
      isInTrash: true,
      trashedDate: Date().addingTimeInterval(-10 * 86_400)
    )
    library.videos = [fresh, expired]
    library.albums = [
      Album(id: UUID(), name: LibraryViewModel.allVideosAlbumName, videoIDs: [fresh.id, expired.id], type: .video)
    ]

    // お気に入りに追加 -> ゴミ箱へ移動するとお気に入りが外れる（#100）。
    library.toggleFavorite(videoIDs: [fresh.id])
    #expect(library.isFavorite(fresh.id))

    library.moveToTrash(videoIDs: [fresh.id])
    #expect(library.videos.first { $0.id == fresh.id }?.isInTrash == true)
    #expect(!library.isFavorite(fresh.id))

    // 復元すると通常状態へ戻る。
    library.restoreFromTrash(videoIDs: [fresh.id])
    #expect(library.videos.first { $0.id == fresh.id }?.isInTrash == false)
    #expect(library.videos.first { $0.id == fresh.id }?.trashedDate == nil)

    // 期限切れゴミ箱の自動パージ。
    library.purgeExpiredTrash()
    #expect(!library.videos.contains { $0.id == expired.id })
    #expect(library.videos.contains { $0.id == fresh.id })

    // emptyTrash で残りのゴミ箱項目を完全削除。
    library.moveToTrash(videoIDs: [fresh.id])
    library.emptyTrash()
    #expect(library.videos.isEmpty)
  }

  @Test func cleanupMissingFilesAndHealthSnapshot() throws {
    let (library, root, _) = try makeLibrary()
    defer { try? FileManager.default.removeItem(at: root) }

    let present = makeItem(name: "present.mp4")
    let missing = makeItem(name: "missing.mp4")
    try Data("ok".utf8).write(to: library.videoStorageURL.appendingPathComponent(present.internalFilename))

    library.videos = [present, missing]
    library.albums = [
      Album(id: UUID(), name: LibraryViewModel.allVideosAlbumName, videoIDs: [present.id, missing.id], type: .video)
    ]

    let removedCount = library.cleanupMissingFiles()
    #expect(removedCount == 1)
    #expect(library.videos.map(\.id) == [present.id])

    // ヘルススナップショットの状態遷移。
    library.libraryReadOnlySchemaVersion = nil
    library.libraryLoadFailure = nil
    library.refreshHealthSnapshot()
    #expect(library.snapshotHealth.value == .ready)

    library.libraryReadOnlySchemaVersion = 99
    library.refreshHealthSnapshot()
    #expect(library.snapshotHealth.value == .readOnly)

    library.libraryLoadFailure = LibraryLoadFailure(
      kind: .corrupted,
      filePath: root.appendingPathComponent("library.json").path,
      reason: "corrupted"
    )
    library.refreshHealthSnapshot()
    #expect(library.snapshotHealth.value == .failed)
  }
}
