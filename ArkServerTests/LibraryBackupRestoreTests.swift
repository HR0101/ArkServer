import Foundation
import Testing
@testable import ArkServer

@Suite(.serialized)
struct LibraryBackupRestoreTests {
    private func makeRoot() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LibraryBackupRestoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeVideo(_ name: String, mediaType: MediaType = .video, inTrash: Bool = false) -> VideoItem {
        VideoItem(
            id: UUID(),
            originalFilename: name,
            internalFilename: "\(UUID().uuidString).mp4",
            duration: 10.0,
            importDate: Date(),
            creationDate: nil,
            fileHash: "hash-\(name)",
            mediaType: mediaType,
            externalFilePath: nil,
            isInTrash: inTrash
        )
    }

    private func writeContainer(
        videos: [VideoItem],
        albums: [Album],
        schemaVersion: Int? = LibraryViewModel.librarySchemaVersion,
        to url: URL
    ) throws {
        let container = DataContainer(
            videos: videos,
            albums: albums,
            duplicateCheckStates: nil,
            schemaVersion: schemaVersion
        )
        let data = try JSONEncoder().encode(container)
        try data.write(to: url, options: .atomic)
    }

    @Test
    func discoverCandidatesClassifiesValidCorruptedAndNewerSchemaBackups() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let v1 = makeVideo("clip1.mp4", mediaType: .video)
        let p1 = makeVideo("photo1.jpg", mediaType: .photo)
        let album = Album(id: UUID(), name: "Favorites Backup", videoIDs: [v1.id, p1.id], type: .video)

        let gen1 = root.appendingPathComponent("library.backup.json")
        let gen2 = root.appendingPathComponent("library.backup.2.json")
        let gen3 = root.appendingPathComponent("library.backup.3.json")
        let preRestore = root.appendingPathComponent("library.pre-restore-20261211-000001-abcd.json")

        try writeContainer(videos: [v1, p1], albums: [album], to: gen1)
        try Data("{ invalid json".utf8).write(to: gen2)
        try writeContainer(
            videos: [v1],
            albums: [album],
            schemaVersion: LibraryViewModel.librarySchemaVersion + 5,
            to: gen3
        )
        try writeContainer(videos: [v1], albums: [], to: preRestore)

        let candidates = LibraryBackupRestoreService.discoverCandidates(in: root)
        #expect(candidates.count == 4)

        let c1 = try #require(candidates.first { $0.fileName == "library.backup.json" })
        #expect(c1.status == .valid(.init(
            videoCount: 1,
            photoCount: 1,
            trashedCount: 0,
            albumCount: 1,
            userAlbumCount: 1,
            schemaVersion: LibraryViewModel.librarySchemaVersion
        )))

        let c2 = try #require(candidates.first { $0.fileName == "library.backup.2.json" })
        if case .unreadable = c2.status {
            // Expected
        } else {
            Issue.record("Expected .unreadable for corrupted gen2, got \(c2.status)")
        }

        let c3 = try #require(candidates.first { $0.fileName == "library.backup.3.json" })
        #expect(c3.status == .newerSchema(version: LibraryViewModel.librarySchemaVersion + 5))

        let cPre = try #require(candidates.first { $0.fileName == preRestore.lastPathComponent })
        #expect(cPre.status.isRestorable)
    }

    @Test
    func diffCalculatesExactMediaAndAlbumDeltas() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let shared = makeVideo("shared.mp4", mediaType: .video)
        let currentOnly = makeVideo("current.mp4", mediaType: .video)
        let backupOnlyVideo = makeVideo("old.mp4", mediaType: .video)
        let backupOnlyPhoto = makeVideo("old.jpg", mediaType: .photo)

        let album1 = Album(id: UUID(), name: "A", videoIDs: [shared.id], type: .video)
        let album2 = Album(id: UUID(), name: "B", videoIDs: [backupOnlyVideo.id], type: .video)

        let backupURL = root.appendingPathComponent("library.backup.json")
        try writeContainer(
            videos: [shared, backupOnlyVideo, backupOnlyPhoto],
            albums: [album1, album2],
            to: backupURL
        )

        let diff = try #require(
            LibraryBackupRestoreService.diff(
                currentVideos: [shared, currentOnly],
                currentAlbums: [album1],
                candidateURL: backupURL
            )
        )

        #expect(diff.currentVideoCount == 2)
        #expect(diff.backupVideoCount == 2)
        #expect(diff.currentPhotoCount == 0)
        #expect(diff.backupPhotoCount == 1)
        #expect(diff.currentAlbumCount == 1)
        #expect(diff.backupAlbumCount == 2)
        #expect(diff.videoDelta == 0)
        #expect(diff.photoDelta == 1)
        #expect(diff.albumDelta == 1)
        #expect(diff.restoredMediaCount == 2)
        #expect(diff.removedMediaCount == 1)
    }

    @Test
    func restoreCreatesSafetyBackupAndSupportsRollback() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let dataURL = root.appendingPathComponent("library.json")
        let backupURL = root.appendingPathComponent("library.backup.json")

        let currentVideo = makeVideo("current.mp4")
        let backupVideo = makeVideo("restored.mp4")

        try writeContainer(videos: [currentVideo], albums: [], to: dataURL)
        try writeContainer(videos: [backupVideo], albums: [], to: backupURL)

        let originalBytes = try Data(contentsOf: dataURL)
        let backupBytes = try Data(contentsOf: backupURL)

        let outcome = try LibraryBackupRestoreService.restore(
            from: backupURL,
            dataFileURL: dataURL,
            appRootURL: root
        )

        #expect(try Data(contentsOf: dataURL) == backupBytes)
        let safetyURL = try #require(outcome.safetyBackupURL)
        #expect(try Data(contentsOf: safetyURL) == originalBytes)
        #expect(outcome.container.videos.map(\.id) == [backupVideo.id])

        // 退避されたセーフティバックアップを指定して再復元すると元の状態へロールバックできる。
        let rollbackOutcome = try LibraryBackupRestoreService.restore(
            from: safetyURL,
            dataFileURL: dataURL,
            appRootURL: root
        )
        #expect(try Data(contentsOf: dataURL) == originalBytes)
        #expect(rollbackOutcome.container.videos.map(\.id) == [currentVideo.id])
    }

    @Test
    func restoreRejectsCorruptedOrNewerSchemaWithoutTouchingCurrentLibrary() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let dataURL = root.appendingPathComponent("library.json")
        let corruptedURL = root.appendingPathComponent("library.backup.2.json")
        let futureURL = root.appendingPathComponent("library.backup.3.json")

        let existingVideo = makeVideo("keep.mp4")
        try writeContainer(videos: [existingVideo], albums: [], to: dataURL)
        let expectedBytes = try Data(contentsOf: dataURL)

        try Data("not-json".utf8).write(to: corruptedURL)
        try writeContainer(
            videos: [],
            albums: [],
            schemaVersion: LibraryViewModel.librarySchemaVersion + 10,
            to: futureURL
        )

        #expect(throws: LibraryBackupRestoreError.self) {
            try LibraryBackupRestoreService.restore(
                from: corruptedURL,
                dataFileURL: dataURL,
                appRootURL: root
            )
        }
        #expect(try Data(contentsOf: dataURL) == expectedBytes)

        #expect(throws: LibraryBackupRestoreError.newerSchemaVersion(
            found: LibraryViewModel.librarySchemaVersion + 10,
            supported: LibraryViewModel.librarySchemaVersion
        )) {
            try LibraryBackupRestoreService.restore(
                from: futureURL,
                dataFileURL: dataURL,
                appRootURL: root
            )
        }
        #expect(try Data(contentsOf: dataURL) == expectedBytes)
    }
}
