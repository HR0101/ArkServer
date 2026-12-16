import Foundation
import Testing
@testable import ArkServer

/// library.json と websync.json の保存・読み込みの安全性（#78，#84，#101，#18，#90）．
struct LibraryPersistenceTests {
  // MARK: - 補助

  private func makeDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("LibraryPersistenceTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func encode(schemaVersion: Int?) throws -> Data {
    try JSONEncoder().encode(
      DataContainer(videos: [], albums: [], duplicateCheckStates: nil, schemaVersion: schemaVersion)
    )
  }

  private func libraryURL(_ root: URL) -> URL { root.appendingPathComponent("library.json") }

  private func load(_ root: URL) -> LibraryLoadResult {
    LibraryViewModel.loadLibrary(dataFileURL: libraryURL(root), appRootURL: root)
  }

  private func contents(_ root: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).sorted()
  }

  /// ライブラリの読み込み・保存の結果を待つ（読み込みは非同期で走る）．
  @MainActor
  private func wait(timeout: TimeInterval = 5, until condition: @MainActor () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline {
      try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
  }

  @MainActor
  private func makeViewModel(parent: URL, createDirectory: ((URL) throws -> Void)? = nil) -> LibraryViewModel {
    let environment = LibraryStorageEnvironment(
      moviesDirectory: { parent.appendingPathComponent("Movies") },
      downloadsDirectory: { parent.appendingPathComponent("Downloads") },
      createDirectory: createDirectory ?? { url in
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
      }
    )
    // このテストは library.json の安全策を確かめるので，JSON 版を使う（既定の SQLite 版は SQLiteLibraryStoreTests で確かめる）。
    let root = appRoot(parent)
    return LibraryViewModel(
      storageEnvironment: environment,
      libraryStore: JSONLibraryStore(dataFileURL: libraryURL(root), appRootURL: root)
    )
  }

  private func appRoot(_ parent: URL) -> URL {
    parent.appendingPathComponent("Movies").appendingPathComponent("MacVideoServerData")
  }

  // MARK: - #78 読み込みの分類

  @Test func missingFileStartsEmpty() throws {
    let root = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    guard case .empty = load(root) else {
      Issue.record("ファイルが無いときだけ .empty になるはず")
      return
    }
  }

  @Test func unreadableFileIsAFailureNotAnEmptyLibrary() throws {
    let root = try makeDirectory()
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: libraryURL(root).path)
      try? FileManager.default.removeItem(at: root)
    }
    let original = try encode(schemaVersion: LibraryViewModel.librarySchemaVersion)
    try original.write(to: libraryURL(root))
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: libraryURL(root).path)

    guard case .failed(let failure) = load(root) else {
      Issue.record("読めないファイルは .failed になるはず")
      return
    }
    #expect(failure.kind == .unreadable)
    #expect(failure.filePath == libraryURL(root).path)
    #expect(!failure.reason.isEmpty)
    #expect(contents(root) == ["library.json"], "退避・バックアップなど，余計なファイルを作らない")
  }

  @Test func currentSchemaLoadsAndRotatesBackup() throws {
    let root = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try encode(schemaVersion: LibraryViewModel.librarySchemaVersion).write(to: libraryURL(root))

    guard case .loaded = load(root) else {
      Issue.record(".loaded になるはず")
      return
    }
    #expect(contents(root).contains("library.backup.json"))
  }

  @Test func newerSchemaOpensReadOnlyAndKeepsBackupsUntouched() throws {
    let root = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let newer = LibraryViewModel.librarySchemaVersion + 1
    try encode(schemaVersion: newer).write(to: libraryURL(root))

    guard case .loadedReadOnly(_, let version) = load(root) else {
      Issue.record("新しい形式は .loadedReadOnly になるはず")
      return
    }
    #expect(version == newer)
    #expect(contents(root) == ["library.json"], "バックアップも更新しない")
  }

  @Test func undecodableNewerSchemaIsNotOverwrittenByBackups() throws {
    let root = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let newer = LibraryViewModel.librarySchemaVersion + 1
    // 新しい形式で項目の型が変わり，このビルドでは解釈できない
    let broken = Data(#"{"schemaVersion": \#(newer), "videos": "new-format", "albums": []}"#.utf8)
    try broken.write(to: libraryURL(root))
    // 古い形式のバックアップがあっても，それで上書きしてはならない
    try encode(schemaVersion: 1).write(to: root.appendingPathComponent("library.backup.json"))

    guard case .failed(let failure) = load(root) else {
      Issue.record("解釈できない新形式は .failed になるはず")
      return
    }
    #expect(failure.kind == .newerSchemaUnreadable)
    #expect(try Data(contentsOf: libraryURL(root)) == broken)
    #expect(!contents(root).contains { $0.hasPrefix("library.corrupted") })
  }

  @Test func corruptedFileRecoversFromBackupAndKeepsACopy() throws {
    let root = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try Data("{ broken".utf8).write(to: libraryURL(root))
    try encode(schemaVersion: 1).write(to: root.appendingPathComponent("library.backup.json"))

    guard case .recovered = load(root) else {
      Issue.record("バックアップから .recovered になるはず")
      return
    }
    #expect(contents(root).contains { $0.hasPrefix("library.corrupted") })
  }

  @Test func corruptedFileWithoutBackupIsAFailureAndStaysOnDisk() throws {
    let root = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let broken = Data("{ broken".utf8)
    try broken.write(to: libraryURL(root))

    guard case .failed(let failure) = load(root) else {
      Issue.record("復元できない破損は .failed になるはず")
      return
    }
    #expect(failure.kind == .corrupted)
    #expect(try Data(contentsOf: libraryURL(root)) == broken, "空で上書きしない")
    #expect(contents(root).contains { $0.hasPrefix("library.corrupted") }, "原因調査用に退避する")
  }

  @Test func emptyFileRecoversFromBackupOrStartsFresh() throws {
    let root = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try Data().write(to: libraryURL(root))
    guard case .empty = load(root) else {
      Issue.record("バックアップが無い空ファイルは .empty")
      return
    }
    try encode(schemaVersion: 1).write(to: root.appendingPathComponent("library.backup.json"))
    guard case .recovered = load(root) else {
      Issue.record("バックアップがあれば .recovered")
      return
    }
  }

  @Test func recognizesMissingFileErrors() {
    let cocoa = CocoaError(.fileReadNoSuchFile)
    #expect(LibraryViewModel.isFileNotFound(cocoa))
    let posix = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))
    #expect(LibraryViewModel.isFileNotFound(posix))
    let wrapped = NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError, userInfo: [NSUnderlyingErrorKey: posix])
    #expect(LibraryViewModel.isFileNotFound(wrapped))
    let permission = CocoaError(.fileReadNoPermission)
    #expect(!LibraryViewModel.isFileNotFound(permission))
  }

  // MARK: - #78 読み取り専用・読み込み失敗の画面状態

  @Test @MainActor func readOnlyLibraryNeverWritesBack() async throws {
    let parent = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: parent) }
    let root = appRoot(parent)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let original = try encode(schemaVersion: LibraryViewModel.librarySchemaVersion + 1)
    try original.write(to: libraryURL(root))

    let viewModel = makeViewModel(parent: parent)
    #expect(await wait { viewModel.isLibraryLoaded })
    #expect(viewModel.isLibraryReadOnly)

    viewModel.saveData()
    viewModel.flushPendingSave()
    try await Task.sleep(for: .milliseconds(600))
    #expect(try Data(contentsOf: libraryURL(root)) == original, "新しい形式を旧形式で上書きしない")
    #expect(!contents(root).contains("library.backup.json"))
  }

  @Test @MainActor func loadFailureBlocksInitializationAndRecoversOnRetry() async throws {
    let parent = try makeDirectory()
    let root = appRoot(parent)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let original = try encode(schemaVersion: LibraryViewModel.librarySchemaVersion)
    try original.write(to: libraryURL(root))
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: libraryURL(root).path)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: libraryURL(root).path)
      try? FileManager.default.removeItem(at: parent)
    }

    let viewModel = makeViewModel(parent: parent)
    #expect(await wait { viewModel.libraryLoadFailure != nil })
    #expect(viewModel.libraryLoadFailure?.kind == .unreadable)
    #expect(!viewModel.isLibraryLoaded, "読めないままライブラリを空で始めない")

    viewModel.saveData()
    viewModel.flushPendingSave()
    try await Task.sleep(for: .milliseconds(600))
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: libraryURL(root).path)
    #expect(try Data(contentsOf: libraryURL(root)) == original, "失敗中は何も書かない")

    // 原因（権限）が直ったら，再試行で読み込める
    viewModel.retryLoadingLibrary()
    #expect(await wait { viewModel.isLibraryLoaded })
    #expect(viewModel.libraryLoadFailure == nil)
  }

  // MARK: - #84 保存の失敗を握りつぶさない

  @Test func writeContainerReportsFailure() throws {
    let container = DataContainer(videos: [], albums: [], duplicateCheckStates: nil, schemaVersion: 1)
    let missing = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)/library.json")
    let failure = LibraryViewModel.writeContainer(container, to: missing)
    #expect(failure?.filePath == missing.path)
    #expect(failure?.reason.isEmpty == false)

    let root = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(LibraryViewModel.writeContainer(container, to: libraryURL(root)) == nil)
  }

  @Test @MainActor func saveResultShowsAndClearsTheWarning() async throws {
    let parent = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: parent) }
    let viewModel = makeViewModel(parent: parent)
    #expect(await wait { viewModel.isLibraryLoaded })
    #expect(viewModel.librarySaveFailure == nil)

    let failure = LibrarySaveFailure(filePath: "/x/library.json", reason: "ディスクの空き容量がありません")
    viewModel.recordSaveResult(failure)
    #expect(viewModel.librarySaveFailure == failure)

    // 再試行で書き込めたら，警告が消える
    viewModel.retrySavingLibrary()
    #expect(await wait { viewModel.librarySaveFailure == nil })
  }

  /// 別の ViewModel が保存の世代を進めても，こちらの保存が黙って捨てられないこと。
  /// 以前は，書き込んだ世代の記録をアプリ全体で 1 つ共有していたため，先に別のライブラリが世代を進めると，
  /// 新しく作ったライブラリの保存（世代が小さい）が，エラーも出さずに破棄された。
  /// アプリ全体のテストでだけ `saveResultShowsAndClearsTheWarning` が落ちていた原因でもある。
  @Test @MainActor func aSecondLibraryStillSavesAfterAnotherOneAdvancedTheGeneration() async throws {
    let parentA = try makeDirectory()
    let parentB = try makeDirectory()
    defer {
      try? FileManager.default.removeItem(at: parentA)
      try? FileManager.default.removeItem(at: parentB)
    }
    let first = makeViewModel(parent: parentA)
    #expect(await wait { first.isLibraryLoaded })
    let advancedGenerations = 5
    for _ in 0..<advancedGenerations { first.flushPendingSave() }

    let second = makeViewModel(parent: parentB)
    #expect(await wait { second.isLibraryLoaded })
    let secondFile = libraryURL(appRoot(parentB))
    try? FileManager.default.removeItem(at: secondFile)

    second.flushPendingSave()
    #expect(FileManager.default.fileExists(atPath: secondFile.path), "世代が小さくても，このライブラリの最初の保存は書かれる")
  }

  // MARK: - #18 / #90 保存先の準備の再試行

  @Test @MainActor func storageInitializationRetryRecoversWhenTheCauseIsFixed() async throws {
    let parent = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: parent) }
    var failing = true
    let viewModel = makeViewModel(parent: parent) { url in
      if failing { throw CocoaError(.fileWriteNoPermission) }
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    #expect(viewModel.storageInitializationError?.stage == .directoryCreation)
    #expect(!viewModel.isStorageReady)
    #expect(viewModel.storageInitializationError?.recoverySuggestion.contains("再試行") == true)

    viewModel.retryStorageInitialization()
    #expect(viewModel.storageInitializationError != nil, "原因が直っていなければ，エラーのまま")

    failing = false
    viewModel.retryStorageInitialization()
    #expect(viewModel.storageInitializationError == nil)
    #expect(await wait { viewModel.isLibraryLoaded })
  }

  @Test @MainActor func lookupFailureCannotBeRetriedInPlace() {
    let environment = LibraryStorageEnvironment(
      moviesDirectory: { nil },
      downloadsDirectory: { URL(fileURLWithPath: "/unused") },
      createDirectory: { _ in }
    )
    let viewModel = LibraryViewModel(storageEnvironment: environment)
    viewModel.retryStorageInitialization()
    #expect(viewModel.storageInitializationError?.stage == .moviesDirectoryLookup)
    #expect(viewModel.storageInitializationError?.recoverySuggestion.contains("再起動") == true)
  }

  @Test func revealTargetFallsBackToTheNearestExistingFolder() throws {
    let root = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let missing = root.appendingPathComponent("gone/Movies/MacVideoServerData")
    #expect(LibraryViewModel.nearestExistingURL(forPath: missing.path).path == root.path)
    #expect(LibraryViewModel.nearestExistingURL(forPath: root.path).path == root.path)
  }

  // MARK: - #101 WebSyncStore の保存

  private func incoming(_ id: String, t: Double, at: Double) -> WebSyncStore.SyncDoc {
    var doc = WebSyncStore.SyncDoc()
    doc.progress[id] = .init(t: t, at: at)
    return doc
  }

  @Test func syncStoreCoalescesRapidUpdatesIntoOneWrite() throws {
    let root = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = WebSyncStore(rootURL: root, saveDelay: 60)
    for step in 1...50 {
      _ = store.merge(incoming: incoming("a", t: Double(step), at: Double(step)))
    }
    #expect(!contents(root).contains { $0.hasPrefix("websync") }, "デバウンス中は，更新のたびには書かない")

    store.flushPendingSave()
    #expect(WebSyncStore(rootURL: root).snapshot().progress["a"]?.t == 50, "最後の内容が 1 回で書かれる")
  }

  @Test func syncStoreWritesAfterTheDelay() async throws {
    let root = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = WebSyncStore(rootURL: root, saveDelay: 0.1)
    _ = store.merge(incoming: incoming("a", t: 7, at: 1))
    try await Task.sleep(for: .milliseconds(600))
    #expect(WebSyncStore(rootURL: root).snapshot().progress["a"]?.t == 7)
  }

  @Test func syncStoreDoesNotCopyTheBackupOnEveryWrite() throws {
    let root = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = WebSyncStore(rootURL: root, saveDelay: 0, backupInterval: 600, storageKind: .json)
    let backupURL = root.appendingPathComponent("websync.backup.json")

    _ = store.merge(incoming: incoming("a", t: 1, at: 1))
    #expect(!FileManager.default.fileExists(atPath: backupURL.path), "最初の書き込みには，退避する前の版が無い")

    _ = store.merge(incoming: incoming("a", t: 2, at: 2))
    let firstBackup = try Data(contentsOf: backupURL)
    #expect(try JSONDecoder().decode(WebSyncStore.SyncDoc.self, from: firstBackup).progress["a"]?.t == 1)

    _ = store.merge(incoming: incoming("a", t: 3, at: 3))
    #expect(try Data(contentsOf: backupURL) == firstBackup, "間隔内の書き込みでは，バックアップを作り直さない")
  }

  @Test func syncStoreRefreshesTheBackupAfterTheInterval() throws {
    let root = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = WebSyncStore(rootURL: root, saveDelay: 0, backupInterval: 0, storageKind: .json)
    let backupURL = root.appendingPathComponent("websync.backup.json")
    _ = store.merge(incoming: incoming("a", t: 1, at: 1))
    _ = store.merge(incoming: incoming("a", t: 2, at: 2))
    _ = store.merge(incoming: incoming("a", t: 3, at: 3))
    let backup = try JSONDecoder().decode(WebSyncStore.SyncDoc.self, from: Data(contentsOf: backupURL))
    #expect(backup.progress["a"]?.t == 2, "間隔が 0 なら，直前の版を毎回退避する")
  }

  @Test func syncStoreDoesNotBackUpACorruptedFile() throws {
    let root = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let backupURL = root.appendingPathComponent("websync.backup.json")
    let store = WebSyncStore(rootURL: root, saveDelay: 0, backupInterval: 0, storageKind: .json)
    _ = store.merge(incoming: incoming("a", t: 1, at: 1))
    _ = store.merge(incoming: incoming("a", t: 2, at: 2))
    let goodBackup = try Data(contentsOf: backupURL)

    try Data("{ broken".utf8).write(to: root.appendingPathComponent("websync.json"))
    _ = store.merge(incoming: incoming("a", t: 3, at: 3))
    #expect(try Data(contentsOf: backupURL) == goodBackup, "壊れた正本で，良いバックアップを潰さない")
  }

  // MARK: - #84 WebSyncStore の保存失敗

  @Test func syncStoreReportsSaveFailureAndRecoversOnRetry() async throws {
    let parent = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: parent) }
    let root = parent.appendingPathComponent("not-yet")
    let store = WebSyncStore(rootURL: root, saveDelay: 0)
    #expect(store.lastSaveError() == nil)

    _ = store.merge(incoming: incoming("a", t: 9, at: 1))
    let reason = try #require(store.lastSaveError(), "保存に失敗したら，理由を保持する")
    #expect(!reason.isEmpty)

    // 保存先が使えるようになったら，再試行で，溜まっていた最新の内容が書かれる
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    store.retrySave()
    let deadline = Date().addingTimeInterval(3)
    while store.lastSaveError() != nil && Date() < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(store.lastSaveError() == nil)
    #expect(WebSyncStore(rootURL: root).snapshot().progress["a"]?.t == 9)
  }
}
