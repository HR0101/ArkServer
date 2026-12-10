import Foundation
import MediaServerKit

/// 診断バンドル（不具合の報告に添付する ZIP）の作成．
///
/// 中身は次の 3 つだけ．動画やアルバムの名前，PIN，接続先の URL は入れない．
/// - `report.txt`：アプリと環境の情報，ライブラリの件数，ストレージの使用量（`DiagnosticsReport`）
/// - `access.log`：直近のアクセスログ（IP とホームのパスは匿名化）
/// - `update.log`：直近の更新ログ（同上）
nonisolated enum DiagnosticsBundle {
    static let accessLogMaxLines = 2_000
    static let updateLogMaxLines = 500
    static let reportFileName = "report.txt"
    static let accessLogFileName = "access.log"
    static let updateLogFileName = "update.log"
    /// ZIP を展開したときの最上位のフォルダ名．
    static let folderName = "ArkServer-diagnostics"
    private static let noLogText = "(ログはありません)\n"

    struct Sources {
        var info: DiagnosticsInfo
        var accessLogText: String
        var updateLogText: String
        var homeDirectory: String
    }

    enum BundleError: LocalizedError {
        case zipFailed(status: Int32, message: String)

        var errorDescription: String? {
            switch self {
            case .zipFailed(let status, let message):
                return "ZIP を作成できませんでした（終了コード \(status)）: \(message)"
            }
        }
    }

    /// `destination`（`.zip`）へ書き出す．同名のファイルがあれば置き換える．
    static func write(_ sources: Sources, to destination: URL) throws {
        let fileManager = FileManager.default
        let staging = fileManager.temporaryDirectory
            .appendingPathComponent("ArkServerDiagnostics-\(UUID().uuidString)", isDirectory: true)
        let folder = staging.appendingPathComponent(folderName, isDirectory: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fileManager.removeItem(at: staging) }

        try write(DiagnosticsReport.text(sources.info), as: reportFileName, in: folder)
        try write(prepared(sources.accessLogText, maxLines: accessLogMaxLines, home: sources.homeDirectory), as: accessLogFileName, in: folder)
        try write(prepared(sources.updateLogText, maxLines: updateLogMaxLines, home: sources.homeDirectory), as: updateLogFileName, in: folder)

        try? fileManager.removeItem(at: destination)
        try zip(folder: folder, to: destination)
    }

    /// 直近の分だけにして，匿名化する．中身が無ければ，その旨を書く．
    static func prepared(_ text: String, maxLines: Int, home: String) -> String {
        let tail = DiagnosticsAnonymizer.tail(text, maxLines: maxLines)
        guard !tail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return noLogText }
        return DiagnosticsAnonymizer.anonymize(tail, homeDirectory: home)
    }

    /// ログのフォルダから，現在のファイルと直前の世代をつなげて読む（古い順）．無ければ空．
    static func readLog(named baseName: String, in directory: URL) -> String {
        let previous = directory.appendingPathComponent("\(baseName).1")
        let current = directory.appendingPathComponent(baseName)
        return [previous, current]
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            .joined()
    }

    /// ディレクトリ以下のファイルの使用量（バイト）．無ければ 0．
    static func directorySize(at url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    // MARK: - 内部

    private static func write(_ text: String, as name: String, in folder: URL) throws {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// macOS 標準の `ditto` で ZIP にする（Finder の「圧縮」と同じ形式で，展開すると `folderName` のフォルダになる）．
    private static func zip(folder: URL, to destination: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--keepParent", folder.path, destination.path]
        let errorPipe = Pipe()
        process.standardError = errorPipe
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(decoding: errorPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw BundleError.zipFailed(status: process.terminationStatus, message: message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
