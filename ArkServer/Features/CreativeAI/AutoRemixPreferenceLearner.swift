// ArkServer/Features/CreativeAI/AutoRemixPreferenceLearner.swift

import Foundation

/// ユーザーのローカル視聴シグナル種別 (#135)。
nonisolated enum WatchBehaviorSignalKind: Codable, Equatable, Sendable {
    case repeatedSegment
    case skippedImmediately
    case favorited
}

/// 視聴行動ログ 1 件。
nonisolated struct WatchBehaviorEvent: Codable, Equatable, Sendable {
    let timestampSeconds: Double
    let kind: WatchBehaviorSignalKind
    let weight: Double
}

/// 視聴行動をローカル学習し、時間バジェット内でハイライトリミックスを自動編成する生成器 (#135)。
nonisolated struct AutoRemixPreferenceLearner: Equatable, Sendable {
    private(set) var events: [WatchBehaviorEvent] = []

    mutating func record(_ event: WatchBehaviorEvent) {
        events.append(event)
    }

    /// 候補区間それぞれの好感度スコアを計算し、指定秒数以内に収まる上位順リミックスを生成する。
    func composeAutoRemix(
        candidates: [VirtualClipDraft],
        targetTotalDurationSeconds: Double = 30.0
    ) -> [VirtualClipDraft] {
        let scored: [(clip: VirtualClipDraft, rank: Double)] = candidates.map { clip in
            let nearbySignals = events.filter {
                $0.timestampSeconds >= clip.startSeconds - 2.0 && $0.timestampSeconds <= clip.endSeconds + 2.0
            }
            var boost = 0.0
            for sig in nearbySignals {
                switch sig.kind {
                case .repeatedSegment:
                    boost += 0.45 * sig.weight
                case .favorited:
                    boost += 0.65 * sig.weight
                case .skippedImmediately:
                    boost -= 0.75 * sig.weight
                }
            }
            return (clip, clip.score + boost)
        }

        let ordered = scored.sorted { $0.rank > $1.rank }.map(\.clip)
        var picked: [VirtualClipDraft] = []
        var total = 0.0
        for clip in ordered {
            guard total + clip.durationSeconds <= targetTotalDurationSeconds || picked.isEmpty else { continue }
            picked.append(clip)
            total += clip.durationSeconds
        }
        return picked.sorted { $0.startSeconds < $1.startSeconds }
    }
}
