import AppKit
import AVFoundation
import Combine
import CryptoKit
import Darwin
import Dispatch
import Foundation
import ImageIO
import OSLog
import UniformTypeIdentifiers
import Vision

extension LibraryViewModel {
    nonisolated static let persistenceLog = AppLog.persistence

    func saveData() {
        // 二重起動側のインスタンスは一切書き込まない（後勝ちによるサイレント消失防止）
        guard isReadyForOperations, isLibraryLoaded else { return }
        // 新しい形式のライブラリを旧形式で上書き破壊しない
        guard !isLibraryReadOnly else { return }
        saveGeneration += 1
        let generation = saveGeneration
        let container = DataContainer(videos: videos, albums: albums, duplicateCheckStates: duplicateCheckStates, schemaVersion: Self.librarySchemaVersion)
        let url = dataFileURL

        pendingSaveTask?.cancel()
        pendingSaveTask = Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            LibraryViewModel.saveQueue.async {
                // より新しい世代が既に書かれていたら、この古いスナップショットは破棄する
                guard generation > LibraryViewModel.lastWrittenSaveGeneration else { return }
                LibraryViewModel.lastWrittenSaveGeneration = generation
                let failure = LibraryViewModel.writeContainer(container, to: url)
                Task { @MainActor in self?.recordSaveResult(failure) }
            }
        }
    }

    /// ライブラリを書き込む．失敗したらログに残し，理由を返す（成功なら nil）．
    /// 呼び出し側が画面へ知らせられるよう，握りつぶさずに値として返す．
    nonisolated static func writeContainer(_ container: DataContainer, to url: URL) -> LibrarySaveFailure? {
        do {
            let data = try JSONEncoder().encode(container)
            try data.write(to: url, options: .atomic)
            return nil
        } catch {
            let nsError = error as NSError
            let reason = "\(nsError.localizedDescription)（\(nsError.domain): \(nsError.code)）"
            persistenceLog.error("library.json の保存に失敗しました: \(reason, privacy: .public) path=\(url.path, privacy: .public)")
            return LibrarySaveFailure(filePath: url.path, reason: reason)
        }
    }

    /// 保存の結果を画面へ反映する．成功したら警告を消す．
    func recordSaveResult(_ failure: LibrarySaveFailure?) {
        if librarySaveFailure != failure { librarySaveFailure = failure }
    }

    /// 保存に失敗したあとの再試行．最新の状態を書き直す．
    func retrySavingLibrary() {
        saveData()
    }

    /// 保留中の非同期保存があれば取り消し、現在の状態を同期的に書き込む（アプリ終了時用）
    func flushPendingSave() {
        guard isReadyForOperations, isLibraryLoaded else { return }
        guard !isLibraryReadOnly else { return }
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        saveGeneration += 1
        let generation = saveGeneration
        let container = DataContainer(videos: videos, albums: albums, duplicateCheckStates: duplicateCheckStates, schemaVersion: Self.librarySchemaVersion)
        let url = dataFileURL
        // 同期実行: キューに残っている古い書き込みを先に流し切ったうえで、
        // 最新世代として書き込み、以降に紛れ込む古い世代の上書きを世代番号で防ぐ。
        LibraryViewModel.saveQueue.sync {
            guard generation > LibraryViewModel.lastWrittenSaveGeneration else { return }
            LibraryViewModel.lastWrittenSaveGeneration = generation
            _ = LibraryViewModel.writeContainer(container, to: url)
        }
    }
    var backupFileURL: URL { appRootURL.appendingPathComponent("library.backup.json") }

    func startLoadingData() {
        guard isReadyForOperations, libraryLoadTask == nil else { return }
        let dataFileURL = self.dataFileURL
        let appRootURL = self.appRootURL

        libraryLoadTask = Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                Self.loadLibrary(
                    dataFileURL: dataFileURL,
                    appRootURL: appRootURL
                )
            }.value
            guard let self, !Task.isCancelled else { return }
            self.applyLibraryLoadResult(result)
            self.libraryLoadTask = nil
        }
    }

    /// 読み込みに失敗したあとの再試行．
    func retryLoadingLibrary() {
        guard libraryLoadFailure != nil else { return }
        libraryLoadFailure = nil
        libraryLoadTask = nil
        startLoadingData()
    }

    /// `library.json` を読み込む．
    ///
    /// 空のライブラリから始めてよいのは「ファイルが存在しない」ときだけ．
    /// 読み出しの失敗や，壊れていて復元できない場合は `.failed` を返し，呼び出し側は何も書き込まない．
    /// （一時的な I/O エラーのたびに既存のライブラリを空で上書きしてしまうのを防ぐため．）
    nonisolated static func loadLibrary(
        dataFileURL: URL,
        appRootURL: URL
    ) -> LibraryLoadResult {
        let fileManager = FileManager.default
        let backupURLs = backupGenerationURLs(for: appRootURL)

        let data: Data
        do {
            data = try Data(contentsOf: dataFileURL)
        } catch {
            if isFileNotFound(error) { return .empty }
            persistenceLog.error("library.json を読み出せませんでした: \(error.localizedDescription, privacy: .public)")
            return .failed(LibraryLoadFailure(
                kind: .unreadable,
                filePath: dataFileURL.path,
                reason: describe(error)
            ))
        }

        // 空ファイルは，書きかけで終わった痕跡．バックアップがあればそこから戻し，無ければ初回と同じ扱いにする．
        if data.isEmpty {
            for backupURL in backupURLs {
                if let backupData = try? Data(contentsOf: backupURL),
                   let container = try? JSONDecoder().decode(DataContainer.self, from: backupData) {
                    persistenceLog.notice("library.json が空だったため \(backupURL.lastPathComponent, privacy: .public) から復元しました")
                    return .recovered(prepareLoadedContainer(container))
                }
            }
            return .empty
        }

        if let container = try? JSONDecoder().decode(DataContainer.self, from: data) {
            let version = container.schemaVersion ?? 0
            if version > librarySchemaVersion {
                persistenceLog.notice("library.json はこのバージョンより新しい形式（v\(version)）です．読み取り専用で開きます．")
                return .loadedReadOnly(prepareLoadedContainer(container), schemaVersion: version)
            }

            let shouldSkipBackup = container.videos.isEmpty && fileManager.fileExists(atPath: backupURLs[0].path)
            if !shouldSkipBackup {
                rotateBackups(with: data, backupURLs: backupURLs)
            }
            return .loaded(prepareLoadedContainer(container))
        }

        // 解釈できない．新しい形式で，項目が増えたために読めないだけかもしれない．
        // その場合にバックアップ（古い形式）で上書きすると新しいデータを失うので，何もしない．
        if let version = declaredSchemaVersion(in: data), version > librarySchemaVersion {
            return .failed(LibraryLoadFailure(
                kind: .newerSchemaUnreadable,
                filePath: dataFileURL.path,
                reason: "ライブラリの形式は v\(version) で，このアプリが対応する v\(librarySchemaVersion) より新しいため，内容を解釈できませんでした．"
            ))
        }

        let corruptedURL = appRootURL.appendingPathComponent(
            "library.corrupted-\(Int(Date().timeIntervalSince1970)).json"
        )
        do {
            try fileManager.copyItem(at: dataFileURL, to: corruptedURL)
            persistenceLog.error("library.json が破損していたため \(corruptedURL.lastPathComponent, privacy: .public) に退避しました")
        } catch {
            persistenceLog.error("破損した library.json を退避できませんでした: \(error.localizedDescription, privacy: .public)")
        }

        for backupURL in backupURLs {
            if let backupData = try? Data(contentsOf: backupURL),
               let container = try? JSONDecoder().decode(DataContainer.self, from: backupData) {
                persistenceLog.notice("バックアップ（\(backupURL.lastPathComponent, privacy: .public)）から復元しました")
                return .recovered(prepareLoadedContainer(container))
            }
        }

        return .failed(LibraryLoadFailure(
            kind: .corrupted,
            filePath: dataFileURL.path,
            reason: "library.json の内容を解釈できず，バックアップからも復元できませんでした．"
        ))
    }

    /// Finder で見せる場所．指定のパスが無ければ（外付けドライブの切断など），存在する一番近い親フォルダにする．
    nonisolated static func nearestExistingURL(forPath path: String) -> URL {
        var url = URL(fileURLWithPath: path)
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" {
            url.deleteLastPathComponent()
        }
        return url
    }

    /// 「ファイルが存在しない」ことを表すエラーか．
    nonisolated static func isFileNotFound(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileReadNoSuchFileError || nsError.code == NSFileNoSuchFileError {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain, nsError.code == Int(ENOENT) { return true }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isFileNotFound(underlying)
        }
        return false
    }

    nonisolated static func describe(_ error: Error) -> String {
        let nsError = error as NSError
        return "\(nsError.localizedDescription)（\(nsError.domain): \(nsError.code)）"
    }

    /// 全体を解釈できなくても，トップレベルの `schemaVersion` だけは読み取る．
    nonisolated static func declaredSchemaVersion(in data: Data) -> Int? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["schemaVersion"] as? Int
    }

    nonisolated static func backupGenerationURLs(for appRootURL: URL) -> [URL] {
        [
            appRootURL.appendingPathComponent("library.backup.json"),
            appRootURL.appendingPathComponent("library.backup.2.json"),
            appRootURL.appendingPathComponent("library.backup.3.json"),
        ]
    }

    nonisolated static func rotateBackups(with data: Data, backupURLs: [URL]) {
        guard backupURLs.count == 3 else { return }
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: backupURLs[2])
        if fileManager.fileExists(atPath: backupURLs[1].path) {
            try? fileManager.moveItem(at: backupURLs[1], to: backupURLs[2])
        }
        if fileManager.fileExists(atPath: backupURLs[0].path) {
            try? fileManager.moveItem(at: backupURLs[0], to: backupURLs[1])
        }
        try? data.write(to: backupURLs[0], options: .atomic)
    }

    nonisolated static func prepareLoadedContainer(
        _ container: DataContainer
    ) -> DataContainer {
        var prepared = container
        var videoIDs = Set<UUID>()
        var photoIDs = Set<UUID>()

        for item in prepared.videos {
            switch item.mediaType {
            case .video:
                videoIDs.insert(item.id)
            case .photo:
                photoIDs.insert(item.id)
            }
        }

        updateSystemAlbum(
            name: allVideosAlbumName,
            type: .video,
            ids: videoIDs,
            albums: &prepared.albums
        )
        updateSystemAlbum(
            name: allPhotosAlbumName,
            type: .photo,
            ids: photoIDs,
            albums: &prepared.albums
        )

        let albumIDs = Set(prepared.albums.map(\.id))
        prepared.duplicateCheckStates = prepared.duplicateCheckStates?.filter {
            albumIDs.contains($0.key)
        }
        return prepared
    }

    nonisolated static func updateSystemAlbum(
        name: String,
        type: AlbumType,
        ids: Set<UUID>,
        albums: inout [Album]
    ) {
        if let index = albums.firstIndex(where: { $0.name == name }) {
            albums[index].videoIDs = Array(ids)
            albums[index].type = type
        } else {
            albums.insert(
                Album(id: UUID(), name: name, videoIDs: Array(ids), type: type),
                at: 0
            )
        }
    }

    func applyLibraryLoadResult(_ result: LibraryLoadResult) {
        switch result {
        case .failed(let failure):
            // 空のライブラリで初期化も保存もしない．画面に理由と復旧の手段を出して止める．
            libraryLoadFailure = failure
            return
        case .loaded(let container):
            applyLoadedContainer(container)
        case .loadedReadOnly(let container, let schemaVersion):
            applyLoadedContainer(container)
            // 以降の保存をすべて拒否する（読み取り専用）．ゴミ箱の自動削除などの後処理も行わない．
            libraryReadOnlySchemaVersion = schemaVersion
            isLibraryLoaded = true
            return
        case .recovered(let container):
            applyLoadedContainer(container)
        case .empty:
            setupInitialAlbums()
        }

        libraryLoadFailure = nil
        isLibraryLoaded = true
        if case .loaded = result {
            startPostLoadTasks()
        } else {
            saveData()
            startPostLoadTasks()
        }
    }

    func startPostLoadTasks() {
        startMissingSymlinkRepair()
        startAutomaticDuplicateChecks(
            initialDelayNanoseconds: Self.duplicateCheckStartupDelayNanoseconds
        )
        startStorageSizeAutoRefresh(
            initialDelayNanoseconds: Self.storageRefreshStartupDelayNanoseconds
        )
        startDeferredLibraryMaintenance()
        startInitialLinkedFolderScan()
    }

    func startDeferredLibraryMaintenance() {
        guard startupMaintenanceTask == nil else { return }
        startupMaintenanceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(
                    nanoseconds: Self.maintenanceStartupDelayNanoseconds
                )
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }

            self.purgeExpiredTrash()
            if self.autoCleanupMissingFilesEnabled {
                self.runAutomaticMissingFileCleanup()
            }
            self.reconcileLinkedFoldersFromExistingPaths(
                shouldScheduleScans: false
            )
            self.startupMaintenanceTask = nil
        }
    }

    /// バックアップの世代（新しい順）。起動が正常なたびに 1→2→3 へローテーションされる。
    var backupGenerationURLs: [URL] {
        Self.backupGenerationURLs(for: appRootURL)
    }

    func applyLoadedContainer(_ container: DataContainer) {
        videos = container.videos
        albums = container.albums
        duplicateCheckStates = container.duplicateCheckStates ?? [:]
    }

    /// 選択されたバックアップファイルを整合性チェック・現在の `library.json` 退避のうえで復元し、メモリ状態へ反映する。
    func restoreLibrary(from candidateURL: URL) async throws -> LibraryRestoreOutcome {
        guard !isSecondaryInstance else {
            throw LibraryBackupRestoreError.safetyBackupFailed("読み取り専用の二重起動インスタンスからは復元できません。")
        }
        if isReadyForOperations && isLibraryLoaded && !isLibraryReadOnly {
            flushPendingSave()
        } else {
            pendingSaveTask?.cancel()
            pendingSaveTask = nil
        }

        saveGeneration += 1
        let targetGeneration = saveGeneration
        let dataURL = dataFileURL
        let rootURL = appRootURL

        let outcome: LibraryRestoreOutcome = try await Task.detached(priority: .userInitiated) {
            try LibraryViewModel.saveQueue.sync {
                LibraryViewModel.lastWrittenSaveGeneration = max(
                    LibraryViewModel.lastWrittenSaveGeneration,
                    targetGeneration
                )
                return try LibraryBackupRestoreService.restore(
                    from: candidateURL,
                    dataFileURL: dataURL,
                    appRootURL: rootURL
                )
            }
        }.value

        libraryReadOnlySchemaVersion = nil
        libraryLoadFailure = nil
        librarySaveFailure = nil
        applyLoadedContainer(outcome.container)
        isLibraryLoaded = true
        return outcome
    }
    func setupInitialAlbums() { updateOrCreateSystemAlbum(name: LibraryViewModel.allVideosAlbumName, type: .video, ids: Set(videos.filter { $0.mediaType == .video }.map { $0.id })); updateOrCreateSystemAlbum(name: LibraryViewModel.allPhotosAlbumName, type: .photo, ids: Set(videos.filter { $0.mediaType == .photo }.map { $0.id })) }
    func pruneDuplicateCheckStates() { let albumIDs = Set(albums.map { $0.id }); duplicateCheckStates = duplicateCheckStates.filter { albumIDs.contains($0.key) } }
    func updateOrCreateSystemAlbum(name: String, type: AlbumType, ids: Set<UUID>) { if let index = albums.firstIndex(where: { $0.name == name }) { albums[index].videoIDs = Array(ids); albums[index].type = type } else { albums.insert(Album(id: UUID(), name: name, videoIDs: Array(ids), type: type), at: 0) } }
    nonisolated static func computeFileHash(for url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { handle.closeFile() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 65536)
            if !chunk.isEmpty { hasher.update(data: chunk); return true }
            return false
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
