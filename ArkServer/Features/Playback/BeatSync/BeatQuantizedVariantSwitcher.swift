// ArkServer/Features/Playback/BeatSync/BeatQuantizedVariantSwitcher.swift

import Foundation

/// クオンタイズ境界種別 (#140)。
nonisolated enum BeatQuantizeGranularity: Equatable, Sendable {
    case nextBeat
    case nextDownbeat(beatsPerBar: Int)
}

/// 予約済みバリアント切替リクエスト。
nonisolated struct ScheduledVariantSwitch: Equatable, Sendable {
    let targetVariantIndex: Int
    let scheduledAtSeconds: Double
    let vocalLockedReferenceIndex: Int
    let crossfadeMilliseconds: Int
}

/// ビート同期・ボーカルロックバリアント切替エンジン＋LRUプリロール枠管理 (#140)。
nonisolated struct BeatQuantizedVariantSwitcher: Equatable, Sendable {
    let beatTimestamps: [Double]
    let maxPrerollDecoders: Int
    let referenceVocalIndex: Int

    private(set) var activeVariantIndex: Int
    private(set) var isVocalLockEnabled: Bool
    private(set) var pendingSwitch: ScheduledVariantSwitch?
    /// 最近使った順に並べた LRU プリロール枠（末尾が最新）。
    private(set) var prerollLRUOrder: [Int]

    init(
        beatTimestamps: [Double],
        initialVariantIndex: Int = 0,
        referenceVocalIndex: Int = 0,
        isVocalLockEnabled: Bool = true,
        maxPrerollDecoders: Int = 4
    ) {
        self.beatTimestamps = beatTimestamps.filter { $0.isFinite && $0 >= 0 }.sorted()
        self.activeVariantIndex = max(0, initialVariantIndex)
        self.referenceVocalIndex = max(0, referenceVocalIndex)
        self.isVocalLockEnabled = isVocalLockEnabled
        self.maxPrerollDecoders = min(max(maxPrerollDecoders, 2), 4)
        self.prerollLRUOrder = [max(0, initialVariantIndex)]
        if referenceVocalIndex != initialVariantIndex {
            touchPreroll(variantIndex: referenceVocalIndex)
        }
    }

    mutating func setVocalLock(_ enabled: Bool) {
        isVocalLockEnabled = enabled
    }

    /// プリロール枠を LRU 規則で更新する（VideoToolbox デコーダ上限対策として 3〜4 本以内に制限）。
    mutating func touchPreroll(variantIndex: Int) {
        let clamped = max(0, variantIndex)
        prerollLRUOrder.removeAll { $0 == clamped }
        prerollLRUOrder.append(clamped)
        while prerollLRUOrder.count > maxPrerollDecoders {
            if let evictIdx = prerollLRUOrder.firstIndex(where: { $0 != referenceVocalIndex && $0 != activeVariantIndex }) {
                prerollLRUOrder.remove(at: evictIdx)
            } else {
                prerollLRUOrder.removeFirst()
            }
        }
    }

    /// 現在時刻から次拍／次の小節頭を探索して切替を予約する。
    mutating func requestSwitch(
        to variantIndex: Int,
        at currentSeconds: Double,
        granularity: BeatQuantizeGranularity = .nextBeat,
        crossfadeMilliseconds: Int = 10
    ) -> ScheduledVariantSwitch {
        let target = max(0, variantIndex)
        touchPreroll(variantIndex: target)

        let scheduledTime: Double
        switch granularity {
        case .nextBeat:
            scheduledTime = beatTimestamps.first(where: { $0 > currentSeconds + 0.015 }) ?? currentSeconds
        case .nextDownbeat(let beatsPerBar):
            let step = max(1, beatsPerBar)
            let downbeats = beatTimestamps.enumerated()
                .filter { $0.offset % step == 0 }
                .map(\.element)
            scheduledTime = downbeats.first(where: { $0 > currentSeconds + 0.015 })
                ?? beatTimestamps.first(where: { $0 > currentSeconds + 0.015 })
                ?? currentSeconds
        }

        let vocalOwner = isVocalLockEnabled ? referenceVocalIndex : target
        let scheduled = ScheduledVariantSwitch(
            targetVariantIndex: target,
            scheduledAtSeconds: scheduledTime,
            vocalLockedReferenceIndex: vocalOwner,
            crossfadeMilliseconds: min(max(crossfadeMilliseconds, 5), 15)
        )
        pendingSwitch = scheduled
        return scheduled
    }

    /// 境界オブザーバ発火時に切替を確定する。
    @discardableResult
    mutating func advance(to playbackSeconds: Double) -> Int {
        guard let pending = pendingSwitch, playbackSeconds + 0.005 >= pending.scheduledAtSeconds else {
            return activeVariantIndex
        }
        activeVariantIndex = pending.targetVariantIndex
        pendingSwitch = nil
        touchPreroll(variantIndex: activeVariantIndex)
        return activeVariantIndex
    }
}
