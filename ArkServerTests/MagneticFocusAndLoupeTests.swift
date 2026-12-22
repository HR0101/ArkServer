// ArkServerTests/MagneticFocusAndLoupeTests.swift

import CoreGraphics
import Foundation
import Testing
@testable import ArkServer

struct MagneticFocusAndLoupeTests {
    @Test func lowConfidenceObservationFallsBackToStaticRectWithoutJumping() {
        let tracker = MagneticFocusTracker(smoothingAlpha: 0.5, minimumConfidence: 0.5)
        tracker.startTracking(normalizedRect: CGRect(x: 0.2, y: 0.2, width: 0.3, height: 0.3))

        let confident = tracker.applyObservation(
            boundingBox: CGRect(x: 0.4, y: 0.4, width: 0.3, height: 0.3),
            confidence: 0.9,
            containerSize: CGSize(width: 1000, height: 600)
        )
        #expect(confident.isTrackingActive)
        #expect(abs(confident.normalizedRect.origin.x - 0.3) < 0.001)

        // 低信頼度時は直前の位置を保ち追尾を抑制する。
        let fallback = tracker.applyObservation(
            boundingBox: CGRect(x: 0.0, y: 0.0, width: 0.1, height: 0.1),
            confidence: 0.2,
            containerSize: CGSize(width: 1000, height: 600)
        )
        #expect(!fallback.isTrackingActive)
        #expect(abs(fallback.normalizedRect.origin.x - 0.3) < 0.001)
    }

    @Test func tearOffLoupeRegistryCapsIndependentLoopsAtTwoAndPreservesSyncMirrors() {
        var registry = TearOffLoupeRegistry(maxIndependentLoops: 2)
        let videoID = UUID()

        let syncMirror = TearOffLoupeSpec(
            sourceVideoID: videoID,
            normalizedCropRect: CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.3),
            mode: .synchronizedMirror
        )
        let loop1 = TearOffLoupeSpec(
            sourceVideoID: videoID,
            normalizedCropRect: CGRect(x: 0.2, y: 0.2, width: 0.3, height: 0.3),
            mode: .independentABLoop(startSeconds: 10, endSeconds: 20)
        )
        let loop2 = TearOffLoupeSpec(
            sourceVideoID: videoID,
            normalizedCropRect: CGRect(x: 0.3, y: 0.3, width: 0.3, height: 0.3),
            mode: .independentABLoop(startSeconds: 30, endSeconds: 40)
        )
        let loop3 = TearOffLoupeSpec(
            sourceVideoID: videoID,
            normalizedCropRect: CGRect(x: 0.4, y: 0.4, width: 0.3, height: 0.3),
            mode: .independentABLoop(startSeconds: 50, endSeconds: 60)
        )

        registry.openLoupe(syncMirror)
        registry.openLoupe(loop1)
        registry.openLoupe(loop2)

        let demoted = registry.openLoupe(loop3)

        // 上限を超えた分は、いちばん古い独立ループを閉じずに同期モードへ戻す。
        #expect(demoted == [loop1.id])
        #expect(registry.activeLoupes.count == 4)
        #expect(registry.spec(id: syncMirror.id)?.mode == .synchronizedMirror)
        #expect(registry.spec(id: loop1.id)?.mode == .synchronizedMirror)
        #expect(registry.spec(id: loop2.id)?.mode.isIndependentLoop == true)
        #expect(registry.spec(id: loop3.id)?.mode.isIndependentLoop == true)
        #expect(syncMirror.isMuted)
    }

    @Test func switchingLoupeToLoopDemotesOldestOtherLoopAndKeepsTheSwitchedOne() {
        var registry = TearOffLoupeRegistry(maxIndependentLoops: 2)
        let videoID = UUID()
        let crop = CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.3)
        let first = TearOffLoupeSpec(sourceVideoID: videoID, normalizedCropRect: crop)
        let second = TearOffLoupeSpec(sourceVideoID: videoID, normalizedCropRect: crop)
        let third = TearOffLoupeSpec(sourceVideoID: videoID, normalizedCropRect: crop)
        registry.openLoupe(first)
        registry.openLoupe(second)
        registry.openLoupe(third)
        // 小窓は同期モードで開く。
        #expect(registry.activeLoupes.allSatisfy { $0.mode == .synchronizedMirror })

        let loop = TearOffLoupeMode.independentABLoop(startSeconds: 1, endSeconds: 3)
        #expect(registry.setMode(loop, for: first.id).isEmpty)
        #expect(registry.setMode(loop, for: second.id).isEmpty)
        #expect(registry.setMode(loop, for: third.id) == [first.id])
        #expect(registry.spec(id: first.id)?.mode == .synchronizedMirror)
        #expect(registry.spec(id: third.id)?.mode == loop)

        // 同期へ戻すときは、ほかのルーペに影響しない。
        #expect(registry.setMode(.synchronizedMirror, for: second.id).isEmpty)
        #expect(registry.spec(id: third.id)?.mode == loop)

        registry.closeLoupe(id: third.id)
        #expect(registry.spec(id: third.id) == nil)
        #expect(registry.setMode(loop, for: third.id).isEmpty)
    }
}
