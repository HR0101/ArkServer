// ArkServer/Features/Playback/BeatSync/BeatQuantizedVariantSwitcher.swift

import Foundation

/// 手で差分を切り替えたとき，どの音楽境界まで待つか (#140)。
nonisolated enum BeatQuantizeGranularity: String, CaseIterable, Equatable, Sendable {
    case nextBeat
    case nextDownbeat

    var displayName: String {
        switch self {
        case .nextBeat: return "次の拍"
        case .nextDownbeat: return "次の小節頭"
        }
    }
}

/// 予約済みの手動切り替え。時刻は差分切り替え再生の共通タイムライン上の秒。
nonisolated struct ScheduledVariantSwitch: Equatable, Sendable {
    let targetVariantIndex: Int
    let scheduledAtSeconds: Double
}

/// 手動の差分切り替えを，押した瞬間ではなく次の拍（または小節頭）まで待たせる (#140)。
///
/// 拍の検出は既存の `VariantBeatAnalyzer` に任せ，ここでは「いつ切り替えるか」の予約だけを持つ。
/// 差分切り替え再生は全部の差分を同時に走らせているので，切り替えは表示（と音）の差し替えだけで済み，
/// 予約した時刻に `advance(to:)` が切り替え先を返したら，その場で反映すればよい。
nonisolated struct BeatQuantizedVariantSwitcher: Equatable, Sendable {
    /// 押した直後の境界は，時計の刻み（0.01秒）では取りこぼすので，これより先の境界だけを見る。
    static let minimumLookahead: Double = 0.015
    /// 予約時刻のわずかに手前でも，次の刻みを待つより今切り替えたほうがずれが小さい。
    static let commitTolerance: Double = 0.005

    private(set) var pendingSwitch: ScheduledVariantSwitch?

    /// `currentSeconds` より後で最初に来る境界の時刻。先に境界が無いときは nil。
    ///
    /// `beatTimes` の先頭は小節の1拍目にそろえてある前提（`VariantBeatAnalyzer` がそう並べ直す）。
    static func boundaryTime(
        after currentSeconds: Double,
        beatTimes: [Double],
        beatsPerBar: Int,
        granularity: BeatQuantizeGranularity
    ) -> Double? {
        let threshold = currentSeconds + minimumLookahead
        switch granularity {
        case .nextBeat:
            return beatTimes.first { $0 > threshold }
        case .nextDownbeat:
            let step = max(1, beatsPerBar)
            var index = 0
            while index < beatTimes.count {
                if beatTimes[index] > threshold { return beatTimes[index] }
                index += step
            }
            // 曲の終わりで次の小節頭が無いときは，次の拍で妥協する。
            return beatTimes.first { $0 > threshold }
        }
    }

    /// 切り替えを予約する。拍が分からない・境界が見つからないときは予約せず nil を返す
    /// （呼び出し側はすぐ切り替える）。
    ///
    /// 待っている間にもう一度押されたら，同じ境界で行き先だけを差し替える。
    /// いま表示中のものを選び直したら，予約を取り消す。
    @discardableResult
    mutating func requestSwitch(
        to target: Int,
        activeIndex: Int,
        at currentSeconds: Double,
        beatGrid: VariantBeatGrid?,
        granularity: BeatQuantizeGranularity
    ) -> ScheduledVariantSwitch? {
        if target == activeIndex {
            pendingSwitch = nil
            return nil
        }
        guard let beatGrid,
              let boundary = Self.boundaryTime(
                after: currentSeconds,
                beatTimes: beatGrid.beatTimes,
                beatsPerBar: beatGrid.beatsPerBar,
                granularity: granularity
              ) else {
            pendingSwitch = nil
            return nil
        }
        let scheduled = ScheduledVariantSwitch(
            targetVariantIndex: target,
            scheduledAtSeconds: boundary
        )
        pendingSwitch = scheduled
        return scheduled
    }

    mutating func cancel() {
        pendingSwitch = nil
    }

    /// 予約時刻に達していれば切り替え先を返して予約を消す。まだなら nil。
    mutating func advance(to playbackSeconds: Double) -> Int? {
        guard let pending = pendingSwitch,
              playbackSeconds + Self.commitTolerance >= pending.scheduledAtSeconds else {
            return nil
        }
        pendingSwitch = nil
        return pending.targetVariantIndex
    }
}

/// 「歌声を維持」（ボーカルロック）のときに，どの差分の音を鳴らすか (#140)。
nonisolated enum VariantVocalLock {
    /// 固定した基準の差分がまだ残っていればその音を，無ければ表示中の差分の音を鳴らす。
    static func audibleIndex(activeIndex: Int, lockedReferenceIndex: Int?, variantCount: Int) -> Int {
        if let lockedReferenceIndex, (0..<variantCount).contains(lockedReferenceIndex) {
            return lockedReferenceIndex
        }
        return activeIndex
    }
}
