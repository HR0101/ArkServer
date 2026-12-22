// ArkServer/Features/Playback/ClimaxRecap/MagneticClimaxScrubberEngine.swift

import Foundation

/// シークバー上の吸着アンカー種別 (#145)。
nonisolated enum MagneticAnchorKind: String, Codable, Equatable, Sendable {
    case sceneBoundary
    case climaxPeak
}

/// シークバー上の吸着アンカー点。
nonisolated struct MagneticSnapAnchor: Equatable, Identifiable, Sendable {
    let id: UUID
    let timestamp: Double
    let kind: MagneticAnchorKind
    let score: Double

    init(
        id: UUID = UUID(),
        timestamp: Double,
        kind: MagneticAnchorKind,
        score: Double = 1.0
    ) {
        self.id = id
        self.timestamp = max(0, timestamp)
        self.kind = kind
        self.score = score
    }
}

/// スクラブ結果（吸着後時刻と触覚発火フラグ）。
nonisolated struct MagneticSnapResolution: Equatable, Sendable {
    let resolvedSeconds: Double
    let snappedAnchor: MagneticSnapAnchor?
    let shouldTriggerHaptic: Bool
}

/// クライマックス頂点・シーン境界への触覚スナップを解決するエンジン (#145)。
nonisolated struct MagneticClimaxScrubberEngine: Equatable, Sendable {
    let anchors: [MagneticSnapAnchor]
    let snapRadiusSeconds: Double
    private(set) var lastSnappedAnchorID: UUID?

    init(anchors: [MagneticSnapAnchor], snapRadiusSeconds: Double = 2.5) {
        self.anchors = anchors
            .filter { $0.timestamp.isFinite && $0.timestamp >= 0 }
            .sorted { $0.timestamp < $1.timestamp }
        self.snapRadiusSeconds = max(snapRadiusSeconds, 0.1)
    }

    mutating func resolveScrub(rawSeconds: Double, durationSeconds: Double) -> MagneticSnapResolution {
        let clamped = min(max(rawSeconds.isFinite ? rawSeconds : 0, 0), max(durationSeconds, 0))
        let candidates = anchors.filter { abs($0.timestamp - clamped) <= snapRadiusSeconds }
        guard let best = candidates.max(by: { lhs, rhs in
            if abs(lhs.timestamp - clamped) != abs(rhs.timestamp - clamped) {
                return abs(lhs.timestamp - clamped) > abs(rhs.timestamp - clamped)
            }
            return lhs.score < rhs.score
        }) else {
            lastSnappedAnchorID = nil
            return MagneticSnapResolution(
                resolvedSeconds: clamped,
                snappedAnchor: nil,
                shouldTriggerHaptic: false
            )
        }

        let isNewSnap = lastSnappedAnchorID != best.id
        lastSnappedAnchorID = best.id
        return MagneticSnapResolution(
            resolvedSeconds: best.timestamp,
            snappedAnchor: best,
            shouldTriggerHaptic: isNewSnap
        )
    }
}

/// 途中再開時の「前回までのあらすじ」非破壊ダイジェスト区間 (#145)。
nonisolated struct RecapHighlightSegment: Equatable, Identifiable, Sendable {
    let id: UUID
    let startSeconds: Double
    let endSeconds: Double
    let score: Double

    var duration: Double { max(0, endSeconds - startSeconds) }
}

/// 前回までのあらすじ構成計画（ネタバレ防止のため全区間 `endSeconds <= lastWatchedPosition` を厳守）。
nonisolated struct AutoRecapPlan: Equatable, Sendable {
    let segments: [RecapHighlightSegment]
    let resumePositionSeconds: Double
    let totalRecapDuration: Double
}

/// 前回視聴位置より前の見どころだけを 15〜30 秒に編成するプランナー (#145)。
nonisolated enum AutoRecapPlanner {
    static func buildPlan(
        highlights: [RecapHighlightSegment],
        lastWatchedPosition: Double,
        targetRecapDuration: Double = 22.0,
        minimumResumeThreshold: Double = 60.0
    ) -> AutoRecapPlan? {
        guard lastWatchedPosition.isFinite, lastWatchedPosition >= minimumResumeThreshold else {
            return nil
        }

        // ネタバレ防止: endSeconds <= lastWatchedPosition となる区間のみ許可し、はみ出すものは切り詰める。
        let safeCandidates: [RecapHighlightSegment] = highlights.compactMap { seg in
            guard seg.startSeconds.isFinite, seg.endSeconds.isFinite else { return nil }
            let clampedStart = max(0, seg.startSeconds)
            let clampedEnd = min(seg.endSeconds, lastWatchedPosition)
            guard clampedEnd - clampedStart >= 2.0 else { return nil }
            return RecapHighlightSegment(
                id: seg.id,
                startSeconds: clampedStart,
                endSeconds: clampedEnd,
                score: seg.score
            )
        }

        guard !safeCandidates.isEmpty else { return nil }

        let budget = min(max(targetRecapDuration, 15.0), 30.0)
        let prioritized = safeCandidates.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.startSeconds < $1.startSeconds
        }

        var chosen: [RecapHighlightSegment] = []
        var accumulated = 0.0
        for candidate in prioritized {
            if accumulated >= budget { break }
            let remaining = budget - accumulated
            if candidate.duration <= remaining {
                chosen.append(candidate)
                accumulated += candidate.duration
            } else if remaining >= 2.5 {
                chosen.append(
                    RecapHighlightSegment(
                        id: candidate.id,
                        startSeconds: candidate.startSeconds,
                        endSeconds: candidate.startSeconds + remaining,
                        score: candidate.score
                    )
                )
                accumulated += remaining
            }
        }

        guard !chosen.isEmpty else { return nil }
        let chronological = chosen.sorted { $0.startSeconds < $1.startSeconds }
        return AutoRecapPlan(
            segments: chronological,
            resumePositionSeconds: lastWatchedPosition,
            totalRecapDuration: accumulated
        )
    }
}

extension MagneticClimaxScrubberEngine {
    /// 吸着させる範囲（シークバー上のポイント数）。動画の長さによらず，指先の感覚で同じ幅にする。
    static let snapRadiusPoints = 6.0

    /// シークバーの幅と動画の長さから，吸着させる範囲を秒で求める。幅が分からないときは 0（吸着しない）。
    static func snapRadiusSeconds(durationSeconds: Double, trackWidth: Double) -> Double {
        guard durationSeconds.isFinite, durationSeconds > 0, trackWidth.isFinite, trackWidth > 0 else { return 0 }
        return durationSeconds * snapRadiusPoints / trackWidth
    }
}
