import Foundation
import GRDB
import OSLog

/// 視聴状態（視聴位置・お気に入り・履歴・タグ・評価・スマートアルバム）の置き場（#120）．
///
/// `WebSyncStore` は，中身の持ち方（マージ・上限）だけを受け持ち，ディスクへの読み書きはこの窓口に任せる．
/// どちらも `WebSyncStore` の 1 本のキューの中からだけ呼ばれる（ロックは要らない）．
nonisolated protocol WebSyncStorage: AnyObject {
  /// 起動時に 1 回だけ読む．無ければ空から始める（各端末が自分の分とマージして戻すので，失っても戻る）．
  func load() -> WebSyncStore.SyncDoc
  /// 内容を書く．失敗は投げる（呼び出し側が，次の更新か「再試行」で書き直す）．
  func write(_ doc: WebSyncStore.SyncDoc) throws
  /// 前回のバックアップから `interval` 秒以上たっていれば，今の正本をバックアップとして残す．
  func refreshBackupIfNeeded(interval: TimeInterval)
}

// MARK: - JSON（従来の websync.json）

/// 従来の置き場．`websync.json` を丸ごと書き，`websync.backup.json` に 1 世代を残す．
nonisolated final class JSONWebSyncStorage: WebSyncStorage {
  let fileURL: URL
  let backupURL: URL
  private let rootURL: URL

  init(rootURL: URL) {
    self.rootURL = rootURL
    fileURL = rootURL.appendingPathComponent("websync.json")
    backupURL = rootURL.appendingPathComponent("websync.backup.json")
  }

  func load() -> WebSyncStore.SyncDoc {
    guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else {
      // ファイルなし／空は初回起動の正常系。
      return WebSyncStore.SyncDoc()
    }
    if let decoded = try? JSONDecoder().decode(WebSyncStore.SyncDoc.self, from: data) {
      return decoded
    }
    // 壊れた正本は上書きせずに残す。原因調査ができないと同じ事故を繰り返す。
    let stamp = Int(Date().timeIntervalSince1970)
    let corruptedURL = rootURL.appendingPathComponent("websync.corrupted-\(stamp).json")
    try? data.write(to: corruptedURL, options: .atomic)
    AppLog.sync.error("websync.json が破損していたため \(corruptedURL.lastPathComponent, privacy: .public) へ退避しました")

    if let backup = try? Data(contentsOf: backupURL),
       let decoded = try? JSONDecoder().decode(WebSyncStore.SyncDoc.self, from: backup) {
      AppLog.sync.notice("websync.backup.json から復旧しました")
      return decoded
    }
    return WebSyncStore.SyncDoc()
  }

  func write(_ doc: WebSyncStore.SyncDoc) throws {
    try JSONEncoder().encode(doc).write(to: fileURL, options: .atomic)
  }

  /// 直前の正本を 1 世代だけ退避する．壊れた正本でバックアップを潰さないよう，読めることを確かめてから写す．
  func refreshBackupIfNeeded(interval: TimeInterval) {
    let fileManager = FileManager.default
    if let backupDate = (try? fileManager.attributesOfItem(atPath: backupURL.path))?[.modificationDate] as? Date,
       Date().timeIntervalSince(backupDate) < interval {
      return
    }
    guard let previous = try? Data(contentsOf: fileURL), !previous.isEmpty,
          (try? JSONDecoder().decode(WebSyncStore.SyncDoc.self, from: previous)) != nil else { return }
    do {
      try previous.write(to: backupURL, options: .atomic)
    } catch {
      AppLog.sync.error("websync.backup.json を更新できませんでした: \(error.localizedDescription, privacy: .public)")
    }
  }
}

// MARK: - SQLite（websync.sqlite）

/// 視聴状態を SQLite（GRDB，WAL）に置く（#120）．
///
/// - 項目ごとに 1 行（`section` と `key` の組）．保存は 1 つのトランザクションで，変わった行だけを書く．
///   再生中は数秒おきに視聴位置が変わるが，書くのは変わった数行だけで済む．
/// - 初めて使うとき（`websync.sqlite` が無く `websync.json` がある）は，`websync.json` を `websync.pre-sqlite.json` に
///   複製してから，一時ファイルに移し，中身が一致することを確かめてから本来の名前にする．
///   **`websync.json` は消さず，書き換えもしない**．移せなかったときは，その回は `websync.json` のまま続ける（空で始めない）．
/// - バックアップは `websync.backup.sqlite`（1 世代，`VACUUM INTO`）．壊れていたら `websync.corrupted-〇〇.sqlite` に退避して，
///   バックアップ → `websync.json` の順に戻す．
nonisolated final class SQLiteWebSyncStorage: WebSyncStorage {
  static let databaseFileName = "websync.sqlite"
  static let backupFileName = "websync.backup.sqlite"
  static let preMigrationSnapshotFileName = "websync.pre-sqlite.json"
  static let databaseSchemaVersion = 1

  private static let log = AppLog.sync

  let databaseURL: URL
  let backupURL: URL
  private let rootURL: URL
  private let legacy: JSONWebSyncStorage
  private var queue: DatabaseQueue?
  /// 移せなかったときは，その回だけ従来の `websync.json` に書く。
  private var fallback: JSONWebSyncStorage?
  /// 最後に書いた（読んだ）行。次の保存で，変わった行だけを書くために使う。
  private var storedRows: [RowKey: Data] = [:]

  private struct RowKey: Hashable {
    let section: String
    let key: String
  }

  init(rootURL: URL) {
    self.rootURL = rootURL
    databaseURL = rootURL.appendingPathComponent(Self.databaseFileName)
    backupURL = rootURL.appendingPathComponent(Self.backupFileName)
    legacy = JSONWebSyncStorage(rootURL: rootURL)
  }

  // MARK: 読み込み

  func load() -> WebSyncStore.SyncDoc {
    let fileManager = FileManager.default
    if !fileManager.fileExists(atPath: databaseURL.path) {
      guard fileManager.fileExists(atPath: legacy.fileURL.path) else { return WebSyncStore.SyncDoc() }
      return migrateFromJSON()
    }
    do {
      let doc = try read(from: try openQueue())
      return doc
    } catch {
      Self.log.error("websync.sqlite を読み込めませんでした: \(error.localizedDescription, privacy: .public)")
      return recover()
    }
  }

  private func read(from queue: DatabaseQueue) throws -> WebSyncStore.SyncDoc {
    let rows = try queue.read { db -> [RowKey: Data] in
      guard try db.tableExists("entries") else { return [:] }
      var rows: [RowKey: Data] = [:]
      for row in try Row.fetchAll(db, sql: "SELECT section, key, json FROM entries") {
        rows[RowKey(section: row["section"], key: row["key"])] = row["json"]
      }
      return rows
    }
    let doc = try Self.makeDoc(from: rows)
    storedRows = rows
    return doc
  }

  // MARK: 書き込み

  func write(_ doc: WebSyncStore.SyncDoc) throws {
    if let fallback {
      try fallback.write(doc)
      return
    }
    let rows = try Self.makeRows(from: doc)
    let queue = try openQueue()
    let previous = storedRows
    try queue.write { db in
      try Self.createSchemaIfNeeded(db)
      let removed = previous.keys.filter { rows[$0] == nil }
      if !removed.isEmpty {
        let delete = try db.makeStatement(sql: "DELETE FROM entries WHERE section = ? AND key = ?")
        for key in removed { try delete.execute(arguments: [key.section, key.key]) }
      }
      let upsert = try db.makeStatement(sql: """
        INSERT INTO entries (section, key, json) VALUES (?, ?, ?)
        ON CONFLICT(section, key) DO UPDATE SET json = excluded.json
        """)
      for (key, json) in rows where previous[key] != json {
        try upsert.execute(arguments: [key.section, key.key, json])
      }
    }
    storedRows = rows
  }

  // MARK: バックアップ

  func refreshBackupIfNeeded(interval: TimeInterval) {
    if let fallback {
      fallback.refreshBackupIfNeeded(interval: interval)
      return
    }
    let fileManager = FileManager.default
    guard fileManager.fileExists(atPath: databaseURL.path) else { return }
    if let backupDate = (try? fileManager.attributesOfItem(atPath: backupURL.path))?[.modificationDate] as? Date,
       Date().timeIntervalSince(backupDate) < interval {
      return
    }
    let temporaryURL = backupURL.appendingPathExtension("writing")
    Self.removeDatabaseFiles(at: temporaryURL)
    do {
      let queue = try openQueue()
      try queue.writeWithoutTransaction { db in
        try db.execute(sql: "VACUUM INTO ?", arguments: [temporaryURL.path])
      }
      // 書けたものが読めることを確かめてから入れ替える（壊れたものでバックアップを潰さない）。
      guard Self.readOnly(at: temporaryURL) != nil else {
        Self.removeDatabaseFiles(at: temporaryURL)
        return
      }
      try? fileManager.removeItem(at: backupURL)
      try fileManager.moveItem(at: temporaryURL, to: backupURL)
    } catch {
      Self.removeDatabaseFiles(at: temporaryURL)
      Self.log.error("websync.backup.sqlite を更新できませんでした: \(error.localizedDescription, privacy: .public)")
    }
  }

  // MARK: 移行

  private func migrateFromJSON() -> WebSyncStore.SyncDoc {
    let source = legacy.load()
    let temporaryURL = databaseURL.appendingPathExtension("migrating")
    Self.removeDatabaseFiles(at: temporaryURL)
    do {
      let snapshotURL = rootURL.appendingPathComponent(Self.preMigrationSnapshotFileName)
      if !FileManager.default.fileExists(atPath: snapshotURL.path) {
        try FileManager.default.copyItem(at: legacy.fileURL, to: snapshotURL)
      }
      let rows = try Self.makeRows(from: source)
      let temporary = try DatabaseQueue(path: temporaryURL.path)
      try temporary.write { db in
        try Self.createSchemaIfNeeded(db)
        let insert = try db.makeStatement(sql: "INSERT INTO entries (section, key, json) VALUES (?, ?, ?)")
        for (key, json) in rows { try insert.execute(arguments: [key.section, key.key, json]) }
      }
      try temporary.close()
      // 書いたものを読み戻し，元と同じ中身になることを確かめる。
      guard let written = Self.readOnly(at: temporaryURL),
            try Self.makeRows(from: written) == rows else {
        throw MigrationError.mismatch
      }
      try FileManager.default.moveItem(at: temporaryURL, to: databaseURL)
      storedRows = rows
      Self.log.notice("websync.json から websync.sqlite へ移しました（\(rows.count) 行）")
      return source
    } catch {
      Self.removeDatabaseFiles(at: temporaryURL)
      Self.log.error("websync.json から websync.sqlite へ移せませんでした．この回は websync.json のまま続けます: \(error.localizedDescription, privacy: .public)")
      fallback = legacy
      return source
    }
  }

  private enum MigrationError: Error { case mismatch }

  // MARK: 壊れていたとき

  /// 壊れた `websync.sqlite` を退避し，バックアップ → `websync.json` の順に戻す。どれも無ければ空から始める。
  private func recover() -> WebSyncStore.SyncDoc {
    try? queue?.close()
    queue = nil
    let fileManager = FileManager.default
    let corruptedURL = rootURL.appendingPathComponent("websync.corrupted-\(Int(Date().timeIntervalSince1970)).sqlite")
    try? fileManager.moveItem(at: databaseURL, to: corruptedURL)
    for suffix in ["-wal", "-shm"] where fileManager.fileExists(atPath: databaseURL.path + suffix) {
      try? fileManager.moveItem(atPath: databaseURL.path + suffix, toPath: corruptedURL.path + suffix)
    }
    Self.log.error("websync.sqlite が壊れていたため \(corruptedURL.lastPathComponent, privacy: .public) へ退避しました")

    let restored: WebSyncStore.SyncDoc
    if let fromBackup = Self.readOnly(at: backupURL) {
      restored = fromBackup
      Self.log.notice("websync.backup.sqlite から復旧しました")
    } else if fileManager.fileExists(atPath: legacy.fileURL.path) {
      restored = legacy.load()
      Self.log.notice("websync.json（移す前の内容）から復旧しました")
    } else {
      restored = WebSyncStore.SyncDoc()
    }
    storedRows = [:]
    try? write(restored)
    return restored
  }

  // MARK: 行への変換

  private static let metaSection = "meta"
  private static let historyKey = "history"

  private static func makeRows(from doc: WebSyncStore.SyncDoc) throws -> [RowKey: Data] {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    var rows: [RowKey: Data] = [:]
    func put<T: Encodable>(_ section: String, _ entries: [String: T]) throws {
      for (key, value) in entries { rows[RowKey(section: section, key: key)] = try encoder.encode(value) }
    }
    try put("progress", doc.progress)
    try put("favorites", doc.favorites)
    try put("historyRemoved", doc.historyRemoved)
    try put("shortsFavs", doc.shortsFavs)
    try put("tags", doc.tags)
    try put("ratings", doc.ratings)
    try put("smartAlbums", doc.smartAlbums)
    // 履歴は並びに意味があるので，1 行にまとめる（上限 200 件）。
    rows[RowKey(section: metaSection, key: historyKey)] = try encoder.encode(doc.history)
    rows[RowKey(section: metaSection, key: "schemaVersion")] = try encoder.encode(doc.schemaVersion)
    rows[RowKey(section: metaSection, key: "updatedAt")] = try encoder.encode(doc.updatedAt)
    rows[RowKey(section: metaSection, key: "databaseSchemaVersion")] = try encoder.encode(databaseSchemaVersion)
    return rows
  }

  private static func makeDoc(from rows: [RowKey: Data]) throws -> WebSyncStore.SyncDoc {
    let decoder = JSONDecoder()
    var doc = WebSyncStore.SyncDoc()
    func section<T: Decodable>(_ name: String, as type: T.Type) throws -> [String: T] {
      var result: [String: T] = [:]
      for (key, json) in rows where key.section == name { result[key.key] = try decoder.decode(T.self, from: json) }
      return result
    }
    doc.progress = try section("progress", as: WebSyncStore.ProgressEntry.self)
    doc.favorites = try section("favorites", as: WebSyncStore.MarkEntry.self)
    doc.historyRemoved = try section("historyRemoved", as: Double.self)
    doc.shortsFavs = try section("shortsFavs", as: WebSyncStore.ShortMarkEntry.self)
    doc.tags = try section("tags", as: WebSyncStore.TagEntry.self)
    doc.ratings = try section("ratings", as: WebSyncStore.RatingEntry.self)
    doc.smartAlbums = try section("smartAlbums", as: SmartAlbumRule.self)
    if let history = rows[RowKey(section: metaSection, key: historyKey)] {
      doc.history = try decoder.decode([WebSyncStore.HistoryEntry].self, from: history)
    }
    if let version = rows[RowKey(section: metaSection, key: "schemaVersion")] {
      doc.schemaVersion = try decoder.decode(Int.self, from: version)
    }
    if let updatedAt = rows[RowKey(section: metaSection, key: "updatedAt")] {
      doc.updatedAt = try decoder.decode(Double.self, from: updatedAt)
    }
    return doc
  }

  // MARK: 接続

  private func openQueue() throws -> DatabaseQueue {
    if let queue { return queue }
    var configuration = Configuration()
    configuration.prepareDatabase { db in
      try db.execute(sql: "PRAGMA journal_mode = WAL")
      try db.execute(sql: "PRAGMA synchronous = NORMAL")
    }
    let opened = try DatabaseQueue(path: databaseURL.path, configuration: configuration)
    queue = opened
    return opened
  }

  private static func createSchemaIfNeeded(_ db: Database) throws {
    try db.execute(sql: """
      CREATE TABLE IF NOT EXISTS entries (
        section TEXT NOT NULL,
        key TEXT NOT NULL,
        json BLOB NOT NULL,
        PRIMARY KEY (section, key)
      )
      """)
  }

  /// 読み取り専用で開いて中身を読む。読めなければ nil。
  static func readOnly(at url: URL) -> WebSyncStore.SyncDoc? {
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    var configuration = Configuration()
    configuration.readonly = true
    do {
      let queue = try DatabaseQueue(path: url.path, configuration: configuration)
      defer { try? queue.close() }
      let rows = try queue.read { db -> [RowKey: Data] in
        guard try db.tableExists("entries") else { return [:] }
        var rows: [RowKey: Data] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT section, key, json FROM entries") {
          rows[RowKey(section: row["section"], key: row["key"])] = row["json"]
        }
        return rows
      }
      return try makeDoc(from: rows)
    } catch {
      return nil
    }
  }

  private static func removeDatabaseFiles(at url: URL) {
    for suffix in ["", "-wal", "-shm", "-journal"] {
      try? FileManager.default.removeItem(atPath: url.path + suffix)
    }
  }
}
