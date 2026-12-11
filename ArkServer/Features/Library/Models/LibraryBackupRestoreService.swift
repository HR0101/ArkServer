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

    static func discoverCandidates(in appRootURL: URL) -> [LibraryBackupCandidate] {
        let fm = FileManager.default
        var orderedURLs: [URL] = []

        for url in LibraryViewModel.backupGenerationURLs(for: appRootURL) {
            if fm.fileExists(atPath: url.path) {
                orderedURLs.append(url)
            }
        }

        if let contents = try? fm.contentsOfDirectory(
            at: appRootURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            let preRestoreURLs = contents
                .filter { $0.lastPathComponent.hasPrefix(preRestorePrefix) && $0.pathExtension == "json" }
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
        case "library.backup.json":
            return "最新バックアップ（1世代前）"
        case "library.backup.2.json":
            return "2世代前バックアップ"
        case "library.backup.3.json":
            return "3世代前バックアップ"
        default:
            if fileName.hasPrefix(preRestorePrefix) {
                return "復元前の退避バックアップ"
            }
            return fileName
        }
    }

    static func inspectFile(at url: URL) -> LibraryBackupCandidate {
        let fileName = url.lastPathComponent
        let label = displayLabel(for: fileName)
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let modifiedAt = values?.contentModificationDate
        let fileSize = Int64(values?.fileSize ?? 0)

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            return LibraryBackupCandidate(
                id: fileName,
                url: url,
                fileName: fileName,
                displayLabel: label,
                modifiedAt: modifiedAt,
                fileSizeBytes: fileSize,
                status: .unreadable(reason: LibraryViewModel.describe(error))
            )
        }

        guard !data.isEmpty else {
            return LibraryBackupCandidate(
                id: fileName,
                url: url,
                fileName: fileName,
                displayLabel: label,
                modifiedAt: modifiedAt,
                fileSizeBytes: fileSize,
                status: .unreadable(reason: "ファイルが空です。")
            )
        }

        if let declaredVersion = LibraryViewModel.declaredSchemaVersion(in: data),
           declaredVersion > LibraryViewModel.librarySchemaVersion {
            return LibraryBackupCandidate(
                id: fileName,
                url: url,
                fileName: fileName,
                displayLabel: label,
                modifiedAt: modifiedAt,
                fileSizeBytes: fileSize,
                status: .newerSchema(version: declaredVersion)
            )
        }

        do {
            let container = try JSONDecoder().decode(DataContainer.self, from: data)
            let schema = container.schemaVersion ?? 0
            if schema > LibraryViewModel.librarySchemaVersion {
                return LibraryBackupCandidate(
                    id: fileName,
                    url: url,
                    fileName: fileName,
                    displayLabel: label,
                    modifiedAt: modifiedAt,
                    fileSizeBytes: fileSize,
                    status: .newerSchema(version: schema)
                )
            }
            let summary = summarize(container)
            return LibraryBackupCandidate(
                id: fileName,
                url: url,
                fileName: fileName,
                displayLabel: label,
                modifiedAt: modifiedAt,
                fileSizeBytes: fileSize,
                status: .valid(summary)
            )
        } catch {
            return LibraryBackupCandidate(
                id: fileName,
                url: url,
                fileName: fileName,
                displayLabel: label,
                modifiedAt: modifiedAt,
                fileSizeBytes: fileSize,
                status: .unreadable(reason: LibraryViewModel.describe(error))
            )
        }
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
        guard let data = try? Data(contentsOf: candidateURL),
              let container = try? JSONDecoder().decode(DataContainer.self, from: data) else {
            return nil
        }

        let currentActive = currentVideos.filter { !$0.isInTrash }
        let backupActive = container.videos.filter { !$0.isInTrash }

        let currentIDs = Set(currentVideos.map(\.id))
        let backupIDs = Set(container.videos.map(\.id))

        let restoredMediaCount = backupIDs.subtracting(currentIDs).count
        let removedMediaCount = currentIDs.subtracting(backupIDs).count

        return LibraryBackupDiff(
            currentVideoCount: currentActive.filter { $0.mediaType == .video }.count,
            backupVideoCount: backupActive.filter { $0.mediaType == .video }.count,
            currentPhotoCount: currentActive.filter { $0.mediaType == .photo }.count,
            backupPhotoCount: backupActive.filter { $0.mediaType == .photo }.count,
            currentAlbumCount: currentAlbums.count,
            backupAlbumCount: container.albums.count,
            restoredMediaCount: restoredMediaCount,
            removedMediaCount: removedMediaCount
        )
    }

    static func restore(
        from candidateURL: URL,
        dataFileURL: URL,
        appRootURL: URL,
        now: Date = Date()
    ) throws -> LibraryRestoreOutcome {
        let fm = FileManager.default
        guard fm.fileExists(atPath: candidateURL.path) else {
            throw LibraryBackupRestoreError.fileNotFound(candidateURL.lastPathComponent)
        }

        let candidateData: Data
        do {
            candidateData = try Data(contentsOf: candidateURL)
        } catch {
            throw LibraryBackupRestoreError.unreadableBackup(LibraryViewModel.describe(error))
        }

        guard !candidateData.isEmpty else {
            throw LibraryBackupRestoreError.unreadableBackup("バックアップファイルが空です。")
        }

        if let declared = LibraryViewModel.declaredSchemaVersion(in: candidateData),
           declared > LibraryViewModel.librarySchemaVersion {
            throw LibraryBackupRestoreError.newerSchemaVersion(
                found: declared,
                supported: LibraryViewModel.librarySchemaVersion
            )
        }

        let decoded: DataContainer
        do {
            decoded = try JSONDecoder().decode(DataContainer.self, from: candidateData)
        } catch {
            throw LibraryBackupRestoreError.unreadableBackup(LibraryViewModel.describe(error))
        }

        let version = decoded.schemaVersion ?? 0
        if version > LibraryViewModel.librarySchemaVersion {
            throw LibraryBackupRestoreError.newerSchemaVersion(
                found: version,
                supported: LibraryViewModel.librarySchemaVersion
            )
        }

        var safetyURL: URL?
        if fm.fileExists(atPath: dataFileURL.path) {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let stamp = formatter.string(from: now)
            let shortID = String(UUID().uuidString.prefix(8)).lowercased()
            let rollbackURL = appRootURL.appendingPathComponent("\(preRestorePrefix)\(stamp)-\(shortID).json")
            do {
                try fm.copyItem(at: dataFileURL, to: rollbackURL)
                safetyURL = rollbackURL
            } catch {
                throw LibraryBackupRestoreError.safetyBackupFailed(LibraryViewModel.describe(error))
            }
        }

        do {
            try candidateData.write(to: dataFileURL, options: .atomic)
        } catch {
            throw LibraryBackupRestoreError.restoreWriteFailed(LibraryViewModel.describe(error))
        }

        let prepared = LibraryViewModel.prepareLoadedContainer(decoded)
        return LibraryRestoreOutcome(
            restoredFromURL: candidateURL,
            safetyBackupURL: safetyURL,
            container: prepared
        )
    }
}
