// ArkServerTests/CompanionWhisperRoomTests.swift

import CoreGraphics
import Foundation
import Testing
@testable import ArkServer

struct CompanionWhisperRoomTests {
    @Test func companionLensTapSetsABLoopAndClampsLoupeViewport() {
        let cue1 = BilingualSubtitleCue(id: UUID(), startSeconds: 12.0, endSeconds: 15.0, primaryText: "Let's go", secondaryText: "行こう")
        var lens = CompanionLensCoordinator(cues: [cue1])

        let range = lens.tapCueForABLoop(id: cue1.id, paddingSeconds: 0.25)
        #expect(range == 11.75...15.25)

        lens.setLoupeViewport(normalizedRect: CGRect(x: 0.9, y: 0.9, width: 0.3, height: 0.3), active: true)
        #expect(lens.isLoupeModeActive)
        #expect(lens.loupeNormalizedViewport.maxX <= 1.0001)
    }

    @Test func whisperSyncMutesHostEstimatesOffsetAndClampsPlaybackRate() {
        var whisper = WhisperSyncEngine()
        whisper.joinListener(id: "iphone-1")
        #expect(whisper.isHostSpeakerMuted)

        whisper.recordClockSample(
            clientSendTime: 10.00,
            serverReceiveTime: 10.52,
            serverSendTime: 10.53,
            clientReceiveTime: 10.05
        )
        #expect(abs(whisper.lastRoundTripSeconds - 0.04) < 0.001)
        #expect(abs(whisper.estimatedClockOffsetSeconds - 0.5) < 0.001)

        whisper.setBluetoothCalibrationMilliseconds(100)
        let faster = whisper.recommendedPlaybackRate(targetMediaSeconds: 20.5, clientMediaSeconds: 20.0)
        #expect(faster == 1.02)

        whisper.leaveListener(id: "iphone-1")
        #expect(!whisper.isHostSpeakerMuted)
    }

    @Test func roomTossPreventsDualOwnershipHonorsHostLockAndStoresSortedNotes() {
        var deck = RoomTossReactionDeck()
        deck.setHostControlLocked(true)
        let lockedGrab = deck.grabPlayback(byDeviceID: "guest-iphone")
        #expect(!lockedGrab)

        deck.setHostControlLocked(false)
        let unlockedGrab = deck.grabPlayback(byDeviceID: "guest-iphone")
        #expect(unlockedGrab)
        #expect(deck.activePlaybackOwnerID == "guest-iphone")
        let tossed = deck.tossBackToMac(fromDeviceID: "guest-iphone")
        #expect(tossed)
        #expect(deck.activePlaybackOwnerID == "mac-host")

        _ = deck.addReactionNote(authorID: "guest", timestampSeconds: 45, emoji: "🔥", message: "Great solo")
        _ = deck.addReactionNote(authorID: "guest", timestampSeconds: 12, emoji: "🎸", message: "Riff")
        #expect(deck.notes.map(\.timestampSeconds) == [12, 45])
    }
}
