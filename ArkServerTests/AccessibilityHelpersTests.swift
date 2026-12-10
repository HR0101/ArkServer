// ArkServerTests/AccessibilityHelpersTests.swift

import Testing
@testable import ArkServer

struct AccessibilityHelpersTests {
    @Test func mediaItemLabelSummarizesKindFilenameDurationAndFlags() {
        let label = AccessibilityFormatting.mediaItemLabel(
            isVideo: true,
            filename: "live.mp4",
            durationSeconds: 125,
            isFavorite: true,
            isInTrash: false
        )
        #expect(label == "動画、live.mp4、02:05、お気に入り")
    }

    @Test func reduceMotionDisablesRepeatingPulseAnimation() {
        #expect(AccessibilityFormatting.shouldRunRepeatingPulse(isActive: true, reduceMotion: false))
        #expect(!AccessibilityFormatting.shouldRunRepeatingPulse(isActive: true, reduceMotion: true))
        #expect(!AccessibilityFormatting.shouldRunRepeatingPulse(isActive: false, reduceMotion: false))
    }
}
