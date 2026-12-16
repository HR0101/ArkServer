import Foundation

/// ライブラリ（動画・アルバム）の読み込みと保存の窓口（#120 の段階 1）．
///
/// `LibraryViewModel` は，保存先がファイルかデータベースかを知らずに，この窓口だけを使います．
/// 既定は `SQLiteLibraryStore`（`library.sqlite`），設定で戻すと `JSONLibraryStore`（`library.json`）です．
/// テストでは，ディスクに触れない実装に差し替えられます．
///
/// 実装が守ること:
/// - `load()` は，空のライブラリから始めてよいときだけ `.empty` を返す．読めない・壊れているときは `.failed` を返し，何も書き込まない．
/// - `save(_:)` は，失敗を握りつぶさず，理由を返す（成功なら nil）．
/// - `preserveBeforeRestore(stamp:)` は，バックアップから戻す前に，今の内容を別名で残す（戻したあとでも元に戻せるように）．
/// - どれも，呼び出し側のスレッドで同期的に実行する（呼び出し側が，メインスレッドを避けて呼ぶ）．
nonisolated protocol LibraryStore: Sendable {
  func load() -> LibraryLoadResult
  func save(_ container: DataContainer) -> LibrarySaveFailure?
  /// 今の内容を `library.pre-restore-<stamp>.<拡張子>` として残し，その場所を返す（今の内容が無ければ nil）．
  func preserveBeforeRestore(stamp: String) throws -> URL?
}

extension LibraryStore {
  /// ディスクに何も持たない実装（テスト用）では，残すものが無い．
  func preserveBeforeRestore(stamp: String) throws -> URL? { nil }
}

/// どの保存方式を使うか（#120）．既定は SQLite．
///
/// 設定 `libraryStore` を `json` にしたとき（または起動引数 `-libraryStore json`）だけ，従来の `library.json` を使う．
/// 未設定はすべて SQLite．初めて SQLite で起動したときは，`library.json` を確かめながら `library.sqlite` へ移す
/// （`library.json` は消さず，`library.pre-sqlite.json` にも複製を残す）．
nonisolated enum LibraryStoreKind: String, Sendable {
  case json
  case sqlite

  static let defaultsKey = "libraryStore"

  static func resolve(defaults: UserDefaults = .standard) -> LibraryStoreKind {
    defaults.string(forKey: defaultsKey) == LibraryStoreKind.json.rawValue ? .json : .sqlite
  }

  func makeStore(dataFileURL: URL, appRootURL: URL) -> any LibraryStore {
    switch self {
    case .json:
      return JSONLibraryStore(dataFileURL: dataFileURL, appRootURL: appRootURL)
    case .sqlite:
      return SQLiteLibraryStore(
        databaseURL: appRootURL.appendingPathComponent(SQLiteLibraryStore.databaseFileName),
        legacyJSONURL: dataFileURL
      )
    }
  }
}

/// 今の保存方式．`library.json` へ読み書きする（バックアップの世代管理や，破損時の退避も，ここに含まれる）．
nonisolated struct JSONLibraryStore: LibraryStore {
  let dataFileURL: URL
  let appRootURL: URL

  func load() -> LibraryLoadResult {
    LibraryViewModel.loadLibrary(dataFileURL: dataFileURL, appRootURL: appRootURL)
  }

  func save(_ container: DataContainer) -> LibrarySaveFailure? {
    LibraryViewModel.writeContainer(container, to: dataFileURL)
  }

  func preserveBeforeRestore(stamp: String) throws -> URL? {
    guard FileManager.default.fileExists(atPath: dataFileURL.path) else { return nil }
    let url = appRootURL.appendingPathComponent("\(LibraryBackupRestoreService.preRestorePrefix)\(stamp).json")
    try FileManager.default.copyItem(at: dataFileURL, to: url)
    return url
  }
}
