// ArkServer/Features/Server/HLS/HLSSegmentCacheLedger.swift

import Foundation

/// HLS のセグメントのキャッシュの帳簿（#131）．ファイルには触らず，どれを消すかだけを決める．
/// 合計が上限を超えたら，最後に使ってから長いものから消す（LRU）．
/// 初期化セグメント（`init.mp4`）は 1 KB 程度で，消すと再生中のプレイヤーが読み直せなくなるので，数に入れず消さない．
nonisolated struct HLSSegmentCacheLedger: Sendable {
    let maxBytes: Int
    private(set) var totalBytes = 0
    private var entries: [String: Entry] = [:]
    private var clock: UInt64 = 0

    private nonisolated struct Entry: Sendable {
        var bytes: Int
        var lastUse: UInt64
    }

    init(maxBytes: Int) {
        self.maxBytes = max(1, maxBytes)
    }

    var count: Int { entries.count }

    func contains(_ path: String) -> Bool { entries[path] != nil }

    /// 書いたファイルを記録し，上限を超えた分の消すべきパスを返す（いま書いたものは消さない）．
    mutating func record(_ path: String, bytes: Int) -> [String] {
        if let old = entries[path] { totalBytes -= old.bytes }
        clock += 1
        entries[path] = Entry(bytes: max(0, bytes), lastUse: clock)
        totalBytes += max(0, bytes)

        var evicted: [String] = []
        if totalBytes > maxBytes {
            let oldestFirst = entries.filter { $0.key != path }.sorted { $0.value.lastUse < $1.value.lastUse }
            for (victim, entry) in oldestFirst {
                guard totalBytes > maxBytes else { break }
                entries.removeValue(forKey: victim)
                totalBytes -= entry.bytes
                evicted.append(victim)
            }
        }
        return evicted
    }

    /// 配信したファイルを「最近使った」にする．
    mutating func touch(_ path: String) {
        guard entries[path] != nil else { return }
        clock += 1
        entries[path]?.lastUse = clock
    }

    /// 外から消えたファイルを帳簿から外す．
    mutating func remove(_ path: String) {
        if let old = entries.removeValue(forKey: path) { totalBytes -= old.bytes }
    }
}
