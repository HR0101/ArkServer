// ArkServerTests/MagneticClimaxAndTactileScrubberTests.swift

import Foundation
import Testing
@testable import ArkServer

struct MagneticClimaxAndTactileScrubberTests {
    @Test func magneticScrubberSnapsAndFiresHapticOncePerAnchor() {
        let peak = MagneticSnapAnchor(timestamp: 120.0, kind: .climaxPeak, score: 0.95)
        var engine = MagneticClimaxScrubberEngine(anchors: [peak], snapRadiusSeconds: 3.0)

        let first = engine.resolveScrub(rawSeconds: 118.5, durationSeconds: 300)
        #expect(first.resolvedSeconds == 120.0)
        #expect(first.snappedAnchor?.id == peak.id)
        #expect(first.shouldTriggerHaptic)

        let second = engine.resolveScrub(rawSeconds: 119.2, durationSeconds: 300)
        #expect(second.resolvedSeconds == 120.0)
        #expect(!second.shouldTriggerHaptic)

        let outside = engine.resolveScrub(rawSeconds: 130.0, durationSeconds: 300)
        #expect(outside.resolvedSeconds == 130.0)
        #expect(outside.snappedAnchor == nil)
    }

    @Test func autoRecapPlannerStrictlyPreventsSpoilersPastLastWatchedPosition() {
        let lastWatched = 180.0
        let segments = [
            RecapHighlightSegment(id: UUID(), startSeconds: 20, endSeconds: 30, score: 0.8),
            RecapHighlightSegment(id: UUID(), startSeconds: 170, endSeconds: 210, score: 0.95), // 後半ネタバレ境界またぎ
            RecapHighlightSegment(id: UUID(), startSeconds: 220, endSeconds: 240, score: 0.99), // 完全ネタバレ
        ]

        let plan = AutoRecapPlanner.buildPlan(
            highlights: segments,
            lastWatchedPosition: lastWatched,
            targetRecapDuration: 22.0
        )
        #expect(plan != nil)
        #expect(plan?.resumePositionSeconds == lastWatched)
        #expect(plan?.segments.allSatisfy { $0.endSeconds <= lastWatched } == true)
        #expect((plan?.totalRecapDuration ?? 0) <= 22.0 + 0.001)
    }

    @Test func tactileScrubberComputesSpriteCoordinatesETagAndPointerUpSeek() {
        let manifest = TactileScrubberSpriteManifest(
            videoID: UUID(uuidString: "00000000-0000-0000-0000-000000000146")!,
            durationSeconds: 300
        )
        let coord = manifest.tileCoordinate(forSeconds: 67.0) // index 33 -> sheet 1, indexInSheet 1
        #expect(coord.sheetIndex == 1)
        #expect(coord.row == 0)
        #expect(coord.column == 1)
        #expect(manifest.eTag(forSheetIndex: 0) != manifest.eTag(forSheetIndex: 1))

        var gesture = TactileScrubGestureReducer()
        gesture.pointerDown(at: 10)
        #expect(gesture.pointerMove(to: 45) == nil)
        #expect(gesture.pointerUp(at: 48) == 48)
    }
}
