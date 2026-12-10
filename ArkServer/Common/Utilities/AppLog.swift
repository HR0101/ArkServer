import OSLog

/// アプリ全体のログの入口．`print` は使わず，用途別のここの `Logger` を使う．
///
/// Console.app や `log stream --predicate 'subsystem == "hr.AllServerForMac"'` で，カテゴリ別に絞り込める．
///
/// **プライバシー**：`Logger` の文字列は，既定でリリースビルドでは伏せ字（`<private>`）になる．
/// ファイル名やパスは利用者のデータなので，そのまま既定に任せる．件数や状態のように，
/// 個人情報を含まない値だけ `privacy: .public` にする．
nonisolated enum AppLog {
    static let subsystem = "hr.AllServerForMac"

    /// HTTP サーバーの起動・停止・ルート設定．
    static let server = Logger(subsystem: subsystem, category: "server")
    /// 取り込み（フォルダ選択・ドロップ・インポート）．
    static let importer = Logger(subsystem: subsystem, category: "import")
    /// ドラッグ&ドロップの受け取り．
    static let drop = Logger(subsystem: subsystem, category: "drop")
    /// 書き出し．
    static let exporter = Logger(subsystem: subsystem, category: "export")
    /// 重複チェック．
    static let duplicate = Logger(subsystem: subsystem, category: "duplicate")
    /// 再生まわり（ピクチャインピクチャなど）．
    static let playback = Logger(subsystem: subsystem, category: "playback")
    /// ライブラリ（library.json）の読み書き．
    static let persistence = Logger(subsystem: subsystem, category: "library-persistence")
    /// 視聴状態の同期（websync.json）．
    static let sync = Logger(subsystem: subsystem, category: "websync")
    /// 内蔵 Web クライアントの読み込み．
    static let webClient = Logger(subsystem: subsystem, category: "WebClient")
    /// HTTP アクセスログ（ファイルにも残す．`AccessLogFile` を参照）．
    static let access = Logger(subsystem: subsystem, category: "access")
}
