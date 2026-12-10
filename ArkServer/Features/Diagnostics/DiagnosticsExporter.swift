import AppKit
import Foundation
import MediaServerKit
import OSLog
import UniformTypeIdentifiers

/// メニュー「診断バンドルを書き出す…」の処理．保存先の選択，情報の収集，ZIP の作成，結果の通知．
@MainActor
enum DiagnosticsExporter {
    static func export(dataManager: LibraryViewModel, server: ServerViewModel, isServerRunning: Bool) {
        let panel = NSSavePanel()
        panel.title = "診断バンドルを書き出す"
        panel.message = "不具合の報告に添付できる，アプリの状態の ZIP を書き出します．動画の名前・PIN・接続先の URL は含まれません．"
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = suggestedFileName(date: Date())
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        // 画面の状態に依存する値だけ，ここ（メインスレッド）で集める．フォルダの大きさやログの読み込みは重いので，
        // 書き出しの処理（バックグラウンド）で行う．
        let snapshot = collectSnapshot(dataManager: dataManager, server: server, isServerRunning: isServerRunning)
        Task.detached(priority: .userInitiated) {
            do {
                try DiagnosticsBundle.write(sources(from: snapshot), to: destination)
                await MainActor.run { NSWorkspace.shared.activateFileViewerSelecting([destination]) }
            } catch {
                AppLog.server.error("診断バンドルを書き出せませんでした: \(error.localizedDescription)")
                await MainActor.run { showFailure(error) }
            }
        }
    }

    /// 例: `ArkServer-diagnostics-20261210-113037.zip`
    static func suggestedFileName(date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "\(DiagnosticsBundle.folderName)-\(formatter.string(from: date)).zip"
    }

    // MARK: - 収集

    /// メインスレッドで集めた値．
    private struct Snapshot: Sendable {
        var info: DiagnosticsInfo
        var storageFolders: [(name: String, url: URL)]
    }

    /// バックグラウンドで，重い部分（フォルダの大きさ，ログ）を足してまとめる．
    private nonisolated static func sources(from snapshot: Snapshot) -> DiagnosticsBundle.Sources {
        var info = snapshot.info
        info.storage = snapshot.storageFolders.map { .init(name: $0.name, bytes: DiagnosticsBundle.directorySize(at: $0.url)) }
        return DiagnosticsBundle.Sources(
            info: info,
            accessLogText: DiagnosticsBundle.readLog(named: AccessLogFile.baseName, in: AccessLogFile.directory),
            updateLogText: DiagnosticsBundle.readLog(
                named: AppUpdateInstaller.updateLogName, in: AppUpdateInstaller.defaultLogDirectory),
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser.path
        )
    }

    private static func collectSnapshot(dataManager: LibraryViewModel, server: ServerViewModel, isServerRunning: Bool) -> Snapshot {
        dataManager.refreshHealthSnapshot()
        let videos = dataManager.videos
        let storageFolders: [(name: String, url: URL)] = [
            ("動画", dataManager.videoStorageURL),
            ("サムネイル", dataManager.thumbnailStorageURL),
            ("プロキシ", dataManager.proxyStorageURL),
            ("ダウンロード取込先", dataManager.downloadStorageURL),
        ]
        let info = DiagnosticsInfo(
            generatedAt: Date(),
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "不明",
            appBuild: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "不明",
            bundleIdentifier: Bundle.main.bundleIdentifier ?? "不明",
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            architecture: architecture,
            physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
            serverEngine: ServerViewModel.configuredServerEngine == .hummingbird ? "hummingbird" : "swifter",
            isServerRunning: isServerRunning,
            isAuthEnabled: server.authSettingsBox.value.authEnabled,
            library: dataManager.snapshotHealth.value,
            videoCount: videos.filter { !$0.isInTrash && $0.mediaType == .video }.count,
            photoCount: videos.filter { !$0.isInTrash && $0.mediaType == .photo }.count,
            albumCount: dataManager.albums.count,
            trashCount: videos.filter { $0.isInTrash }.count,
            storage: [],  // フォルダの大きさは，バックグラウンドで足す
            freeDiskBytes: HealthAPI.freeDiskBytes(at: dataManager.videoStorageURL)
        )
        return Snapshot(info: info, storageFolders: storageFolders)
    }

    private static var architecture: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "不明"
        #endif
    }

    private static func showFailure(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "診断バンドルを書き出せませんでした"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
