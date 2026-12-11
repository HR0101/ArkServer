import Foundation
import GRDB
import Testing
@testable import ArkServer

/// SQLite 版の保存先（#120 の段階 2）．JSON 版と同じ内容を往復できること，差分更新，移行前の安全策を確かめる．
struct SQLiteLibraryStoreTests {
  // MARK: - 補助

  private func makeRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("SQLiteLibraryStoreTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  private func makeStore(_ root: URL) -> SQLiteLibraryStore {
    SQLiteLibraryStore(
      databaseURL: root.appendingPathComponent("library.sqlite"),
      legacyJSONURL: root.appendingPathComponent("library.json")
    )
  }

  private func makeVideo(_ name: String) -> VideoItem {
    VideoItem(
      id: UUID(), originalFilename: name, internalFilename: name, duration: 12,
      importDate: Date(timeIntervalSince1970: 1_700_000_000), creationDate: nil, fileHash: "hash-\(name)", externalFilePath: "/Volumes/外付け/\(name)"
    )
  }

  private func container(videos: [VideoItem], albums: [Album] = [], states: [UUID: DuplicateCheckState]? = nil) -> DataContainer {
    DataContainer(videos: videos, albums: albums, duplicateCheckStates: states, schemaVersion: LibraryViewModel.librarySchemaVersion)
  }

  /// 読み込んだ結果から中身を取り出す（.loaded 以外は失敗として記録する）．
  private func loaded(_ store: SQLiteLibraryStore) -> DataContainer? {
    guard case .loaded(let container) = store.load() else {
      Issue.record("保存した内容を .loaded で読み戻せるはず")
      return nil
    }
    return container
  }

  // MARK: - 往復

  @Test func missingDatabaseWithoutLegacyJSONStartsEmpty() throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    guard case .empty = makeStore(root).load() else {
      Issue.record("どちらのファイルも無いときは .empty（初回起動）")
      return
    }
  }

  @Test func saveThenLoadRoundTripsVideosAlbumsAndOrder() throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let store = makeStore(root)
    let videos = [makeVideo("b.mp4"), makeVideo("a.mp4"), makeVideo("日本語の名前.mp4")]
    let album = Album(id: UUID(), name: "お気に入りの旅", videoIDs: videos.map(\.id), type: .video)

    #expect(store.save(container(videos: videos, albums: [album])) == nil)

    let result = try #require(loaded(store))
    #expect(result.videos.map(\.originalFilename) == ["b.mp4", "a.mp4", "日本語の名前.mp4"], "保存したときの並び順が保たれる")
    #expect(result.videos.map(\.id) == videos.map(\.id))
    #expect(result.videos.first?.externalFilePath == "/Volumes/外付け/b.mp4")
    #expect(result.videos.first?.importDate == Date(timeIntervalSince1970: 1_700_000_000))
    // 読み込み後に，システムのアルバム（すべての動画など）が補われるので，名前で探す．
    let restoredAlbum = try #require(result.albums.first { $0.name == "お気に入りの旅" })
    #expect(restoredAlbum.id == album.id)
    #expect(restoredAlbum.videoIDs == album.videoIDs)
    #expect(result.schemaVersion == LibraryViewModel.librarySchemaVersion)
  }

  @Test func sqliteAndJSONStoresReturnTheSameLibrary() throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let videos = (1...30).map { makeVideo("clip-\($0).mp4") }
    let album = Album(id: UUID(), name: "まとめ", videoIDs: videos.map(\.id), type: .video)
    let source = container(videos: videos, albums: [album])

    let jsonStore = JSONLibraryStore(dataFileURL: root.appendingPathComponent("library.json"), appRootURL: root)
    let sqliteStore = makeStore(root)
    #expect(jsonStore.save(source) == nil)
    #expect(sqliteStore.save(source) == nil)

    guard case .loaded(let fromJSON) = jsonStore.load(), case .loaded(let fromSQLite) = sqliteStore.load() else {
      Issue.record("どちらも .loaded で読めるはず")
      return
    }
    #expect(fromSQLite.videos.map(\.id) == fromJSON.videos.map(\.id))
    // 読み込みのたびに補われるシステムのアルバム（すべての動画など）は，ID が毎回新しくなるので，保存したアルバムだけを比べる．
    let jsonAlbum = try #require(fromJSON.albums.first { $0.name == "まとめ" })
    let sqliteAlbum = try #require(fromSQLite.albums.first { $0.name == "まとめ" })
    #expect(sqliteAlbum.id == jsonAlbum.id)
    #expect(sqliteAlbum.videoIDs == jsonAlbum.videoIDs)
    #expect(fromSQLite.albums.count == fromJSON.albums.count)
    #expect(fromSQLite.schemaVersion == fromJSON.schemaVersion)
  }

  // MARK: - 差分更新

  @Test func savingAgainAppliesAddsChangesAndRemovals() throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let store = makeStore(root)
    var kept = makeVideo("kept.mp4")
    let removed = makeVideo("removed.mp4")
    #expect(store.save(container(videos: [kept, removed])) == nil)

    kept.isInTrash = true
    kept.internalFilename = "kept-moved.mp4"
    let added = makeVideo("added.mp4")
    #expect(store.save(container(videos: [added, kept])) == nil)

    let result = try #require(loaded(store))
    #expect(result.videos.map(\.originalFilename) == ["added.mp4", "kept.mp4"], "追加・削除と，新しい並びが反映される")
    let restoredKept = try #require(result.videos.last)
    #expect(restoredKept.isInTrash, "変えた項目（ゴミ箱）が反映される")
    #expect(restoredKept.internalFilename == "kept-moved.mp4")
  }

  @Test func unchangedRowsAreNotRewritten() throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let store = makeStore(root)
    let videos = [makeVideo("a.mp4"), makeVideo("b.mp4")]
    #expect(store.save(container(videos: videos)) == nil)

    // 変えずにもう一度保存すると，データベースの総変更数（total_changes）が増えない行がある，ではなく，
    // 同じ内容を書いても UPSERT の WHERE 句で更新されない．ここでは行の物理 ID（rowid）が変わらないことで確かめる．
    let databaseURL = root.appendingPathComponent("library.sqlite")
    let before = try DatabaseQueue(path: databaseURL.path).read { try Int.fetchAll($0, sql: "SELECT rowid FROM videos ORDER BY position") }
    #expect(store.save(container(videos: videos)) == nil)
    let after = try DatabaseQueue(path: databaseURL.path).read { try Int.fetchAll($0, sql: "SELECT rowid FROM videos ORDER BY position") }
    #expect(before == after)
    #expect(before.count == 2)
  }

  @Test func duplicateCheckStatesAreReplaced() throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let store = makeStore(root)
    // 読み込み時に，存在しないアルバムの状態は捨てられるので，アルバムも一緒に保存する．
    let album = Album(id: UUID(), name: "確認用", videoIDs: [], type: .video)
    let albumID = album.id
    let state = DuplicateCheckState(checkedAt: Date(timeIntervalSince1970: 1_700_000_000), albumSignature: "sig-1")
    #expect(store.save(container(videos: [], albums: [album], states: [albumID: state])) == nil)
    #expect(try #require(loaded(store)).duplicateCheckStates?[albumID] == state)

    #expect(store.save(container(videos: [], albums: [album], states: nil)) == nil)
    #expect(try #require(loaded(store)).duplicateCheckStates == nil, "状態が無くなったら，前の状態は残らない")
  }

  // MARK: - 安全策

  // MARK: - library.json からの移行（段階 3）

  /// 移行元の library.json を作る（JSON 版で保存する）．
  private func writeLegacyLibrary(_ root: URL, videos: [VideoItem], albums: [Album] = []) throws -> URL {
    let legacy = root.appendingPathComponent("library.json")
    let jsonStore = JSONLibraryStore(dataFileURL: legacy, appRootURL: root)
    #expect(jsonStore.save(container(videos: videos, albums: albums)) == nil)
    return legacy
  }

  @Test func legacyJSONIsCopiedToSQLiteAndLeftUntouched() throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let videos = (1...40).map { makeVideo("legacy-\($0).mp4") }
    let album = Album(id: UUID(), name: "旅行", videoIDs: videos.prefix(10).map(\.id), type: .video)
    let legacy = try writeLegacyLibrary(root, videos: videos, albums: [album])
    let legacyBytes = try Data(contentsOf: legacy)

    let store = makeStore(root)
    guard case .loaded(let migrated) = store.load() else {
      Issue.record("library.json があって library.sqlite が無いときは，複製して .loaded を返すはず")
      return
    }

    #expect(migrated.videos.map(\.id) == videos.map(\.id), "動画の件数と並びが元と一致する")
    let migratedAlbum = try #require(migrated.albums.first { $0.name == "旅行" })
    #expect(migratedAlbum.id == album.id)
    #expect(migratedAlbum.videoIDs == album.videoIDs)
    #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("library.sqlite").path))
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("library.sqlite.migrating").path), "一時ファイルは残らない")
    #expect(try Data(contentsOf: legacy) == legacyBytes, "library.json は 1 バイトも変えない")

    // 2 回目以降は SQLite から読む（library.json が無くなっても読める）．
    try FileManager.default.removeItem(at: legacy)
    let secondStore = makeStore(root)
    let second = try #require(loaded(secondStore))
    #expect(second.videos.map(\.id) == videos.map(\.id))
    #expect(second.albums.first { $0.name == "旅行" }?.id == album.id, "再読み込みしても，保存したアルバムの ID が保たれる")
  }

  @Test func changesAfterMigrationGoToSQLiteOnly() throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let original = makeVideo("before.mp4")
    let legacy = try writeLegacyLibrary(root, videos: [original])
    let legacyBytes = try Data(contentsOf: legacy)

    let store = makeStore(root)
    var current = try #require(loaded(store))
    current.videos.append(makeVideo("after.mp4"))
    #expect(store.save(current) == nil)

    #expect(try #require(loaded(makeStore(root))).videos.map(\.originalFilename) == ["before.mp4", "after.mp4"])
    #expect(try Data(contentsOf: legacy) == legacyBytes, "移行後の変更は，library.json には書かれない（古いまま）")
  }

  @Test func corruptLegacyJSONFailsAndCreatesNoDatabase() throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let legacy = root.appendingPathComponent("library.json")
    let garbage = Data("これは JSON ではありません".utf8)
    try garbage.write(to: legacy)

    guard case .failed = makeStore(root).load() else {
      Issue.record("壊れた library.json は，空の SQLite に置き換えず，失敗にするはず")
      return
    }
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("library.sqlite").path))
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("library.sqlite.migrating").path))
    #expect(try Data(contentsOf: legacy) == garbage, "library.json は書き換えない")
  }

  @Test func newerLegacyJSONIsNotMigrated() throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let legacy = root.appendingPathComponent("library.json")
    let newer = LibraryViewModel.librarySchemaVersion + 1
    let jsonStore = JSONLibraryStore(dataFileURL: legacy, appRootURL: root)
    #expect(jsonStore.save(DataContainer(videos: [makeVideo("x.mp4")], albums: [], duplicateCheckStates: nil, schemaVersion: newer)) == nil)

    guard case .failed(let failure) = makeStore(root).load() else {
      Issue.record("このアプリより新しい形式の library.json は，移行せずに失敗にするはず")
      return
    }
    #expect(failure.kind == .newerSchemaUnreadable)
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("library.sqlite").path))
  }

  @Test func staleTemporaryFileFromAnInterruptedMigrationIsDiscarded() throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    _ = try writeLegacyLibrary(root, videos: [makeVideo("a.mp4")])
    // 前回の移行が途中で止まった痕跡（壊れた一時ファイル）．
    try Data(repeating: 0x42, count: 2048).write(to: root.appendingPathComponent("library.sqlite.migrating"))

    let result = try #require(loaded(makeStore(root)))
    #expect(result.videos.map(\.originalFilename) == ["a.mp4"])
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("library.sqlite.migrating").path))
  }

  @Test func emptyLegacyJSONStartsEmptyWithoutCreatingADatabase() throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    try Data().write(to: root.appendingPathComponent("library.json"))   // 書きかけで終わった空ファイル

    guard case .empty = makeStore(root).load() else {
      Issue.record("空の library.json（バックアップも無い）は，初回と同じ .empty のはず")
      return
    }
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("library.sqlite").path))
  }

  // MARK: - 安全策

  @Test func newerDataSchemaOpensReadOnly() throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let store = makeStore(root)
    let newer = LibraryViewModel.librarySchemaVersion + 1
    #expect(store.save(DataContainer(videos: [makeVideo("x.mp4")], albums: [], duplicateCheckStates: nil, schemaVersion: newer)) == nil)

    guard case .loadedReadOnly(_, let version) = store.load() else {
      Issue.record("このビルドより新しいデータ形式は，読み取り専用で開くはず")
      return
    }
    #expect(version == newer)
  }

  @Test func corruptFileIsReportedAsFailureAndLeftUntouched() throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let databaseURL = root.appendingPathComponent("library.sqlite")
    let garbage = Data(repeating: 0x41, count: 4096)
    try garbage.write(to: databaseURL)

    guard case .failed(let failure) = makeStore(root).load() else {
      Issue.record("壊れたファイルは，空のライブラリにせず，失敗にするはず")
      return
    }
    #expect(failure.kind == .corrupted)
    #expect(try Data(contentsOf: databaseURL) == garbage, "壊れたファイルは書き換えない")
  }

  @Test func saveFailureIsReported() throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let store = SQLiteLibraryStore(
      databaseURL: root.appendingPathComponent("no-such-folder").appendingPathComponent("library.sqlite"),
      legacyJSONURL: root.appendingPathComponent("library.json")
    )
    #expect(store.save(container(videos: [])) != nil, "開けないときは，握りつぶさず理由を返す")
  }

  // MARK: - 切り替え

  @Test func storeKindDefaultsToJSONAndOnlyExactSqliteSelectsSQLite() throws {
    let suite = "LibraryStoreKindTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    #expect(LibraryStoreKind.resolve(defaults: defaults) == .json, "未設定は JSON")
    defaults.set("sqlite", forKey: LibraryStoreKind.defaultsKey)
    #expect(LibraryStoreKind.resolve(defaults: defaults) == .sqlite)
    defaults.set("sqlit", forKey: LibraryStoreKind.defaultsKey)
    #expect(LibraryStoreKind.resolve(defaults: defaults) == .json, "書き間違いは JSON のまま")
  }
}
