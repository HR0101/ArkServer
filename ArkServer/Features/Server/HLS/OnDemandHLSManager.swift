// ArkServer/Features/Server/HLS/OnDemandHLSManager.swift

import Foundation

/// ABR (Adaptive Bitrate) バリアントプロファイル (#131)。
nonisolated struct HLSVariantProfile: Equatable, Hashable, Sendable {
    let label: String
    let width: Int
    let height: Int
    let bandwidthBitsPerSecond: Int
    let codecs: String

    static let defaultLadder: [HLSVariantProfile] = [
        HLSVariantProfile(label: "1080p", width: 1920, height: 1080, bandwidthBitsPerSecond: 6_000_000, codecs: "avc1.640028,mp4a.40.2"),
        HLSVariantProfile(label: "720p", width: 1280, height: 720, bandwidthBitsPerSecond: 2_800_000, codecs: "avc1.4d401f,mp4a.40.2"),
        HLSVariantProfile(label: "480p", width: 854, height: 480, bandwidthBitsPerSecond: 1_200_000, codecs: "avc1.42e01e,mp4a.40.2")
    ]
}

/// オンデマンド fMP4 HLS セグメントキャッシュキー。
nonisolated struct HLSSegmentKey: Hashable, Sendable {
    let mediaID: UUID
    let variantLabel: String
    let segmentIndex: Int
}

/// オンデマンド HLS (fMP4) プレイリスト生成・要求コアレッシング・LRU セグメントキャッシュ (#131)。
actor OnDemandHLSManager {
    struct SegmentEntry: Sendable {
        let data: Data
        let generatedAt: Date
    }

    let segmentDurationSeconds: Double
    let maxCachedBytes: Int

    private var cache: [HLSSegmentKey: SegmentEntry] = [:]
    private var lruOrder: [HLSSegmentKey] = []
    private var currentCachedBytes = 0
    private var inFlightTasks: [HLSSegmentKey: Task<Data, Error>] = [:]

    init(segmentDurationSeconds: Double = 4.0, maxCachedBytes: Int = 64 * 1024 * 1024) {
        self.segmentDurationSeconds = max(1.0, segmentDurationSeconds)
        self.maxCachedBytes = max(1, maxCachedBytes)
    }

    /// バリアントストリームを含む HLS Master Playlist (`#EXT-X-VERSION:7`) を生成する。
    nonisolated func masterPlaylist(
        mediaID: UUID,
        variants: [HLSVariantProfile] = HLSVariantProfile.defaultLadder
    ) -> String {
        var lines = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-INDEPENDENT-SEGMENTS"]
        for variant in variants {
            lines.append(
                "#EXT-X-STREAM-INF:BANDWIDTH=\(variant.bandwidthBitsPerSecond),RESOLUTION=\(variant.width)x\(variant.height),CODECS=\"\(variant.codecs)\""
            )
            lines.append("/api/hls/\(mediaID.uuidString)/\(variant.label)/playlist.m3u8")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// fMP4 用 `#EXT-X-MAP:URI="init.mp4"` を含む Media Playlist を生成する。
    nonisolated func mediaPlaylist(
        mediaID: UUID,
        variant: String,
        totalDurationSeconds: Double
    ) -> String {
        let safeDuration = max(0, totalDurationSeconds)
        let segmentCount = max(1, Int(ceil(safeDuration / segmentDurationSeconds)))
        let targetDuration = Int(ceil(segmentDurationSeconds))

        var lines = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-TARGETDURATION:\(targetDuration)",
            "#EXT-X-PLAYLIST-TYPE:VOD",
            "#EXT-X-MEDIA-SEQUENCE:0",
            "#EXT-X-MAP:URI=\"/api/hls/\(mediaID.uuidString)/\(variant)/init.mp4\""
        ]

        for idx in 0..<segmentCount {
            let start = Double(idx) * segmentDurationSeconds
            let segLen = min(segmentDurationSeconds, max(0.1, safeDuration - start))
            lines.append(String(format: "#EXTINF:%.3f,", segLen))
            lines.append("/api/hls/\(mediaID.uuidString)/\(variant)/seg_\(idx).m4s")
        }
        lines.append("#EXT-X-ENDLIST")
        return lines.joined(separator: "\n") + "\n"
    }

    /// 同時リクエストを 1 回の生成タスクへ合流（コアレッシング）し、LRU キャッシュへ格納して返す。
    func fetchOrGenerateSegment(
        key: HLSSegmentKey,
        producer: @Sendable @escaping () async throws -> Data
    ) async throws -> Data {
        if let hit = cache[key] {
            touchLRU(key)
            return hit.data
        }
        if let existingTask = inFlightTasks[key] {
            return try await existingTask.value
        }

        let task = Task<Data, Error> {
            try await producer()
        }
        inFlightTasks[key] = task
        do {
            let data = try await task.value
            inFlightTasks.removeValue(forKey: key)
            store(data: data, for: key)
            return data
        } catch {
            inFlightTasks.removeValue(forKey: key)
            throw error
        }
    }

    var cachedSegmentCount: Int { cache.count }

    private func store(data: Data, for key: HLSSegmentKey) {
        if let old = cache[key] {
            currentCachedBytes -= old.data.count
        }
        cache[key] = SegmentEntry(data: data, generatedAt: Date())
        currentCachedBytes += data.count
        touchLRU(key)

        while currentCachedBytes > maxCachedBytes, let oldest = lruOrder.first {
            lruOrder.removeFirst()
            if let removed = cache.removeValue(forKey: oldest) {
                currentCachedBytes -= removed.data.count
            }
        }
    }

    private func touchLRU(_ key: HLSSegmentKey) {
        lruOrder.removeAll { $0 == key }
        lruOrder.append(key)
    }
}
