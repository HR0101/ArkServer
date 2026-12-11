// ArkServerTests/CreativeAIPipelineTests.swift

import Foundation
import Testing
@testable import ArkServer

struct CreativeAIPipelineTests {
    @Test func creativePipelineTransitionsFromScenesToCuratedMVQueue() {
        let videoID = UUID()
        let clip1 = VirtualClipDraft(id: UUID(), sourceVideoID: videoID, startSeconds: 10, endSeconds: 18, label: "Chorus", score: 0.9)
        let clip2 = VirtualClipDraft(id: UUID(), sourceVideoID: videoID, startSeconds: 30, endSeconds: 36, label: "Solo", score: 0.75)

        var coordinator = CreativePipelineCoordinator()
        coordinator.ingestExtractedScenes([clip1, clip2])
        #expect(coordinator.stage == .sceneExtracted(sceneCount: 2))

        _ = coordinator.selectClips(ids: [clip1.id])
        let queue = coordinator.prepareMusicVideoAssetQueue()
        #expect(queue == [clip1])
        #expect(coordinator.stage == .queuedForMusicVideo(totalDurationSeconds: 8))
    }

    @Test func semanticSearchAndAutoRemixLearnerRankPreferredScenesHighest() {
        let vid = UUID()
        let docA = SemanticSceneDocument(id: UUID(), videoID: vid, timestampSeconds: 42, embedding: [1.0, 0.0, 0.0], tags: ["guitar", "solo"])
        let docB = SemanticSceneDocument(id: UUID(), videoID: vid, timestampSeconds: 90, embedding: [0.0, 1.0, 0.0], tags: ["crowd"])

        var index = SceneSemanticSearchIndex()
        index.upsert(docA)
        index.upsert(docB)

        let hits = index.search(queryEmbedding: [0.98, 0.05, 0.0], keywords: ["solo"])
        #expect(hits.first?.document.id == docA.id)

        let clipA = VirtualClipDraft(id: UUID(), sourceVideoID: vid, startSeconds: 10, endSeconds: 20, label: "Repeated", score: 0.5)
        let clipB = VirtualClipDraft(id: UUID(), sourceVideoID: vid, startSeconds: 50, endSeconds: 60, label: "Skipped", score: 0.7)

        var learner = AutoRemixPreferenceLearner()
        learner.record(WatchBehaviorEvent(timestampSeconds: 14, kind: .repeatedSegment, weight: 1.0))
        learner.record(WatchBehaviorEvent(timestampSeconds: 15, kind: .favorited, weight: 1.0))
        learner.record(WatchBehaviorEvent(timestampSeconds: 54, kind: .skippedImmediately, weight: 1.0))

        let remix = learner.composeAutoRemix(candidates: [clipA, clipB], targetTotalDurationSeconds: 12)
        #expect(remix == [clipA])
    }
}
