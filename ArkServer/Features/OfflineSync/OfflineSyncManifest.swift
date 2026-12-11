// ArkServer/Features/OfflineSync/OfflineSyncManifest.swift

import Foundation

/// iOS オフラインキャッシュ対象の単一メディア同期レコード (#132)。
nonisolated struct OfflineMediaItemRecord: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let title: String
    let revision: Int
    let byteSize: Int64
    let checksumSHA256: String
    let lastAccessedAt: Date
}

/// 選択アルバム単位のオフライン同期マニフェスト。
nonisolated struct OfflineAlbumPackManifest: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let albumName: String
    let items: [OfflineMediaItemRecord]
    let storageBudgetBytes: Int64
}

/// クライアント端末とサーバー間のオフライン同期差分 (#132)。
nonisolated struct OfflineSyncDelta: Equatable, Sendable {
    let toDownload: [OfflineMediaItemRecord]
    let toUpdate: [OfflineMediaItemRecord]
    let toEvictOrDeleteIDs: [UUID]
    let projectedCacheBytes: Int64
}

/// 端末側ストレージ予算内で差分ダウンロード＆LRU退避計画を計算するプランナー (#132)。
nonisolated enum OfflineSyncPlanner {
    static func computeDelta(
        localCached: [OfflineMediaItemRecord],
        serverManifest: OfflineAlbumPackManifest
    ) -> OfflineSyncDelta {
        let localByID = Dictionary(localCached.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let serverIDs = Set(serverManifest.items.map(\.id))
        let budget = max(0, serverManifest.storageBudgetBytes)

        // サーバー対象外になった項目は削除対象。
        var toDeleteIDs = localCached
            .filter { !serverIDs.contains($0.id) }
            .map(\.id)

        // 最新アクセス順でストレージ予算内に収まるアイテムを選抜。
        let prioritized = serverManifest.items.sorted { lhs, rhs in
            if lhs.lastAccessedAt != rhs.lastAccessedAt {
                return lhs.lastAccessedAt > rhs.lastAccessedAt
            }
            return lhs.revision > rhs.revision
        }

        var retainedIDs = Set<UUID>()
        var totalBytes: Int64 = 0
        for item in prioritized {
            let safeSize = max(0, item.byteSize)
            if totalBytes + safeSize <= budget {
                retainedIDs.insert(item.id)
                totalBytes += safeSize
            }
        }

        // 予算超過で外れた既存ローカルキャッシュは退避対象に含める。
        for local in localCached where serverIDs.contains(local.id) && !retainedIDs.contains(local.id) {
            toDeleteIDs.append(local.id)
        }

        var toDownload: [OfflineMediaItemRecord] = []
        var toUpdate: [OfflineMediaItemRecord] = []
        for item in serverManifest.items where retainedIDs.contains(item.id) {
            if let existing = localByID[item.id] {
                if existing.revision < item.revision || existing.checksumSHA256 != item.checksumSHA256 {
                    toUpdate.append(item)
                }
            } else {
                toDownload.append(item)
            }
        }

        return OfflineSyncDelta(
            toDownload: toDownload,
            toUpdate: toUpdate,
            toEvictOrDeleteIDs: Array(Set(toDeleteIDs)).sorted { $0.uuidString < $1.uuidString },
            projectedCacheBytes: totalBytes
        )
    }
}
