import Foundation

nonisolated struct DataContainer: Codable, Sendable {
    var videos: [VideoItem]
    var albums: [Album]
    var duplicateCheckStates: [UUID: DuplicateCheckState]?
    /// ライブラリJSONのスキーマ世代。古いビルドはこのキーを知らないまま読み書きして
    /// 新フィールドを黙って落とすため、少なくとも「自分より新しい形式か」を
    /// 新しいビルド側で検知できるようにしておく（nil は旧ビルドが書いたデータ）。
    var schemaVersion: Int? = nil
}

nonisolated enum LibraryLoadResult: Sendable {
  case loaded(DataContainer)
  /// このビルドより新しい形式で保存されたライブラリ．読めるが，旧形式で上書きしないよう保存は行わない．
  case loadedReadOnly(DataContainer, schemaVersion: Int)
  case recovered(DataContainer)
  /// `library.json` が存在しない（初回起動）．この場合だけ空のライブラリから始めてよい．
  case empty
  /// 読めない，または壊れていて復元もできない．空で初期化して上書きしてはならない．
  case failed(LibraryLoadFailure)
}

/// ライブラリの読み込みに失敗した理由．画面に出す文言も持つ．
nonisolated struct LibraryLoadFailure: Equatable, Sendable {
  enum Kind: Equatable, Sendable {
    /// ファイルはあるが，読み出し自体に失敗した（権限，ディスク障害，外付けドライブの切断など）．
    case unreadable
    /// 内容を解釈できず，バックアップからも復元できなかった．
    case corrupted
    /// このビルドより新しい形式で，内容を解釈できなかった．
    case newerSchemaUnreadable
  }

  let kind: Kind
  let filePath: String
  let reason: String

  var title: String {
    switch kind {
    case .unreadable: return "ライブラリを読み込めませんでした"
    case .corrupted: return "ライブラリが壊れていて復元できませんでした"
    case .newerSchemaUnreadable: return "ライブラリが新しい形式のため読み込めません"
    }
  }

  var recoverySuggestion: String {
    switch kind {
    case .unreadable:
      return "フォルダの読み書き権限，ディスクの空き容量，外付けドライブの接続状態を確認し，「再試行」を押してください．データは変更していません．"
    case .corrupted:
      return "壊れたファイルは library.corrupted-〇〇.json として退避済みです．Finder で library.backup.json などのバックアップを確認し，必要なら library.json と入れ替えてから「再試行」を押してください．"
    case .newerSchemaUnreadable:
      return "このアプリより新しいバージョンで保存されたライブラリです．アプリを最新版に更新してください．データは変更していません．"
    }
  }
}

/// ライブラリの保存に失敗したときの内容．画面の警告バナーに出す．
nonisolated struct LibrarySaveFailure: Equatable, Sendable {
  let filePath: String
  let reason: String
}

/// ロック付きの値ボックス。メインアクター側で書き込み、HTTPワーカースレッドから読む。
/// サーバーの各ルートが DispatchQueue.main.sync でライブラリを読むと、
/// Mac の UI が忙しいときに iOS への応答が止まり、逆にリクエストラッシュが
/// Mac の UI をカクつかせるため、ルートはこのスナップショット経由で読む。
