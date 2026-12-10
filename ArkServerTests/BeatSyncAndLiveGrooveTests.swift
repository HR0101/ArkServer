// ArkServerTests/BeatSyncAndLiveGrooveTests.swift

import Foundation
import Testing
@testable import ArkServer

struct BeatSyncAndLiveGrooveTests {
    @Test func variantSwitcherQuantizesToNextBeatAndPreservesVocalLockAndLRUBudget() {
        var switcher = BeatQuantizedVariantSwitcher(
            beatTimestamps: [1.0, 1.5, 2.0, 2.5, 3.0, 3.5],
            initialVariantIndex: 0,
            referenceVocalIndex: 0,
            isVocalLockEnabled: true,
            maxPrerollDecoders: 3
        )

        let scheduled = switcher.requestSwitch(
            to: 2,
            at: 1.1,
            granularity: .nextDownbeat(beatsPerBar: 4)
        )
        #expect(scheduled.scheduledAtSeconds == 3.0)
        #expect(scheduled.vocalLockedReferenceIndex == 0)

        // 境界前は切り替わらない。
        #expect(switcher.advance(to: 2.8) == 0)
        // 境界到達後に切り替わる。
        #expect(switcher.advance(to: 3.01) == 2)

        switcher.touchPreroll(variantIndex: 1)
        switcher.touchPreroll(variantIndex: 3)
        switcher.touchPreroll(variantIndex: 4)
        #expect(switcher.prerollLRUOrder.count <= 3)
    }

    @Test func liveGrooveDeckJumpsToDropLoopsFourBarsAndExportsValidEDL() {
        let clip1 = GrooveDeckClip(id: UUID(), title: "IntroMV", dropTimestampSeconds: 16.0, beatDurationSeconds: 0.5)
        let clip2 = GrooveDeckClip(id: UUID(), title: "LiveDrop", dropTimestampSeconds: 48.0, beatDurationSeconds: 0.5)
        var deck = LiveGrooveDeckEngine(clips: [clip1, clip2])

        let dropTime = deck.jumpToDrop(ofClipAt: 1, segmentDurationSeconds: 8.0)
        #expect(dropTime == 48.0)

        let loop = deck.toggleFourBarLoop(at: 48.0)
        #expect(loop == 48.0...56.0)
        #expect(deck.toggleFourBarLoop(at: 50.0) == nil)

        let edl = deck.exportCMX3600EDL()
        #expect(edl.contains("TITLE: LIVE_GROOVE_SET"))
        #expect(edl.contains("001  AX       V     C"))
        #expect(edl.contains("* FROM CLIP NAME: LiveDrop"))
    }
}
