import Foundation

nonisolated enum LibraryBackupRestoreError: LocalizedError, Equatable, Sendable {
    case fileNotFound(String)
    case unreadableBackup(String)
    case newerSchemaVersion(found: Int, supported: Int)
    case safetyBackupFailed(String)
    case restoreWriteFailed(String)

    var errorDescription: String? {
        switch self {
        case .fileNotFound(let name):
            return "選択したバックアップ（\(name)）が見つかりません。"
        case .unreadableBackup(let reason):
            return "バックアップを読み込めませんでした：\(reason)"
        case .newerSchemaVersion(let found, let supported):
            return "バックアップの形式（v\(found)）は、このアプリが対応する形式（v\(supported)）より新しいため復元できません。"
        case .safetyBackupFailed(let reason):
            return "復元前に現在のライブラリを退避できなかったため、安全のため中止しました：\(reason)"
        case .restoreWriteFailed(let reason):
            return "復元データの書き込みに失敗しました：\(reason)"
        }
    }
}

nonisolated struct LibraryBackupCandidate: Identifiable, Equatable, Sendable {
    struct Summary: Equatable, Sendable {
        let videoCount: Int
        let photoCount: Int
        let trashedCount: Int
        let albumCount: Int
        let userAlbumCount: Int
        let schemaVersion: Int

        var totalMediaCount: Int { videoCount + photoCount }
    }

    enum IntegrityStatus: Equatable, Sendable {
        case valid(Summary)
        case newerSchema(version: Int)
        case unreadable(reason: String)

        var isRestorable: Bool {
            if case .valid = self { return true }
            return false
        }
    }

    let id: String
    let url: URL
    let fileName: String
    let displayLabel: String
    let modifiedAt: Date?
    let fileSizeBytes: Int64
    let status: IntegrityStatus
}

nonisolated struct LibraryBackupDiff: Equatable, Sendable {
    let currentVideoCount: Int
    let backupVideoCount: Int
    let currentPhotoCount: Int
    let backupPhotoCount: Int
    let currentAlbumCount: Int
    let backupAlbumCount: Int
    let restoredMediaCount: Int
    let removedMediaCount: Int

    var videoDelta: Int { backupVideoCount - currentVideoCount }
    var photoDelta: Int { backupPhotoCount - currentPhotoCount }
    var albumDelta: Int { backupAlbumCount - currentAlbumCount }
}

nonisolated struct LibraryRestoreOutcome: Sendable {
    let restoredFromURL: URL
    let safetyBackupURL: URL?
    let container: DataContainer
}

/// `library.json` の自動バックアップ世代・復元前退避ファイルを検査し、差分確認と安全なロールバック付き復元を行うサービス。
nonisolated enum LibraryBackupRestoreService {
    static let preRestorePrefix = "library.pre-restore-"

    /// 戻せる候補．保存方式（JSON・SQLite）に関わらず，手元にあるバックアップをすべて並べる（#120）．
    /// 並び：今の方式の世代 → もう一方の方式の世代 → SQLite へ移す前の `library.json` → 復元の前に残したもの（新しい順）．
    static func discoverCandidates(in appRootURL: URL) -> [LibraryBackupCandidate] {
        let fm = FileManager.default
        var orderedURLs: [URL] = []

        let sqliteGenerations = SQLiteLibraryStore.backupGenerationURLs(
            for: appRootURL.appendingPathComponent(SQLiteLibraryStore.databaseFileName)
        )
        let jsonGenerations = LibraryViewModel.backupGenerationURLs(for: appRootURL)
        let preSQLite = appRootURL.appendingPathComponent(SQLiteLibraryStore.preMigrationSnapshotFileName)
        let generations = LibraryStoreKind.resolve() == .sqlite
            ? sqliteGenerations + jsonGenerations
            : jsonGenerations + sqliteGenerations
        for url in generations + [preSQLite] where fm.fileExists(atPath: url.path) {
            orderedURLs.append(url)
        }

        if let contents = try? fm.contentsOfDirectory(
            at: appRootURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            let preRestoreURLs = contents
                .filter {
                    $0.lastPathComponent.hasPrefix(preRestorePrefix)
                        && ["json", "sqlite"].contains($0.pathExtension)
                }
                .sorted { lhs, rhs in
                    let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    return lDate > rDate
                }
            orderedURLs.append(contentsOf: preRestoreURLs)
        }

        return orderedURLs.map { inspectFile(at: $0) }
    }

    static func displayLabel(for fileName: String) -> String {
        switch fileName {
        case "library.backup.json", "library.backup.sqlite":
            return "最新バックアップ（1世代前）"
        case "library.backup.2.json", "library.backup.2.sqlite":
            return "2世代前バックアップ"
        case "library.backup.3.json", "library.backup.3.sqlite":
            return "3世代前バックアップ"
        case SQLiteLibraryStore.preMigrationSnapshotFileName:
            return "SQLite へ移す前のライブラリ"
        default:
            if fileName.hasPrefix(preRestorePrefix) {
                return "復元前の退避バックアップ"
            }
            return fileName
        }
    }

    /// バックアップを読んだ結果．
    enum ReadResult {
        case container(DataContainer)
        case newerSchema(Int)
        case unreadable(String)
    }

    /// バックアップの中身を読む．`.sqlite` は SQLite として，それ以外は `library.json` と同じ形として読む．
    static func readBackup(at url: URL) -> ReadResult {
        if url.pathExtension == "sqlite" {
            guard let container = SQLiteLibraryStore.readBackup(at: url) else {
                return .unreadable("SQLite のバックアップを開けませんでした。")
            }
            let schema = container.schemaVersion ?? 0
            return schema > LibraryViewModel.librarySchemaVersion ? .newerSchema(schema) : .container(container)
        }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            return .unreadable(LibraryViewModel.describe(error))
        }
        guard !data.isEmpty else { return .unreadable("ファイルが空です。") }
        if let declared = LibraryViewModel.declaredSchemaVersion(in: data),
           declared > LibraryViewModel.librarySchemaVersion {
            return .newerSchema(declared)
        }
        do {
            let container = try JSONDecoder().decode(DataContainer.self, from: data)
            let schema = container.schemaVersion ?? 0
            return schema > LibraryViewModel.librarySchemaVersion ? .newerSchema(schema) : .container(container)
        } catch {
            return .unreadable(LibraryViewModel.describe(error))
        }
    }

    static func inspectFile(at url: URL) -> LibraryBackupCandidate {
        let fileName = url.lastPathComponent
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let status: LibraryBackupCandidate.IntegrityStatus
        switch readBackup(at: url) {
        case .container(let container): status = .valid(summarize(container))
        case .newerSchema(let version): status = .newerSchema(version: version)
        case .unreadable(let reason): status = .unreadable(reason: reason)
        }
        return LibraryBackupCandidate(
            id: fileName,
            url: url,
            fileName: fileName,
            displayLabel: displayLabel(for: fileName),
            modifiedAt: values?.contentModificationDate,
            fileSizeBytes: Int64(values?.fileSize ?? 0),
            status: status
        )
    }

    static func summarize(_ container: DataContainer) -> LibraryBackupCandidate.Summary {
        let activeMedia = container.videos.filter { !$0.isInTrash }
        let videoCount = activeMedia.filter { $0.mediaType == .video }.count
        let photoCount = activeMedia.filter { $0.mediaType == .photo }.count
        let trashedCount = container.videos.filter(\.isInTrash).count
        let userAlbums = container.albums.filter {
            $0.name != LibraryViewModel.allVideosAlbumName
                && $0.name != LibraryViewModel.allPhotosAlbumName
        }
        return LibraryBackupCandidate.Summary(
            videoCount: videoCount,
            photoCount: photoCount,
            trashedCount: trashedCount,
            albumCount: container.albums.count,
            userAlbumCount: userAlbums.count,
            schemaVersion: container.schemaVersion ?? 0
        )
    }

    static func diff(
        currentVideos: [VideoItem],
        currentAlbums: [Album],
        candidateURL: URL
    ) -> LibraryBackupDiff? {
        guard case .container(let container) = readBackup(at: candidateURL) else { return nil }

        let currentActive = currentVideos.filter { !$0.isInTrash }
        let backupActive = container.videos.filter { !$0.isInTrash }

        let currentIDs = Set(currentVideos.map(\.id))
        let backupIDs = Set(container.videos.map(\.id))

        return LibraryBackupDiff(
            currentVideoCount: currentActive.filter { $0.mediaType == .video }.count,
            backupVideoCount: backupActive.filter { $0.mediaType == .video }.count,
            currentPhotoCount: currentActive.filter { $0.mediaType == .photo }.count,
            backupPhotoCount: backupActive.filter { $0.mediaType == .photo }.count,
            currentAlbumCount: currentAlbums.count,
            backupAlbumCount: container.albums.count,
            restoredMediaCount: backupIDs.subtracting(currentIDs).count,
            removedMediaCount: currentIDs.subtracting(backupIDs).count
        )
    }

    /// 従来の形（`library.json` へ戻す）．
    static func restore(
        from candidateURL: URL,
        dataFileURL: URL,
        appRootURL: URL,
        now: Date = Date()
    ) throws -> LibraryRestoreOutcome {
        try restore(
            from: candidateURL,
            into: JSONLibraryStore(dataFileURL: dataFileURL, appRootURL: appRootURL),
            now: now
        )
    }

    /// バックアップを，今使っている保存方式（`store`）へ戻す（#120）．
    /// 戻す前に，今の内容を `library.pre-restore-〇〇` として残す（残せなければ戻さない）．
    static func restore(
        from candidateURL: URL,
        into store: any LibraryStore,
        now: Date = Date()
    ) throws -> LibraryRestoreOutcome {
        guard FileManager.default.fileExists(atPath: candidateURL.path) else {
            throw LibraryBackupRestoreError.fileNotFound(candidateURL.lastPathComponent)
        }

        let decoded: DataContainer
        switch readBackup(at: candidateURL) {
        case .container(let container):
            decoded = container
        case .newerSchema(let version):
            throw LibraryBackupRestoreError.newerSchemaVersion(found: version, supported: LibraryViewModel.librarySchemaVersion)
        case .unreadable(let reason):
            throw LibraryBackupRestoreError.unreadableBackup(reason)
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = "\(formatter.string(from: now))-\(String(UUID().uuidString.prefix(8)).lowercased())"
        let safetyURL: URL?
        do {
            safetyURL = try store.preserveBeforeRestore(stamp: stamp)
        } catch {
            throw LibraryBackupRestoreError.safetyBackupFailed(LibraryViewModel.describe(error))
        }

        // JSON 版へ JSON のバックアップを戻すときは，ファイルをそのまま写す（従来どおり，中身を作り直さない）．
        if let json = store as? JSONLibraryStore, candidateURL.pathExtension == "json" {
            do {
                try Data(contentsOf: candidateURL).write(to: json.dataFileURL, options: .atomic)
            } catch {
                throw LibraryBackupRestoreError.restoreWriteFailed(LibraryViewModel.describe(error))
            }
        } else if let failure = store.save(decoded) {
            throw LibraryBackupRestoreError.restoreWriteFailed(failure.reason)
        }

        return LibraryRestoreOutcome(
            restoredFromURL: candidateURL,
            safetyBackupURL: safetyURL,
            container: LibraryViewModel.prepareLoadedContainer(decoded)
        )
    }
}
