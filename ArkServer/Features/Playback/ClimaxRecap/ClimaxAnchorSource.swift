import Foundation

/// シーン抽出で採用した区間・再生中にストックした場面・章から，
/// シークバーの吸着点と「前回までのあらすじ」の材料を作る (#145)。
nonisolated enum ClimaxAnchorBuilder {
    /// あらすじに使う 1 場面の長さ。盛り上がりの頂点を中心に，この秒数だけ切り出す。
    static let recapClipSeconds = 8.0
    /// 章（10% ごとの区切り）の吸着の強さ。盛り上がりより弱くし，近くに両方あれば盛り上がりを選ぶ。
    static let chapterScore = 0.1

    static func anchors(scenes: [CandidateSegment], chapterSeconds: [Double], durationSeconds: Double) -> [MagneticSnapAnchor] {
        var result: [MagneticSnapAnchor] = []
        for scene in scenes where isUsable(scene) {
            let peak = min(max(scene.peakTime, scene.startTime), scene.endTime)
            result.append(MagneticSnapAnchor(timestamp: peak, kind: .climaxPeak, score: scene.score))
            result.append(MagneticSnapAnchor(timestamp: scene.startTime, kind: .sceneBoundary, score: scene.score * 0.5))
        }
        // 0 秒の章は先頭そのものなので吸着させない（左端へ戻すのを邪魔するだけ）。
        for seconds in chapterSeconds where seconds.isFinite && seconds > 0 {
            result.append(MagneticSnapAnchor(timestamp: seconds, kind: .sceneBoundary, score: chapterScore))
        }
        guard durationSeconds.isFinite, durationSeconds > 0 else { return result }
        return result.filter { $0.timestamp <= durationSeconds }
    }

    static func recapHighlights(scenes: [CandidateSegment]) -> [RecapHighlightSegment] {
        let half = recapClipSeconds / 2
        return scenes.compactMap { scene in
            guard isUsable(scene) else { return nil }
            let peak = min(max(scene.peakTime, scene.startTime), scene.endTime)
            let start = max(scene.startTime, peak - half)
            let end = min(scene.endTime, peak + half)
            guard end > start else { return nil }
            return RecapHighlightSegment(id: scene.id, startSeconds: start, endSeconds: end, score: scene.score)
        }
    }

    /// 重なる区間は 1 つにまとめる（同じ場面を採用とストックの両方で持っていることがある）。
    /// 同じところを 2 回流したり，区間の切り替えで後戻りしたりしないようにする。
    static func mergingOverlaps(_ plan: AutoRecapPlan) -> AutoRecapPlan {
        var merged: [RecapHighlightSegment] = []
        for segment in plan.segments.sorted(by: { $0.startSeconds < $1.startSeconds }) {
            if let last = merged.last, segment.startSeconds <= last.endSeconds {
                merged[merged.count - 1] = RecapHighlightSegment(
                    id: last.id,
                    startSeconds: last.startSeconds,
                    endSeconds: max(last.endSeconds, segment.endSeconds),
                    score: max(last.score, segment.score)
                )
            } else {
                merged.append(segment)
            }
        }
        return AutoRecapPlan(
            segments: merged,
            resumePositionSeconds: plan.resumePositionSeconds,
            totalRecapDuration: merged.reduce(0) { $0 + $1.duration }
        )
    }

    private static func isUsable(_ scene: CandidateSegment) -> Bool {
        scene.startTime.isFinite && scene.endTime.isFinite && scene.peakTime.isFinite
            && scene.startTime >= 0 && scene.endTime > scene.startTime
    }
}

/// いま開いている動画の，採用済みのシーンとストックした場面を読む。
@MainActor
enum ClimaxSceneLoader {
    static func scenes(for url: URL, defaults: UserDefaults = .standard) -> [CandidateSegment] {
        let key = AcceptedSceneStore.sourceKey(url)
        // 読めないときは吸着・あらすじが無いだけにする（保存側のデータには触らない）。
        let accepted = (try? AcceptedSceneStore.load(defaults: defaults))?[key] ?? []
        let stocked = (try? AcceptedSceneStore.load(defaults: defaults, key: HighlightStore.defaultsKey))?[key] ?? []
        return accepted.filter { $0.userLabel == .accepted } + stocked
    }
}
