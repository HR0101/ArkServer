// ArkServer/Features/OfflineSync/MobileSwipeTriageEngine.swift

import Foundation

/// モバイル向けスワイプ仕分けアクション (#132)。
nonisolated enum SwipeTriageDecision: Equatable, Codable, Sendable {
    case keep
    case favorite
    case trash
    case moveToAlbum(UUID)
}

/// 1 枚のスワイプ仕分け結果記録（Undo 用に元の位置を保持）。
nonisolated struct SwipeTriageRecord: Equatable, Sendable {
    let mediaID: UUID
    let decision: SwipeTriageDecision
    let timestamp: Date
}

/// 同期バッチ送信用の差分サマリ。
nonisolated struct SwipeTriageMutationBatch: Equatable, Sendable {
    let favoritedIDs: [UUID]
    let trashedIDs: [UUID]
    let albumMoves: [UUID: UUID]
}

/// モバイル特化の高速スワイプ仕分けステートマシン (カード進行・Undo・バッチ集約) (#132)。
nonisolated struct MobileSwipeTriageEngine: Equatable, Sendable {
    let queueIDs: [UUID]
    private(set) var currentIndex: Int = 0
    private(set) var history: [SwipeTriageRecord] = []

    init(queueIDs: [UUID]) {
        self.queueIDs = queueIDs
    }

    var currentMediaID: UUID? {
        guard queueIDs.indices.contains(currentIndex) else { return nil }
        return queueIDs[currentIndex]
    }

    var remainingCount: Int {
        max(0, queueIDs.count - currentIndex)
    }

    @discardableResult
    mutating func apply(_ decision: SwipeTriageDecision, at timestamp: Date = Date()) -> SwipeTriageRecord? {
        guard let mediaID = currentMediaID else { return nil }
        let record = SwipeTriageRecord(mediaID: mediaID, decision: decision, timestamp: timestamp)
        history.append(record)
        currentIndex += 1
        return record
    }

    @discardableResult
    mutating func undo() -> SwipeTriageRecord? {
        guard let last = history.popLast() else { return nil }
        currentIndex = max(0, currentIndex - 1)
        return last
    }

    /// 未送信のスワイプ操作履歴を WebSync/API 向けの冪等バッチへ畳み込む。
    func buildMutationBatch() -> SwipeTriageMutationBatch {
        var latestByID: [UUID: SwipeTriageDecision] = [:]
        for record in history {
            latestByID[record.mediaID] = record.decision
        }

        var favorites: [UUID] = []
        var trashed: [UUID] = []
        var moves: [UUID: UUID] = [:]
        for (id, decision) in latestByID {
            switch decision {
            case .keep:
                break
            case .favorite:
                favorites.append(id)
            case .trash:
                trashed.append(id)
            case .moveToAlbum(let targetAlbumID):
                moves[id] = targetAlbumID
            }
        }
        return SwipeTriageMutationBatch(
            favoritedIDs: favorites.sorted { $0.uuidString < $1.uuidString },
            trashedIDs: trashed.sorted { $0.uuidString < $1.uuidString },
            albumMoves: moves
        )
    }
}
