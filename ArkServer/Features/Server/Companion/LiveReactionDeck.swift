// ArkServer/Features/Server/Companion/LiveReactionDeck.swift

import Foundation

/// 同じ部屋の人が手元から送る，再生位置つきのリアクション（付箋）(#153)。
nonisolated struct LiveReactionNote: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let videoID: String
    /// 送った人の名前（空なら Mac 側は名前を出さない）。
    let author: String
    /// 送ったときの，Mac の再生位置（秒）。
    let timestampSeconds: Double
    let emoji: String
    let message: String
    /// 受け取った時刻（1970 年からの秒）。
    let createdAt: Double
}

/// `POST /remote/companion/reactions` の本文。
nonisolated struct LiveReactionRequest: Codable, Sendable {
    let emoji: String
    var message: String?
    var author: String?
}

/// 受け取ったリアクションを，再生中の動画ごとに貯める (#153)。
/// 置き場はメモリだけ（アプリを終了すると消える）。
nonisolated struct LiveReactionDeck: Equatable, Sendable {
    /// 選べる絵文字。自由入力にしないのは，Mac の大画面へ何でも出せてしまわないようにするため。
    static let allowedEmoji = ["👍", "😂", "😮", "😢", "❤️", "👏", "🔥", "❓"]
    static let maxMessageLength = 80
    static let maxAuthorLength = 24
    /// 1 本の動画で覚えておく数。超えたら古いものから捨てる。
    static let maxNotes = 300
    /// Mac の画面に浮かべておく秒数。
    static let displaySeconds = 6.0

    private(set) var videoID: String?
    /// 受け取った順。
    private(set) var notes: [LiveReactionNote] = []

    enum AddError: Error, Equatable {
        case unsupportedEmoji
        case noActivePlayback
    }

    /// 前後の空白を除き，改行を空白にして，上限の長さで切る。
    static func sanitized(_ text: String?, maxLength: Int) -> String {
        let flattened = (text ?? "")
            .components(separatedBy: .newlines)
            .joined(separator: " ")
            .filter { !$0.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) } }
            .trimmingCharacters(in: .whitespaces)
        return String(flattened.prefix(maxLength))
    }

    /// 受け取ったリアクションを足す。動画が変わっていたら，前の動画の分は捨ててから足す。
    mutating func add(
        _ request: LiveReactionRequest,
        videoID: String?,
        timestampSeconds: Double,
        now: Double,
        id: UUID = UUID()
    ) -> Result<LiveReactionNote, AddError> {
        guard Self.allowedEmoji.contains(request.emoji) else { return .failure(.unsupportedEmoji) }
        guard let videoID else { return .failure(.noActivePlayback) }
        resetIfVideoChanged(to: videoID)
        let note = LiveReactionNote(
            id: id,
            videoID: videoID,
            author: Self.sanitized(request.author, maxLength: Self.maxAuthorLength),
            timestampSeconds: timestampSeconds.isFinite ? max(0, timestampSeconds) : 0,
            emoji: request.emoji,
            message: Self.sanitized(request.message, maxLength: Self.maxMessageLength),
            createdAt: now
        )
        notes.append(note)
        if notes.count > Self.maxNotes { notes.removeFirst(notes.count - Self.maxNotes) }
        return .success(note)
    }

    /// 動画が変わったら，前の動画のリアクションを捨てる。
    mutating func resetIfVideoChanged(to videoID: String?) {
        guard self.videoID != videoID else { return }
        self.videoID = videoID
        notes.removeAll()
    }

    /// Mac の画面に浮かべておくもの（受け取ってから `displaySeconds` 以内）。新しいものが後ろ。
    func recent(now: Double) -> [LiveReactionNote] {
        notes.filter { now - $0.createdAt < Self.displaySeconds && now >= $0.createdAt - 1 }
    }

    /// 再生位置の順に並べた一覧（タイムラインのマーカー用）。
    var timeline: [LiveReactionNote] {
        notes.sorted { $0.timestampSeconds < $1.timestampSeconds }
    }
}
