import Foundation
import GRDB
import OSLog

/// ライブラリを SQLite（GRDB，WAL モード）に保存する窓口（#120 の段階 2）．
///
/// **まだ既定ではありません．** 既定は `JSONLibraryStore`（`library.json`）のままで，設定 `libraryStore=sqlite` のときだけ使います．
/// この段階では，`library.json` からの移行と，バックアップの世代管理は含みません（段階 3）．
/// そのため，`library.json` があるのに `library.sqlite` が無いときは，空のライブラリで始めずに読み込みを失敗にして，何も書き込みません．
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
  private let legacyJSONURL: URL
  private let lock = NSLock()
  private var openedQueue: DatabaseQueue?

  /// - Parameters:
  ///   - databaseURL: SQLite ファイル（`library.sqlite`）．
  ///   - legacyJSONURL: 従来の `library.json`．移行前に，空で始めてしまわないための確認にだけ使う（中身は読まない）．
  init(databaseURL: URL, legacyJSONURL: URL) {
    self.databaseURL = databaseURL
    self.legacyJSONURL = legacyJSONURL
  }

  // MARK: - LibraryStore

  func load() -> LibraryLoadResult {
    let fileManager = FileManager.default
    let databaseExists = fileManager.fileExists(atPath: databaseURL.path)

    if !databaseExists {
      if fileManager.fileExists(atPath: legacyJSONURL.path) {
        return .failed(LibraryLoadFailure(
          kind: .unreadable,
          filePath: databaseURL.path,
          reason: "SQLite 版のライブラリがまだありません．library.json からの移行は，この版では未対応です．設定 libraryStore を json に戻してください．library.json は変更していません．"
        ))
      }
      return .empty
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
