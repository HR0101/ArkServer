import Foundation

/// ライブラリの保存先（親フォルダ）を，利用者が選べるようにするための設定と検証（#174）．
///
/// 選んだ親フォルダの下に `MacVideoServerData` を作って使います．選んだ場所は `UserDefaults` に保存し，
/// アプリを次に起動したときから使います．**既存のライブラリを動かしたり消したりはしません**
/// （元の場所のデータはそのまま残ります）．
enum LibraryStorageLocation {
  /// 選んだ親フォルダのパスを入れる `UserDefaults` のキー．
  static let userDefaultsKey = "library.storageParentPath"
  /// 親フォルダの下に作る，ライブラリ用フォルダの名前．
  static let libraryFolderName = "MacVideoServerData"
  /// 既存のライブラリがあるかを見分けるためのファイル名．
  static let libraryFileName = "library.json"

  /// 親フォルダとして使えない理由．
  enum ValidationFailure: Equatable {
    case notFound
    case notDirectory
    case notWritable
    /// 親ではなく，`MacVideoServerData` そのものを選んでしまった．
    case isLibraryFolderItself

    var message: String {
      switch self {
      case .notFound:
        return "選んだフォルダが見つかりません．外付けディスクの場合は，接続されているか確認してください．"
      case .notDirectory:
        return "選んだ場所はフォルダではありません．"
      case .notWritable:
        return "選んだフォルダに書き込めません．フォルダの権限と，ディスクの空きを確認してください．"
      case .isLibraryFolderItself:
        return "「\(LibraryStorageLocation.libraryFolderName)」そのものではなく，その「親」のフォルダを選んでください"
          + "（選んだフォルダの下に「\(LibraryStorageLocation.libraryFolderName)」を作ります）．"
      }
    }
  }

  /// 利用者が選んだ親フォルダ．未設定なら nil．
  static func customParent(defaults: UserDefaults = .standard) -> URL? {
    guard let path = defaults.string(forKey: userDefaultsKey), !path.isEmpty else { return nil }
    return URL(fileURLWithPath: path, isDirectory: true)
  }

  /// 親フォルダを保存する．nil なら選択を取り消して，標準の保存先に戻す．
  static func setCustomParent(_ url: URL?, defaults: UserDefaults = .standard) {
    if let url {
      defaults.set(url.path, forKey: userDefaultsKey)
    } else {
      defaults.removeObject(forKey: userDefaultsKey)
    }
  }

  /// 親フォルダとして使えるかを調べる．使えるなら nil．
  static func validate(parent: URL, fileManager: FileManager = .default) -> ValidationFailure? {
    if parent.lastPathComponent == libraryFolderName { return .isLibraryFolderItself }
    var isDirectory: ObjCBool = false
    guard fileManager.fileExists(atPath: parent.path, isDirectory: &isDirectory) else { return .notFound }
    guard isDirectory.boolValue else { return .notDirectory }
    guard fileManager.isWritableFile(atPath: parent.path) else { return .notWritable }
    return nil
  }

  /// 実際に使う「ムービーフォルダ」の置き場を決める．優先順位は，
  /// 1. テスト用の環境変数 `ARKSERVER_DATA_PARENT`（実際のライブラリに触れないため，常に最優先），
  /// 2. 利用者が選んだ親フォルダ，
  /// 3. 標準の `~/Movies`．
  static func resolveMoviesDirectory(
    testOverride: URL?,
    customParent: URL?,
    systemDefault: URL?
  ) -> URL? {
    testOverride ?? customParent ?? systemDefault
  }

  /// 親フォルダの下に，すでにライブラリ（`library.sqlite` か `library.json`）があるか．
  /// 選んだ場所に既存のライブラリがあれば，それを開く（空のライブラリで始まらない）ことを利用者に伝えるために使う．
  static func hasExistingLibrary(in parent: URL, fileManager: FileManager = .default) -> Bool {
    let folder = parent.appendingPathComponent(libraryFolderName, isDirectory: true)
    return [SQLiteLibraryStore.databaseFileName, libraryFileName].contains {
      fileManager.fileExists(atPath: folder.appendingPathComponent($0).path)
    }
  }
}
