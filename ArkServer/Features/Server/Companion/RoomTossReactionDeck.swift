// ArkServer/Features/Server/Companion/RoomTossReactionDeck.swift

import Foundation

/// タイムスタンプ付きリアルタイム付箋 (#153)。
nonisolated struct LiveReactionNote: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let authorID: String
    let timestampSeconds: Double
    let emoji: String
    let message: String
    let createdAt: Date
}

/// 席を立つ Grab/Toss 再生所有権トランザクション＆リアルタイム付箋エンジン (#153)。
nonisolated struct RoomTossReactionDeck: Equatable, Sendable {
    enum OwnershipTarget: Equatable, Sendable {
        case macHost
        case mobileDevice(deviceID: String)
    }

    private(set) var activePlaybackOwnerID: String = "mac-host"
    private(set) var hostControlLocked: Bool = false
    private(set) var notes: [LiveReactionNote] = []

    mutating func setHostControlLocked(_ locked: Bool) {
        hostControlLocked = locked
    }

    /// スマホ下スワイプ (Grab): 二重再生防止のため所有者 ID を原子的に入れ替える。
    @discardableResult
    mutating func grabPlayback(byDeviceID deviceID: String) -> Bool {
        guard !hostControlLocked, !deviceID.isEmpty else { return false }
        activePlaybackOwnerID = deviceID
        return true
    }

    /// スマホ上スワイプ (Toss): Mac 大画面へ再生所有権を返還する。
    @discardableResult
    mutating func tossBackToMac(fromDeviceID deviceID: String) -> Bool {
        guard activePlaybackOwnerID == deviceID || activePlaybackOwnerID == "mac-host" else {
            return false
        }
        activePlaybackOwnerID = "mac-host"
        return true
    }

    mutating func addReactionNote(
        authorID: String,
        timestampSeconds: Double,
        emoji: String,
        message: String,
        now: Date = Date()
    ) -> LiveReactionNote {
        let note = LiveReactionNote(
            id: UUID(),
            authorID: authorID,
            timestampSeconds: max(0, timestampSeconds),
            emoji: emoji,
            message: message,
            createdAt: now
        )
        notes.append(note)
        notes.sort { $0.timestampSeconds < $1.timestampSeconds }
        return note
    }
}
