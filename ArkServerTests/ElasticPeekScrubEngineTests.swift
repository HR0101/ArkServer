// ArkServerTests/ElasticPeekScrubEngineTests.swift

import Testing
@testable import ArkServer

struct ElasticPeekScrubEngineTests {
    @Test func dragScalesSpeedDetectsChapterCrossingAndSupportsSnapBack() {
        var engine = ElasticPeekScrubEngine(
            durationSeconds: 300,
            chapterSeconds: [30, 90, 150, 220]
        )
        engine.beginPeek(at: 88.0)

        let slowStep = engine.updateDrag(dragDeltaX: 42, trackWidth: 420)
        #expect(slowStep.speedMultiplier < 1.0)
        #expect(slowStep.previewSeconds > 88.0)

        let fastStep = engine.updateDrag(dragDeltaX: 420, trackWidth: 420)
        #expect(fastStep.speedMultiplier == 16.0)
        #expect(fastStep.previewSeconds <= 300.0)

        let frames = engine.plannedStripFrames(frameCount: 5)
        #expect(frames.count == 5)
        #expect(frames[2].horizontalOffsetRatio == 0)

        let completion = engine.snapBack()
        #expect(completion == .snappedBack(anchorSeconds: 88.0))
        #expect(engine.phase == .idle)
    }

    @Test func commitReturnsTargetPreviewAndAdvancesGeneration() {
        var engine = ElasticPeekScrubEngine(durationSeconds: 180, chapterSeconds: [60])
        engine.beginPeek(at: 50)
        let gen1 = engine.currentGeneration
        let step = engine.updateDrag(dragDeltaX: 80, trackWidth: 400)
        let gen2 = engine.currentGeneration
        #expect(gen2 > gen1)

        let result = engine.commit()
        #expect(result == .committed(targetSeconds: step.previewSeconds))
        #expect(engine.phase == .idle)
    }

    @Test func chapterCrossingIsDetectedEvenWhenJumpingOverIt() {
        var engine = ElasticPeekScrubEngine(durationSeconds: 600, chapterSeconds: [300])
        engine.beginPeek(at: 100)
        let forward = engine.updateDrag(dragDeltaX: 400, trackWidth: 420)
        #expect(forward.previewSeconds > 300)
        #expect(forward.crossedChapterSeconds == 300)

        // 境界から離れたところで同じ向きに動かしても鳴らさない。
        let further = engine.updateDrag(dragDeltaX: 410, trackWidth: 420)
        #expect(further.crossedChapterSeconds == nil)

        // 引き戻して境界をまた通ったら鳴らす。
        let back = engine.updateDrag(dragDeltaX: 0, trackWidth: 420)
        #expect(back.previewSeconds == 100)
        #expect(back.crossedChapterSeconds == 300)
    }
}
