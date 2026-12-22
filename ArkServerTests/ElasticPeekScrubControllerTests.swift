// ArkServerTests/ElasticPeekScrubControllerTests.swift

import Foundation
import Testing
@testable import ArkServer

struct ElasticPeekScrubInputTests {
    @Test func peekModifierIsOptionAlone() {
        #expect(ElasticPeekScrubInput.isPeekModifierHeld(option: true, command: false, control: false))
        #expect(!ElasticPeekScrubInput.isPeekModifierHeld(option: false, command: false, control: false))
        #expect(!ElasticPeekScrubInput.isPeekModifierHeld(option: true, command: true, control: false))
        #expect(!ElasticPeekScrubInput.isPeekModifierHeld(option: true, command: false, control: true))
    }

    @Test func trackpadSwipeFollowsFingerDirectionRegardlessOfNaturalScrolling() {
        // ナチュラルなスクロール：値の向き＝指の向き。
        #expect(ElasticPeekScrubInput.dragDelta(
            deltaX: 12, deltaY: 1, hasPreciseDeltas: true, isDirectionInverted: true, isMomentum: false
        ) == 12)
        // 従来のスクロール：値の向きは指と逆。
        #expect(ElasticPeekScrubInput.dragDelta(
            deltaX: 12, deltaY: 1, hasPreciseDeltas: true, isDirectionInverted: false, isMomentum: false
        ) == -12)
    }

    @Test func momentumAndVerticalTrackpadSwipesAreIgnored() {
        #expect(ElasticPeekScrubInput.dragDelta(
            deltaX: 30, deltaY: 0, hasPreciseDeltas: true, isDirectionInverted: true, isMomentum: true
        ) == nil)
        #expect(ElasticPeekScrubInput.dragDelta(
            deltaX: 0, deltaY: 20, hasPreciseDeltas: true, isDirectionInverted: true, isMomentum: false
        ) == nil)
    }

    @Test func mouseWheelUsesVerticalLinesScaledToPoints() {
        let delta = ElasticPeekScrubInput.dragDelta(
            deltaX: 0, deltaY: -1, hasPreciseDeltas: false, isDirectionInverted: false, isMomentum: false
        )
        #expect(delta == ElasticPeekScrubInput.pointsPerWheelLine)
    }

    @Test func elasticOffsetIsBoundedAndSigned() {
        #expect(ElasticPeekScrubInput.elasticOffset(forDrag: 0) == 0)
        #expect(ElasticPeekScrubInput.elasticOffset(forDrag: 10_000) <= 56)
        #expect(ElasticPeekScrubInput.elasticOffset(forDrag: -10_000) >= -56)
        #expect(ElasticPeekScrubInput.elasticOffset(forDrag: 100) > 0)
    }
}

@MainActor
struct ElasticPeekScrubControllerTests {
    private func context(anchor: Double = 100, chapters: [Double] = []) -> ElasticPeekScrubContext {
        ElasticPeekScrubContext(
            anchorSeconds: anchor,
            durationSeconds: 600,
            chapterSeconds: chapters,
            asset: nil,
            videoID: UUID()
        )
    }

    @Test func dragMovesPreviewButCommitReturnsTarget() {
        let controller = ElasticPeekScrubController(onChapterCrossed: {})
        controller.begin(context())
        #expect(controller.isPeeking)
        #expect(controller.isPresented)
        #expect(controller.frames.count == 5)

        controller.drag(by: 60)
        controller.drag(by: 60)
        #expect(controller.previewSeconds > 100)
        #expect(controller.anchorSeconds == 100)
        #expect(controller.elasticOffset > 0)

        let preview = controller.previewSeconds
        #expect(controller.commit() == preview)
        #expect(!controller.isPeeking)
        #expect(!controller.isPresented)
        #expect(controller.commit() == nil)
    }

    @Test func snapBackReturnsPreviewToAnchorWithoutTarget() {
        let controller = ElasticPeekScrubController(onChapterCrossed: {})
        controller.begin(context())
        controller.drag(by: -120)
        #expect(controller.previewSeconds < 100)

        controller.snapBack()
        #expect(!controller.isPeeking)
        #expect(controller.previewSeconds == 100)
        #expect(controller.elasticOffset == 0)
        // 確定は返さない（再生位置は動かさない）。
        #expect(controller.commit() == nil)
    }

    @Test func dragAfterEndIsIgnored() {
        let controller = ElasticPeekScrubController(onChapterCrossed: {})
        controller.begin(context())
        controller.cancel()
        controller.drag(by: 200)
        #expect(!controller.isPeeking)
        #expect(!controller.isPresented)
        #expect(controller.frames.isEmpty)
    }

    @Test func fastDragAcrossChapterTriggersHapticOnce() {
        var hapticCount = 0
        let controller = ElasticPeekScrubController(onChapterCrossed: { hapticCount += 1 })
        controller.begin(context(anchor: 100, chapters: [300]))
        // 1 回で 300 秒の境界を飛び越えるほど大きく引いても鳴る。
        controller.drag(by: 400)
        #expect(controller.previewSeconds > 300)
        #expect(hapticCount == 1)
        // 同じ向きに引き続けても，もう鳴らない。
        controller.drag(by: 10)
        #expect(hapticCount == 1)
    }
}
