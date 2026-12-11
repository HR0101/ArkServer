// ArkServer/Features/CreativeAI/CreativePipelineCoordinator.swift

import Foundation

/// クリエイティブパイプラインの非破壊仮想クリップ定義 (#129)。
nonisolated struct VirtualClipDraft: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let sourceVideoID: UUID
    let startSeconds: Double
    let endSeconds: Double
    let label: String
    let score: Double

    var durationSeconds: Double { max(0, endSeconds - startSeconds) }
}

/// シーン抽出 → 仮想クリップ → MV 素材投入を管理する統合パイプライン状態 (#129)。
nonisolated struct CreativePipelineCoordinator: Equatable, Sendable {
    enum Stage: Equatable, Sendable {
        case sceneExtracted(sceneCount: Int)
        case clipsCurated(count: Int)
        case queuedForMusicVideo(totalDurationSeconds: Double)
    }

    private(set) var virtualClips: [VirtualClipDraft] = []
    private(set) var stage: Stage = .sceneExtracted(sceneCount: 0)

    mutating func ingestExtractedScenes(_ scenes: [VirtualClipDraft]) {
        let valid = scenes.filter { $0.endSeconds > $0.startSeconds }
        virtualClips = valid
        stage = .sceneExtracted(sceneCount: valid.count)
    }

    mutating func selectClips(ids: Set<UUID>) -> [VirtualClipDraft] {
        let selected = virtualClips.filter { ids.contains($0.id) }
        virtualClips = selected
        stage = .clipsCurated(count: selected.count)
        return selected
    }

    mutating func prepareMusicVideoAssetQueue() -> [VirtualClipDraft] {
        let ordered = virtualClips.sorted { $0.score > $1.score }
        let total = ordered.reduce(0.0) { $0 + $1.durationSeconds }
        stage = .queuedForMusicVideo(totalDurationSeconds: total)
        return ordered
    }
}
