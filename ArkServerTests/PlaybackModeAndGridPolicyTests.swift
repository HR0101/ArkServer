// ArkServerTests/PlaybackModeAndGridPolicyTests.swift

import CoreGraphics
import Foundation
import Testing
@testable import ArkServer

struct PlaybackModeAndGridPolicyTests {
    @Test func onlyThePhotoViewerDoesNotBlockScreenSleep() {
        #expect(PlaybackModeKind.allCases.count == 7)
        for kind in PlaybackModeKind.allCases {
            let desc = PlaybackModeDescriptor.descriptor(for: kind)
            #expect(desc.kind == kind)
            #expect(desc.blocksScreenSleep == (kind != .photos), "\(kind)")
        }
    }

    /// 記述子に置き換える前の `PlaybackCoordinator.blocksSleep` と同じ答えになること（#110）。
    @MainActor
    @Test func coordinatorSleepBlockingFollowsTheDescriptor() {
        let video = VideoItem(
            id: UUID(), originalFilename: "a.mp4", internalFilename: "a.mp4", duration: 10,
            importDate: Date(timeIntervalSince1970: 1_700_000_000), creationDate: nil, fileHash: "hash-a"
        )
        let photo = VideoItem(
            id: UUID(), originalFilename: "b.jpg", internalFilename: "b.jpg", duration: 0,
            importDate: Date(timeIntervalSince1970: 1_700_000_000), creationDate: nil, fileHash: "hash-b", mediaType: .photo
        )
        let blocking: [PlaybackCoordinator.Mode] = [
            .single(playlist: [video], current: video),
            .multi([video, video]),
            .variantSwitch([video, video], alignment: .sameTime),
            .slideshow([video, video]),
            .splitPlay(video: video, splitCount: 4),
        ]
        for mode in blocking {
            #expect(PlaybackCoordinator.blocksSleep(mode), "\(mode.kind)")
        }
        #expect(!PlaybackCoordinator.blocksSleep(.photos(playlist: [photo], current: photo)))
        #expect(!PlaybackCoordinator.blocksSleep(nil), "何も開いていなければ抑止しない")
    }

    @Test func mediaGridMetricsPolicyClampsColumnsAndComputesConsistentItemWidths() {
        let policy = MediaGridMetricsPolicy(minColumns: 2, maxColumns: 12, horizontalPadding: 20, spacing: 10)
        #expect(policy.clampedColumnCount(1) == 2)
        #expect(policy.clampedColumnCount(20) == 12)
        #expect(policy.itemWidth(containerWidth: 1000, requestedColumns: 4) == 232.5)
    }
}
