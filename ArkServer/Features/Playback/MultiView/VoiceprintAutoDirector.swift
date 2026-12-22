// ArkServer/Features/Playback/MultiView/VoiceprintAutoDirector.swift

import Foundation

/// 10Hz 事前解析による各プレイヤーの声活動フレーム (dB) (#151)。
nonisolated struct VocalEnvelopeFrame: Equatable, Sendable {
    let timestamp: Double
    /// 各プレイヤーの 純粋ボーカル RMS レベル (dB, `-80...0`)。
    let vocalDecibels: [Double]
}

/// オートディレクターの画面切替先レイアウト (#151)。
nonisolated enum AutoDirectorLayout: Equatable, Sendable {
    case single(playerIndex: Int)
    case splitDual(primaryIndex: Int, secondaryIndex: Int)

    /// 大きく映すプレイヤー（2 分割なら番号の小さい順＝画面の左から）。
    var featuredIndices: [Int] {
        switch self {
        case .single(let index):
            return [index]
        case .splitDual(let primary, let secondary):
            return [min(primary, secondary), max(primary, secondary)]
        }
    }

    /// 映す顔ぶれが同じか（2 分割の主・副の入れ替わりは同じとみなす）。
    func showsSamePlayers(as other: AutoDirectorLayout) -> Bool {
        featuredIndices == other.featuredIndices
    }
}

/// 声紋レーダー＋ヒステリシス付きオートディレクターステートマシン (#151)。
///
/// BGM に惑わされない `VoiceSeparationKit` 由来の純粋声エンベロープを用い、
/// マイク被り（クロストーク）を相対 dB 差 + 最小保持時間ヒステリシスで抑止しながら、
/// 単一話者切替および 2 人同時発話時の自動 2 分割を判定する。同時再生の画面（`MultiVideoPlayerView`）が
/// 10Hz で呼び，結果のとおりにタイルを並べ替える。
nonisolated struct VoiceprintAutoDirector: Equatable, Sendable {
    /// 発話とみなす絶対下限 dB。
    let voiceActivityFloorDB: Double
    /// クロストークとみなさず「同時発話」として 2 分割へ遷移する 1位・2位間の最大許容 dB 差。
    let dualOverlapMaxDeltaDB: Double
    /// 切替暴れを防ぐ最小保持時間（秒）。
    let minimumHoldSeconds: Double

    private(set) var currentLayout: AutoDirectorLayout
    private(set) var lastSwitchTimestamp: Double = -.infinity

    init(
        initialPlayerIndex: Int = 0,
        voiceActivityFloorDB: Double = -38.0,
        dualOverlapMaxDeltaDB: Double = 4.5,
        minimumHoldSeconds: Double = 1.2
    ) {
        self.voiceActivityFloorDB = voiceActivityFloorDB
        self.dualOverlapMaxDeltaDB = max(0.5, dualOverlapMaxDeltaDB)
        self.minimumHoldSeconds = max(0, minimumHoldSeconds)
        self.currentLayout = .single(playerIndex: max(0, initialPlayerIndex))
    }

    @discardableResult
    mutating func evaluate(frame: VocalEnvelopeFrame) -> AutoDirectorLayout {
        let levels = frame.vocalDecibels
        guard !levels.isEmpty else { return currentLayout }

        let ranked = levels.enumerated()
            .filter { $0.element >= voiceActivityFloorDB }
            .sorted { $0.element > $1.element }

        guard let top = ranked.first else {
            // 無音時は現状維持（チャタリング防止）。
            return currentLayout
        }

        let targetLayout: AutoDirectorLayout
        if ranked.count >= 2 {
            let second = ranked[1]
            if (top.element - second.element) <= dualOverlapMaxDeltaDB {
                targetLayout = .splitDual(primaryIndex: top.offset, secondaryIndex: second.offset)
            } else {
                // 相対 dB 差が十分大きい場合はマイク被りとみなし主話者 1 人へフォーカス。
                targetLayout = .single(playerIndex: top.offset)
            }
        } else {
            targetLayout = .single(playerIndex: top.offset)
        }

        if lastSwitchTimestamp == -.infinity {
            lastSwitchTimestamp = frame.timestamp
        }

        // 2 分割の 2 人が同じなら，どちらの声が大きいかが入れ替わっただけなので切り替えない
        // （切り替えたことにすると保持時間が数え直しになり，3 人目へ移れなくなる）。
        guard !targetLayout.showsSamePlayers(as: currentLayout) else { return currentLayout }

        if frame.timestamp - lastSwitchTimestamp >= minimumHoldSeconds {
            currentLayout = targetLayout
            lastSwitchTimestamp = frame.timestamp
        }
        return currentLayout
    }
}
