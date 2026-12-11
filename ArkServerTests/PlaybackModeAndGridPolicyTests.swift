// ArkServerTests/PlaybackModeAndGridPolicyTests.swift

import CoreGraphics
import Testing
@testable import ArkServer

struct PlaybackModeAndGridPolicyTests {
    @Test func allSevenPlaybackModesHaveExplicitDescriptors() {
        #expect(PlaybackModeKind.allCases.count == 7)
        for kind in PlaybackModeKind.allCases {
            let desc = PlaybackModeDescriptor.descriptor(for: kind)
            #expect(desc.kind == kind)
            #expect(!desc.title.isEmpty)
        }
        #expect(PlaybackModeDescriptor.descriptor(for: .multi).supportsSynchronizedSeek)
        #expect(!PlaybackModeDescriptor.descriptor(for: .photos).supportsAudioRateControl)
    }

    @Test func mediaGridMetricsPolicyClampsColumnsAndComputesConsistentItemWidths() {
        let policy = MediaGridMetricsPolicy(minColumns: 2, maxColumns: 12, horizontalPadding: 20, spacing: 10)
        #expect(policy.clampedColumnCount(1) == 2)
        #expect(policy.clampedColumnCount(20) == 12)
        #expect(policy.itemWidth(containerWidth: 1000, requestedColumns: 4) == 232.5)
    }
}
