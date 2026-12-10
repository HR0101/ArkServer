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
        registry.openLoupe(loop3)

        #expect(registry.activeLoupes.contains(where: { $0.id == syncMirror.id }))
        #expect(!registry.activeLoupes.contains(where: { $0.id == loop1.id }))
        #expect(registry.activeLoupes.contains(where: { $0.id == loop2.id }))
        #expect(registry.activeLoupes.contains(where: { $0.id == loop3.id }))
        #expect(syncMirror.isMuted)
    }
}
