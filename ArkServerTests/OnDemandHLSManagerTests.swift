// ArkServerTests/OnDemandHLSManagerTests.swift

import Foundation
import Testing
@testable import ArkServer

struct OnDemandHLSManagerTests {
    @Test func generatesFMP4MasterAndMediaPlaylists() async {
        let manager = OnDemandHLSManager(segmentDurationSeconds: 4.0)
        let mediaID = UUID(uuidString: "00000000-0000-0000-0000-000000000131")!

        let master = manager.masterPlaylist(mediaID: mediaID)
        #expect(master.contains("#EXT-X-VERSION:7"))
        #expect(master.contains("RESOLUTION=1920x1080"))
        #expect(master.contains("/api/hls/\(mediaID.uuidString)/720p/playlist.m3u8"))

        let media = manager.mediaPlaylist(mediaID: mediaID, variant: "720p", totalDurationSeconds: 10.0)
        #expect(media.contains("#EXT-X-MAP:URI=\"/api/hls/\(mediaID.uuidString)/720p/init.mp4\""))
        #expect(media.contains("seg_0.m4s"))
        #expect(media.contains("seg_2.m4s"))
        #expect(media.contains("#EXT-X-ENDLIST"))
    }

    @Test func coalescesConcurrentRequestsAndEnforcesLRUCacheBudget() async throws {
        let manager = OnDemandHLSManager(segmentDurationSeconds: 4.0, maxCachedBytes: 12)
        let mediaID = UUID()
        let key0 = HLSSegmentKey(mediaID: mediaID, variantLabel: "720p", segmentIndex: 0)
        let key1 = HLSSegmentKey(mediaID: mediaID, variantLabel: "720p", segmentIndex: 1)

        actor Counter {
            var count = 0
            func inc() { count += 1 }
        }
        let counter = Counter()

        async let reqA = manager.fetchOrGenerateSegment(key: key0) {
            await counter.inc()
            try await Task.sleep(nanoseconds: 20_000_000)
            return Data(repeating: 0xAA, count: 8)
        }
        async let reqB = manager.fetchOrGenerateSegment(key: key0) {
            await counter.inc()
            try await Task.sleep(nanoseconds: 20_000_000)
            return Data(repeating: 0xAA, count: 8)
        }

        let (a, b) = try await (reqA, reqB)
        #expect(a == b)
        #expect(await counter.count == 1)

        // 8 + 8 = 16 > 12 bytes なので最古 (key0) が押し出される。
        _ = try await manager.fetchOrGenerateSegment(key: key1) {
            Data(repeating: 0xBB, count: 8)
        }
        #expect(await manager.cachedSegmentCount == 1)
    }
}
