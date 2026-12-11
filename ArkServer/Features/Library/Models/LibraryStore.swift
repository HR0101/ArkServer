import Foundation

/// ライブラリ（動画・アルバム）の読み込みと保存の窓口（#120 の段階 1）．
///
/// `LibraryViewModel` は，保存先がファイルかデータベースかを知らずに，この窓口だけを使います．
/// 今は `JSONLibraryStore`（`library.json`）だけです．将来，別の保存方式（SQLite など）を足すときは，
/// この窓口を実装するだけで，ViewModel を変えずに差し替えられます．テストでは，ディスクに触れない実装に差し替えられます．
///
/// 実装が守ること:
/// - `load()` は，空のライブラリから始めてよいときだけ `.empty` を返す．読めない・壊れているときは `.failed` を返し，何も書き込まない．
/// - `save(_:)` は，失敗を握りつぶさず，理由を返す（成功なら nil）．
/// - どちらも，呼び出し側のスレッドで同期的に実行する（呼び出し側が，メインスレッドを避けて呼ぶ）．
nonisolated protocol LibraryStore: Sendable {
  func load() -> LibraryLoadResult
  func save(_ container: DataContainer) -> LibrarySaveFailure?
}

/// どの保存方式を使うか（#120）．既定は JSON．
///
/// 設定 `libraryStore` を `sqlite` にするか，起動引数 `-libraryStore sqlite` を付けたときだけ SQLite 版になる．
/// 書き間違いや未設定は JSON のまま（意図せず別の形式で始まらないように）．
/// 段階 2 では，`library.json` から `library.sqlite` への移行は無い．
nonisolated enum LibraryStoreKind: String, Sendable {
  case json
  case sqlite

  static let defaultsKey = "libraryStore"

  static func resolve(defaults: UserDefaults = .standard) -> LibraryStoreKind {
    defaults.string(forKey: defaultsKey) == LibraryStoreKind.sqlite.rawValue ? .sqlite : .json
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
}
