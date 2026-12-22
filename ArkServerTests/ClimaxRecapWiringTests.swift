import Foundation
import Testing
@testable import ArkServer

/// シークバーの吸着・あらすじ（#145）とフィルムストリップ（#146）の，画面・ルートが使う計算．
struct ClimaxRecapWiringTests {
    private func scene(start: Double, end: Double, peak: Double, score: Double = 0.8) -> CandidateSegment {
        CandidateSegment(startTime: start, endTime: end, peakTime: peak,
          score: score, audioScore: 0, visualScore: 0, transitionScore: 0,
          reason: [], userLabel: .accepted)
    }

    // MARK: 吸着点

    @Test func anchorsComeFromScenePeaksStartsAndChaptersButNotZero() {
        let anchors = ClimaxAnchorBuilder.anchors(
            scenes: [scene(start: 40, end: 60, peak: 52)],
            chapterSeconds: [0, 30, 90, 200],
            durationSeconds: 120
        )
        #expect(anchors.contains { $0.kind == .climaxPeak && $0.timestamp == 52 })
        #expect(anchors.contains { $0.kind == .sceneBoundary && $0.timestamp == 40 })
        #expect(anchors.contains { $0.timestamp == 30 })
        #expect(!anchors.contains { $0.timestamp == 0 }, "先頭には吸着させない")
        #expect(!anchors.contains { $0.timestamp == 200 }, "動画の長さを超える点は捨てる")
    }

    @Test func climaxWinsOverNearbyChapterAtEqualDistance() {
        let anchors = ClimaxAnchorBuilder.anchors(
            scenes: [scene(start: 10, end: 70, peak: 62, score: 0.9)],
            chapterSeconds: [58],
            durationSeconds: 120
        )
        var engine = MagneticClimaxScrubberEngine(anchors: anchors, snapRadiusSeconds: 3)
        let resolution = engine.resolveScrub(rawSeconds: 60, durationSeconds: 120)
        #expect(resolution.resolvedSeconds == 62)
        #expect(resolution.snappedAnchor?.kind == .climaxPeak)
    }

    @Test func snapRadiusFollowsTrackWidth() {
        #expect(MagneticClimaxScrubberEngine.snapRadiusSeconds(durationSeconds: 600, trackWidth: 600) == 6)
        #expect(MagneticClimaxScrubberEngine.snapRadiusSeconds(durationSeconds: 600, trackWidth: 0) == 0)
        #expect(MagneticClimaxScrubberEngine.snapRadiusSeconds(durationSeconds: .nan, trackWidth: 300) == 0)
    }

    // MARK: あらすじ

    @Test func recapClipsAreCenteredOnPeakAndNeverPassResumePoint() throws {
        let highlights = ClimaxAnchorBuilder.recapHighlights(scenes: [
            scene(start: 20, end: 80, peak: 50),
            scene(start: 110, end: 130, peak: 128),
            scene(start: 300, end: 320, peak: 310),
        ])
        #expect(highlights.first?.startSeconds == 46)
        #expect(highlights.first?.endSeconds == 54)

        let plan = try #require(AutoRecapPlanner.buildPlan(highlights: highlights, lastWatchedPosition: 129))
        #expect(plan.segments.allSatisfy { $0.endSeconds <= 129 })
        #expect(!plan.segments.contains { $0.startSeconds >= 300 })
    }

    @Test func overlappingRecapSegmentsAreMerged() {
        let plan = AutoRecapPlan(
            segments: [
                RecapHighlightSegment(id: UUID(), startSeconds: 50, endSeconds: 58, score: 0.5),
                RecapHighlightSegment(id: UUID(), startSeconds: 10, endSeconds: 18, score: 0.9),
                RecapHighlightSegment(id: UUID(), startSeconds: 54, endSeconds: 62, score: 0.7),
            ],
            resumePositionSeconds: 100,
            totalRecapDuration: 24
        )
        let merged = ClimaxAnchorBuilder.mergingOverlaps(plan)
        #expect(merged.segments.map(\.startSeconds) == [10, 50])
        #expect(merged.segments.map(\.endSeconds) == [18, 62])
        #expect(merged.totalRecapDuration == 20)
        #expect(merged.resumePositionSeconds == 100)
    }

    @Test func sequencerPlaysSegmentsInOrderThenResumes() {
        let first = RecapHighlightSegment(id: UUID(), startSeconds: 10, endSeconds: 18, score: 1)
        let second = RecapHighlightSegment(id: UUID(), startSeconds: 40, endSeconds: 48, score: 1)
        var sequencer = AutoRecapSequencer(plan: AutoRecapPlan(
            segments: [first, second], resumePositionSeconds: 90, totalRecapDuration: 16
        ))
        #expect(sequencer.firstStep == .play(first))
        #expect(sequencer.segmentEnded() == .play(second))
        #expect(sequencer.segmentEnded() == .resume(at: 90))
        #expect(sequencer.segmentEnded() == .resume(at: 90), "終わったあとに呼ばれても続きへ移るだけ")
    }

    @Test func recapIsOfferedOnlyAfterBeingAway() {
        let now = Date(timeIntervalSince1970: 100_000)
        #expect(!ClimaxRecapSettings.shouldOfferRecap(lastWatchedAt: nil, now: now))
        #expect(!ClimaxRecapSettings.shouldOfferRecap(lastWatchedAt: now.addingTimeInterval(-60), now: now))
        #expect(ClimaxRecapSettings.shouldOfferRecap(
            lastWatchedAt: now.addingTimeInterval(-ClimaxRecapSettings.minimumAwaySeconds), now: now))
    }

    // MARK: フィルムストリップ

    @Test func spriteManifestWidensIntervalForLongVideos() {
        let short = TactileScrubberSpriteManifest.forVideo(id: UUID(), durationSeconds: 60, contentVersion: "a")
        #expect(short.spec.intervalSeconds == 2)
        #expect(short.tileCount == 31)
        #expect(short.sheetCount == 1)
        #expect(short.tileTimes(forSheetIndex: 0).last == 60)
        #expect(short.tileTimes(forSheetIndex: 1).isEmpty)

        let long = TactileScrubberSpriteManifest.forVideo(id: UUID(), durationSeconds: 7_200, contentVersion: "a")
        #expect(long.spec.intervalSeconds == 12)
        #expect(long.tileCount <= TactileScrubberSpriteManifest.maximumTileCount + 1)
        #expect(long.tileTimes(forSheetIndex: 1).first == Double(32 * 12))
    }

    @Test func spriteETagChangesWithFileVersion() {
        let id = UUID()
        let before = TactileScrubberSpriteManifest.forVideo(id: id, durationSeconds: 60, contentVersion: "100-1")
        let after = TactileScrubberSpriteManifest.forVideo(id: id, durationSeconds: 60, contentVersion: "100-2")
        #expect(before.eTag(forSheetIndex: 0) != after.eTag(forSheetIndex: 0))
        #expect(ScrubberSpriteAPI.cacheFileName(manifest: before, sheetIndex: 0)
          != ScrubberSpriteAPI.cacheFileName(manifest: after, sheetIndex: 0))
    }

    @Test func sheetIndexAndConditionalRequestParsing() {
        let manifest = TactileScrubberSpriteManifest.forVideo(id: UUID(), durationSeconds: 100, contentVersion: "")
        #expect(manifest.sheetCount == 2)
        #expect(ScrubberSpriteAPI.sheetIndex("1", manifest: manifest) == 1)
        #expect(ScrubberSpriteAPI.sheetIndex("2", manifest: manifest) == nil)
        #expect(ScrubberSpriteAPI.sheetIndex("-1", manifest: manifest) == nil)
        #expect(ScrubberSpriteAPI.sheetIndex(nil, manifest: manifest) == nil)

        let tag = manifest.eTag(forSheetIndex: 0)
        #expect(ScrubberSpriteAPI.isNotModified(ifNoneMatch: tag, eTag: tag))
        #expect(ScrubberSpriteAPI.isNotModified(ifNoneMatch: "\"other\", W/\(tag)", eTag: tag))
        #expect(ScrubberSpriteAPI.isNotModified(ifNoneMatch: "*", eTag: tag))
        #expect(!ScrubberSpriteAPI.isNotModified(ifNoneMatch: "\"other\"", eTag: tag))
        #expect(!ScrubberSpriteAPI.isNotModified(ifNoneMatch: nil, eTag: tag))
    }

    @Test func manifestResponseListsEverySheet() {
        let manifest = TactileScrubberSpriteManifest.forVideo(id: UUID(), durationSeconds: 100, contentVersion: "")
        let response = ScrubberSpriteAPI.response(for: manifest)
        #expect(response.sheets.count == 2)
        #expect(response.sheets[1].startSeconds == 64)
        #expect(response.sheets[1].endSeconds == 100)
        #expect(response.sheets[1].tileCount == 19)
        #expect(response.sheets.reduce(0) { $0 + $1.tileCount } == response.tileCount)
    }
}
