// ArkServerTests/OfflineSyncAndSwipeTriageTests.swift

import Foundation
import Testing
@testable import ArkServer

struct OfflineSyncAndSwipeTriageTests {
    @Test func offlineSyncPlannerComputesDeltaAndEvictsLRUUnderBudget() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let idA = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
        let idB = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
        let idC = UUID(uuidString: "00000000-0000-0000-0000-00000000000C")!
        let removedID = UUID(uuidString: "00000000-0000-0000-0000-00000000000D")!

        let local = [
            OfflineMediaItemRecord(id: idA, title: "A", revision: 1, byteSize: 400, checksumSHA256: "a1", lastAccessedAt: now.addingTimeInterval(-10)),
            OfflineMediaItemRecord(id: idB, title: "B", revision: 1, byteSize: 400, checksumSHA256: "b1", lastAccessedAt: now.addingTimeInterval(-50)),
            OfflineMediaItemRecord(id: removedID, title: "Old", revision: 1, byteSize: 300, checksumSHA256: "old", lastAccessedAt: now.addingTimeInterval(-100))
        ]
        let server = OfflineAlbumPackManifest(
            id: UUID(),
            albumName: "Trip",
            items: [
                OfflineMediaItemRecord(id: idA, title: "A", revision: 2, byteSize: 400, checksumSHA256: "a2", lastAccessedAt: now.addingTimeInterval(-5)),
                OfflineMediaItemRecord(id: idB, title: "B", revision: 1, byteSize: 400, checksumSHA256: "b1", lastAccessedAt: now.addingTimeInterval(-80)),
                OfflineMediaItemRecord(id: idC, title: "C", revision: 1, byteSize: 500, checksumSHA256: "c1", lastAccessedAt: now)
            ],
            storageBudgetBytes: 900
        )

        let delta = OfflineSyncPlanner.computeDelta(localCached: local, serverManifest: server)
        #expect(delta.toDownload.map(\.id) == [idC])
        #expect(delta.toUpdate.map(\.id) == [idA])
        #expect(Set(delta.toEvictOrDeleteIDs) == Set([idB, removedID]))
        #expect(delta.projectedCacheBytes == 900)
    }

    @Test func mobileSwipeTriageSupportsUndoAndBuildsMutationBatch() {
        let id1 = UUID()
        let id2 = UUID()
        let albumID = UUID()
        var engine = MobileSwipeTriageEngine(queueIDs: [id1, id2])

        _ = engine.apply(.trash)
        _ = engine.undo()
        #expect(engine.currentMediaID == id1)
        #expect(engine.remainingCount == 2)

        _ = engine.apply(.favorite)
        _ = engine.apply(.moveToAlbum(albumID))
        #expect(engine.currentMediaID == nil)

        let batch = engine.buildMutationBatch()
        #expect(batch.favoritedIDs == [id1])
        #expect(batch.trashedIDs.isEmpty)
        #expect(batch.albumMoves == [id2: albumID])
    }
}
