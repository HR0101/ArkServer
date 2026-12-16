import Foundation
import GRDB
import Testing
@testable import ArkServer

/// 既定を SQLite にしたこと（#120）：視聴状態の SQLite，バックアップから戻す先，既存ライブラリの見分け．
struct SQLiteDefaultMigrationTests {
  // MARK: - 補助

  private func makeRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("SQLiteDefaultMigrationTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  private func sampleDoc() -> WebSyncStore.SyncDoc {
    var doc = WebSyncStore.SyncDoc()
    doc.progress["v1"] = .init(t: 42, at: 1_000)
    doc.progress["v2"] = .init(t: 7.5, at: 2_000)
    doc.favorites["v1"] = .init(on: true, at: 1_500)
    doc.history = [.init(id: "v2", at: 2_000), .init(id: "v1", at: 1_000)]
    doc.historyRemoved["v9"] = 900
    doc.updatedAt = 2_000
    return doc
  }

  private func incoming(_ id: String, t: Double, at: Double) -> WebSyncStore.SyncDoc {
    var doc = WebSyncStore.SyncDoc()
    doc.progress[id] = .init(t: t, at: at)
    return doc
  }

  private func writeJSON(_ doc: WebSyncStore.SyncDoc, to root: URL) throws {
    try JSONEncoder().encode(doc).write(to: root.appendingPathComponent("websync.json"))
  }

  private func makeVideo(_ name: String) -> VideoItem {
    VideoItem(
      id: UUID(), originalFilename: name, internalFilename: name, duration: 12,
      importDate: Date(timeIntervalSince1970: 1_700_000_000), creationDate: nil, fileHash: "hash-\(name)"
    )
  }

  private func container(_ videos: [VideoItem]) -> DataContainer {
    DataContainer(videos: videos, albums: [], duplicateCheckStates: nil, schemaVersion: LibraryViewModel.librarySchemaVersion)
  }

  private func makeLibraryStore(_ root: URL) -> SQLiteLibraryStore {
    SQLiteLibraryStore(
      databaseURL: root.appendingPathComponent("library.sqlite"),
      legacyJSONURL: root.appendingPathComponent("library.json")
    )
  }

  // MARK: - 視聴状態の移行

  @Test func viewingStateMovesFromJSONToSQLiteWithoutTouchingTheJSON() throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let original = sampleDoc()
    try writeJSON(original, to: root)
    let jsonBefore = try Data(contentsOf: root.appendingPathComponent("websync.json"))

    let store = WebSyncStore(rootURL: root, saveDelay: 0, storageKind: .sqlite)
    let migrated = store.snapshot()

    #expect(migrated.progress["v1"]?.t == 42 && migrated.progress["v2"]?.t == 7.5)
    #expect(migrated.favorites["v1"]?.on == true)
    #expect(migrated.history.map(\.id) == ["v2", "v1"], "履歴の並びも保つ")
    #expect(migrated.historyRemoved["v9"] == 900)
    let fm = FileManager.default
    #expect(fm.fileExists(atPath: root.appendingPathComponent("websync.sqlite").path))
    #expect(fm.fileExists(atPath: root.appendingPathComponent("websync.pre-sqlite.json").path), "移す前の複製を残す")
    #expect(try Data(contentsOf: root.appendingPathComponent("websync.json")) == jsonBefore, "websync.json は書き換えない")
  }

  @Test func viewingStateWrittenToSQLiteIsReadBackAfterRestart() throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let store = WebSyncStore(rootURL: root, saveDelay: 0, storageKind: .sqlite)
    _ = store.merge(incoming: incoming("a", t: 10, at: 1))
    _ = store.merge(incoming: incoming("b", t: 20, at: 2))
    _ = store.merge(incoming: incoming("a", t: 30, at: 3))

    let reopened = WebSyncStore(rootURL: root, storageKind: .sqlite).snapshot()
    #expect(reopened.progress["a"]?.t == 30)
    #expect(reopened.progress["b"]?.t == 20)
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("websync.json").path),
            "SQLite のときは websync.json を作らない")
  }

  @Test func corruptedViewingStateIsRecoveredFromTheBackup() throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let store = WebSyncStore(rootURL: root, saveDelay: 0, backupInterval: 0, storageKind: .sqlite)
    _ = store.merge(incoming: incoming("a", t: 1, at: 1))
    _ = store.merge(incoming: incoming("a", t: 2, at: 2))
    store.flushPendingSave()
    #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("websync.backup.sqlite").path))

    let databaseURL = root.appendingPathComponent("websync.sqlite")
    for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: databaseURL.path + suffix) }
    try Data("not a database".utf8).write(to: databaseURL)

    let recovered = WebSyncStore(rootURL: root, storageKind: .sqlite).snapshot()
    #expect(recovered.progress["a"]?.t == 1, "直前のバックアップから戻す")
    let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
    #expect(names.contains { $0.hasPrefix("websync.corrupted-") && $0.hasSuffix(".sqlite") }, "壊れたファイルは消さずに退避する")
  }

  @Test func corruptedViewingStateWithoutBackupFallsBackToTheOldJSON() throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    try writeJSON(sampleDoc(), to: root)
    _ = WebSyncStore(rootURL: root, storageKind: .sqlite).snapshot()   // 移す
    let databaseURL = root.appendingPathComponent("websync.sqlite")
    for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: databaseURL.path + suffix) }
    try Data("broken".utf8).write(to: databaseURL)

    let recovered = WebSyncStore(rootURL: root, storageKind: .sqlite).snapshot()
    #expect(recovered.progress["v1"]?.t == 42, "バックアップが無ければ，移す前の websync.json から戻す（空で始めない）")
  }

  @Test func jsonSettingKeepsUsingWebsyncJSON() throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let store = WebSyncStore(rootURL: root, saveDelay: 0, storageKind: .json)
    _ = store.merge(incoming: incoming("a", t: 5, at: 1))
    #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("websync.json").path))
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("websync.sqlite").path))
  }

  // MARK: - バックアップから戻す（SQLite）

  @Test func restoringIntoSQLiteKeepsTheCurrentDatabaseAndWritesTheBackup() throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let store = makeLibraryStore(root)
    let old = [makeVideo("old.mp4")]
    #expect(store.save(container(old)) == nil)
    // 読み込みでバックアップ（library.backup.sqlite）ができる。
    guard case .loaded = store.load() else { Issue.record("読めるはず"); return }
    let current = [makeVideo("new1.mp4"), makeVideo("new2.mp4")]
    #expect(store.save(container(current)) == nil)

    let backupURL = root.appendingPathComponent("library.backup.sqlite")
    let outcome = try LibraryBackupRestoreService.restore(from: backupURL, into: store)

    #expect(outcome.container.videos.map(\.id) == old.map(\.id))
    let safety = try #require(outcome.safetyBackupURL)
    #expect(safety.lastPathComponent.hasPrefix("library.pre-restore-") && safety.pathExtension == "sqlite")
    #expect(SQLiteLibraryStore.readBackup(at: safety)?.videos.map(\.id) == current.map(\.id), "戻す前の内容を残す")
    guard case .loaded(let reloaded) = makeLibraryStore(root).load() else { Issue.record("読み直せるはず"); return }
    #expect(reloaded.videos.map(\.id) == old.map(\.id), "戻した内容が library.sqlite に入る（読み直しても同じ）")
  }

  @Test func aJSONBackupCanBeRestoredIntoSQLite() throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let store = makeLibraryStore(root)
    #expect(store.save(container([makeVideo("current.mp4")])) == nil)
    let fromJSON = [makeVideo("json1.mp4"), makeVideo("json2.mp4")]
    let jsonBackup = root.appendingPathComponent("library.backup.json")
    try JSONEncoder().encode(container(fromJSON)).write(to: jsonBackup)

    let outcome = try LibraryBackupRestoreService.restore(from: jsonBackup, into: store)

    #expect(outcome.container.videos.map(\.id) == fromJSON.map(\.id))
    guard case .loaded(let reloaded) = makeLibraryStore(root).load() else { Issue.record("読み直せるはず"); return }
    #expect(reloaded.videos.map(\.id) == fromJSON.map(\.id))
  }

  @Test func candidatesIncludeSQLiteBackupsAndThePreMigrationJSON() throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let videos = [makeVideo("a.mp4")]
    try JSONEncoder().encode(container(videos)).write(to: root.appendingPathComponent("library.json"))
    let store = makeLibraryStore(root)
    guard case .loaded = store.load() else { Issue.record("移せるはず"); return }   // 移す
    guard case .loaded = store.load() else { Issue.record("読めるはず"); return }   // バックアップができる

    let candidates = LibraryBackupRestoreService.discoverCandidates(in: root)
    let names = candidates.map(\.fileName)
    #expect(names.contains("library.backup.sqlite"))
    #expect(names.contains("library.pre-sqlite.json"))
    let sqliteCandidate = try #require(candidates.first { $0.fileName == "library.backup.sqlite" })
    guard case .valid(let summary) = sqliteCandidate.status else { Issue.record("SQLite のバックアップも中身を読める"); return }
    #expect(summary.videoCount == 1)
    #expect(LibraryBackupRestoreService.displayLabel(for: "library.pre-sqlite.json") == "SQLite へ移す前のライブラリ")
  }

  // MARK: - 既存のライブラリの見分け

  @Test func aFolderWithOnlyLibrarySQLiteCountsAsAnExistingLibrary() throws {
    let parent = try makeRoot(); defer { try? FileManager.default.removeItem(at: parent) }
    let folder = parent.appendingPathComponent(LibraryStorageLocation.libraryFolderName, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    #expect(!LibraryStorageLocation.hasExistingLibrary(in: parent))
    try Data().write(to: folder.appendingPathComponent("library.sqlite"))
    #expect(LibraryStorageLocation.hasExistingLibrary(in: parent))
  }
}
