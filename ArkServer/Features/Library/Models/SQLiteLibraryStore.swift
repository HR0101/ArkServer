import Foundation
import GRDB
import OSLog

/// ライブラリを SQLite（GRDB，WAL モード）に保存する窓口（#120 の段階 2）．
///
/// **まだ既定ではありません．** 既定は `JSONLibraryStore`（`library.json`）のままで，設定 `libraryStore=sqlite` のときだけ使います．
///
/// 初めて使うとき（`library.sqlite` が無く `library.json` がある）は，`library.json` を読んで SQLite へ**複製**します（段階 3）:
/// 一時ファイルに書き，件数・ID・並びが元と一致することを確かめてから，本来の名前に変える．一致しなければ，一時ファイルを捨てて失敗にする．
/// **`library.json` は消さず，書き換えもしません**（いつでも `libraryStore` を json に戻せる）．
/// 移行後は，保存は SQLite にだけ行くので，`library.json` は移行時点の内容のまま古くなります．
/// バックアップの世代管理（`library.backup*.json`）は，SQLite 版にはまだありません．
///
/// 保存の形:
/// - 行ごとに，`VideoItem` / `Album` を JSON（`library.json` と同じ符号化）の 1 列として持つ．取り出す項目（名前など）は別の列にも置く．
/// - 保存は 1 つのトランザクション．変わった行だけを書き換え，無くなった行を消す（差分更新）．途中で失敗したら，全体が元に戻る．
nonisolated final class SQLiteLibraryStore: LibraryStore, @unchecked Sendable {
  static let databaseFileName = "library.sqlite"
  /// スキーマ（テーブル構成）の世代．`DataContainer.schemaVersion`（データ形式の世代）とは別．
  static let databaseSchemaVersion = 1

  private static let log = Logger(subsystem: "hr.AllServerForMac", category: "SQLiteLibraryStore")

  private let databaseURL: URL
  private let legacyStore: JSONLibraryStore
  private let lock = NSLock()
  private var openedQueue: DatabaseQueue?

  /// - Parameters:
  ///   - databaseURL: SQLite ファイル（`library.sqlite`）．
  ///   - legacyJSONURL: 従来の `library.json`．`library.sqlite` が無いときだけ，読んで移行する．
  init(databaseURL: URL, legacyJSONURL: URL) {
    self.databaseURL = databaseURL
    self.legacyStore = JSONLibraryStore(
      dataFileURL: legacyJSONURL,
      appRootURL: databaseURL.deletingLastPathComponent()
    )
  }

  private var legacyJSONURL: URL { legacyStore.dataFileURL }

  // MARK: - LibraryStore

  func load() -> LibraryLoadResult {
    let fileManager = FileManager.default
    let databaseExists = fileManager.fileExists(atPath: databaseURL.path)

    if !databaseExists {
      guard fileManager.fileExists(atPath: legacyJSONURL.path) else { return .empty }
      return migrateFromLegacyJSON()
    }

    do {
      let queue = try openQueue()
      let result: (DataContainer, Int)? = try queue.read { db in
        guard try Self.isInitialized(db) else { return nil }
        return try Self.readContainer(db)
      }
      guard let (container, storedVersion) = result else { return .empty }

      if let schemaVersion = container.schemaVersion, schemaVersion > LibraryViewModel.librarySchemaVersion {
        return .loadedReadOnly(LibraryViewModel.prepareLoadedContainer(container), schemaVersion: schemaVersion)
      }
      if storedVersion > Self.databaseSchemaVersion {
        return .failed(LibraryLoadFailure(
          kind: .newerSchemaUnreadable,
          filePath: databaseURL.path,
          reason: "SQLite ライブラリのテーブル構成は v\(storedVersion) で，このアプリが対応する v\(Self.databaseSchemaVersion) より新しいため，内容を読めません．"
        ))
      }
      return .loaded(LibraryViewModel.prepareLoadedContainer(container))
    } catch {
      Self.log.error("library.sqlite を読み込めませんでした: \(error.localizedDescription, privacy: .public)")
      return .failed(LibraryLoadFailure(
        kind: Self.isCorruption(error) ? .corrupted : .unreadable,
        filePath: databaseURL.path,
        reason: LibraryViewModel.describe(error)
      ))
    }
  }

  func save(_ container: DataContainer) -> LibrarySaveFailure? {
    do {
      let queue = try openQueue()
      try queue.write { db in
        try Self.createSchemaIfNeeded(db)
        try Self.writeContainer(container, in: db)
      }
      return nil
    } catch {
      Self.log.error("library.sqlite に保存できませんでした: \(error.localizedDescription, privacy: .public)")
      return LibrarySaveFailure(filePath: databaseURL.path, reason: LibraryViewModel.describe(error))
    }
  }

  // MARK: - library.json からの移行

  /// `library.json` を読み，SQLite へ複製する．成功したら，複製した内容をそのまま読み込み結果にする．
  /// 失敗したら，`library.sqlite` を作らず，`library.json` にも触れない．
  private func migrateFromLegacyJSON() -> LibraryLoadResult {
    let legacyResult = legacyStore.load()
    let source: DataContainer
    switch legacyResult {
    case .empty:
      return .empty
    case .failed:
      // 読めない・壊れている library.json は，空の SQLite に置き換えない．理由はそのまま画面に出す．
      return legacyResult
    case .loadedReadOnly(_, let schemaVersion):
      return .failed(LibraryLoadFailure(
        kind: .newerSchemaUnreadable,
        filePath: legacyJSONURL.path,
        reason: "library.json は，このアプリより新しい形式（v\(schemaVersion)）です．SQLite へは移行しません．"
      ))
    case .loaded(let container), .recovered(let container):
      source = container
    }

    let temporaryURL = databaseURL.appendingPathExtension("migrating")
    Self.removeDatabaseFiles(at: temporaryURL)
    do {
      try Self.writeMigrationFile(source, to: temporaryURL)
      try Self.verifyMigrationFile(at: temporaryURL, matches: source)
      // 検証に通ってから，本来の名前にする（途中の失敗で，半端な library.sqlite を残さない）．
      try FileManager.default.moveItem(at: temporaryURL, to: databaseURL)
      Self.log.notice("library.json から library.sqlite へ移行しました（動画 \(source.videos.count) 件，アルバム \(source.albums.count) 件）")
    } catch {
      Self.removeDatabaseFiles(at: temporaryURL)
      Self.log.error("library.json から library.sqlite への移行に失敗しました: \(error.localizedDescription, privacy: .public)")
      return .failed(LibraryLoadFailure(
        kind: .unreadable,
        filePath: databaseURL.path,
        reason: "library.json から SQLite への移行に失敗しました（\(LibraryViewModel.describe(error))）．library.json は変更していません．設定 libraryStore を json に戻せます．"
      ))
    }
    // 移行したものを，そのまま使う（読み直さない）．
    return legacyResult
  }

  /// 一時ファイルへ書く．ジャーナルは既定（WAL にしない）にして，1 ファイルで完結させる．
  private static func writeMigrationFile(_ container: DataContainer, to url: URL) throws {
    let queue = try DatabaseQueue(path: url.path)
    try queue.write { db in
      try createSchemaIfNeeded(db)
      try writeContainer(container, in: db)
    }
    try queue.close()
  }

  /// 書いた内容が，元と一致することを確かめる（件数，ID の並び，アルバムの中身）．
  private static func verifyMigrationFile(at url: URL, matches source: DataContainer) throws {
    let queue = try DatabaseQueue(path: url.path)
    let (written, _) = try queue.read { try readContainer($0) }
    try queue.close()

    guard written.videos.map(\.id) == source.videos.map(\.id) else {
      throw MigrationError.mismatch("動画の件数または並びが一致しません（元 \(source.videos.count) 件，移行後 \(written.videos.count) 件）")
    }
    guard written.albums.map(\.id) == source.albums.map(\.id),
          written.albums.map(\.videoIDs) == source.albums.map(\.videoIDs) else {
      throw MigrationError.mismatch("アルバムの件数または中身が一致しません")
    }
    guard (written.duplicateCheckStates ?? [:]) == (source.duplicateCheckStates ?? [:]) else {
      throw MigrationError.mismatch("重複チェックの状態が一致しません")
    }
    guard written.schemaVersion == source.schemaVersion else {
      throw MigrationError.mismatch("データ形式の世代が一致しません")
    }
  }

  private enum MigrationError: LocalizedError {
    case mismatch(String)
    var errorDescription: String? {
      switch self {
      case .mismatch(let detail): return detail
      }
    }
  }

  /// データベース本体と，付随するファイル（`-wal`，`-shm`）を消す．
  private static func removeDatabaseFiles(at url: URL) {
    for suffix in ["", "-wal", "-shm", "-journal"] {
      try? FileManager.default.removeItem(atPath: url.path + suffix)
    }
  }

  // MARK: - 接続

  private func openQueue() throws -> DatabaseQueue {
    lock.lock(); defer { lock.unlock() }
    if let openedQueue { return openedQueue }

    var configuration = Configuration()
    configuration.prepareDatabase { db in
      // 書き込み中に電源が落ちても壊れにくく，読み込みが書き込みを待たない．
      try db.execute(sql: "PRAGMA journal_mode = WAL")
      try db.execute(sql: "PRAGMA synchronous = NORMAL")
    }
    let queue = try DatabaseQueue(path: databaseURL.path, configuration: configuration)
    openedQueue = queue
    return queue
  }

  // MARK: - スキーマ

  private static func isInitialized(_ db: Database) throws -> Bool {
    try db.tableExists("meta")
  }

  private static func createSchemaIfNeeded(_ db: Database) throws {
    try db.execute(sql: """
      CREATE TABLE IF NOT EXISTS meta (
        key TEXT PRIMARY KEY NOT NULL,
        value TEXT NOT NULL
      );
      CREATE TABLE IF NOT EXISTS videos (
        id TEXT PRIMARY KEY NOT NULL,
        position INTEGER NOT NULL,
        name TEXT NOT NULL,
        json BLOB NOT NULL
      );
      CREATE TABLE IF NOT EXISTS albums (
        id TEXT PRIMARY KEY NOT NULL,
        position INTEGER NOT NULL,
        name TEXT NOT NULL,
        json BLOB NOT NULL
      );
      CREATE TABLE IF NOT EXISTS duplicate_check_states (
        album_id TEXT PRIMARY KEY NOT NULL,
        json BLOB NOT NULL
      );
      CREATE INDEX IF NOT EXISTS videos_position ON videos(position);
      CREATE INDEX IF NOT EXISTS albums_position ON albums(position);
      """)
  }

  // MARK: - 読み込み

  private static func readContainer(_ db: Database) throws -> (DataContainer, Int) {
    let decoder = JSONDecoder()
    let meta = try Dictionary(
      uniqueKeysWithValues: Row.fetchAll(db, sql: "SELECT key, value FROM meta").map { ($0["key"] as String, $0["value"] as String) }
    )

    let videos = try Row.fetchAll(db, sql: "SELECT json FROM videos ORDER BY position")
      .map { try decoder.decode(VideoItem.self, from: $0["json"] as Data) }
    let albums = try Row.fetchAll(db, sql: "SELECT json FROM albums ORDER BY position")
      .map { try decoder.decode(Album.self, from: $0["json"] as Data) }

    var states: [UUID: DuplicateCheckState] = [:]
    for row in try Row.fetchAll(db, sql: "SELECT album_id, json FROM duplicate_check_states") {
      guard let id = UUID(uuidString: row["album_id"] as String) else { continue }
      states[id] = try decoder.decode(DuplicateCheckState.self, from: row["json"] as Data)
    }

    let container = DataContainer(
      videos: videos,
      albums: albums,
      duplicateCheckStates: states.isEmpty ? nil : states,
      schemaVersion: meta["dataSchemaVersion"].flatMap(Int.init)
    )
    return (container, meta["databaseSchemaVersion"].flatMap(Int.init) ?? 0)
  }

  // MARK: - 書き込み（差分更新）

  private static func writeContainer(_ container: DataContainer, in db: Database) throws {
    let encoder = JSONEncoder()

    try syncRows(
      table: "videos",
      rows: try container.videos.enumerated().map { index, item in
        (id: item.id.uuidString, position: index, name: item.originalFilename, json: try encoder.encode(item))
      },
      in: db
    )
    try syncRows(
      table: "albums",
      rows: try container.albums.enumerated().map { index, album in
        (id: album.id.uuidString, position: index, name: album.name, json: try encoder.encode(album))
      },
      in: db
    )

    // 重複チェックの状態は，件数が少ないので，全部を入れ替える．
    try db.execute(sql: "DELETE FROM duplicate_check_states")
    for (albumID, state) in container.duplicateCheckStates ?? [:] {
      try db.execute(
        sql: "INSERT INTO duplicate_check_states (album_id, json) VALUES (?, ?)",
        arguments: [albumID.uuidString, try encoder.encode(state)]
      )
    }

    try setMeta("databaseSchemaVersion", String(databaseSchemaVersion), in: db)
    if let version = container.schemaVersion {
      try setMeta("dataSchemaVersion", String(version), in: db)
    } else {
      try db.execute(sql: "DELETE FROM meta WHERE key = 'dataSchemaVersion'")
    }
  }

  /// 変わった行だけを書き，無くなった行を消す．
  ///
  /// 既存の行を 1 回で読み出し，Swift 側で比べて，変わった行だけに書き込み文を実行する
  /// （行ごとに SQL を実行すると，件数が多いライブラリで遅いため）．
  private static func syncRows(
    table: String,
    rows: [(id: String, position: Int, name: String, json: Data)],
    in db: Database
  ) throws {
    struct StoredRow: Equatable {
      let position: Int
      let name: String
      let json: Data
    }

    var existing: [String: StoredRow] = [:]
    existing.reserveCapacity(rows.count)
    let cursor = try Row.fetchCursor(db, sql: "SELECT id, position, name, json FROM \(table)")
    while let row = try cursor.next() {
      existing[row[0] as String] = StoredRow(position: row[1], name: row[2], json: row[3])
    }

    let keptIDs = Set(rows.map(\.id))
    let removedIDs = existing.keys.filter { !keptIDs.contains($0) }
    if !removedIDs.isEmpty {
      let delete = try db.makeStatement(sql: "DELETE FROM \(table) WHERE id = ?")
      for id in removedIDs { try delete.execute(arguments: [id]) }
    }

    // 内容・順序・名前のどれかが変わった行（と，新しい行）だけを書く．
    let upsert = try db.makeStatement(sql: """
      INSERT INTO \(table) (id, position, name, json) VALUES (?, ?, ?, ?)
      ON CONFLICT(id) DO UPDATE SET position = excluded.position, name = excluded.name, json = excluded.json
      """)
    for row in rows where existing[row.id] != StoredRow(position: row.position, name: row.name, json: row.json) {
      try upsert.execute(arguments: [row.id, row.position, row.name, row.json])
    }
  }

  private static func setMeta(_ key: String, _ value: String, in db: Database) throws {
    try db.execute(
      sql: "INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
      arguments: [key, value]
    )
  }

  /// SQLite が「壊れている」と返したエラーか．
  private static func isCorruption(_ error: Error) -> Bool {
    guard let databaseError = error as? DatabaseError else { return error is DecodingError }
    return databaseError.resultCode == .SQLITE_CORRUPT || databaseError.resultCode == .SQLITE_NOTADB
  }
}
