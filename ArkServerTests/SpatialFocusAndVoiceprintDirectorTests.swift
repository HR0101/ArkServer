// ArkServerTests/SpatialFocusAndVoiceprintDirectorTests.swift

import AVFoundation
import CoreGraphics
import Testing
@testable import ArkServer

struct SpatialFocusAndVoiceprintDirectorTests {
    @Test func spatialFocusAttenuatesOffFocusVocalsAndSwitchesRenderingAlgorithm() {
        let headphoneMixer = SpatialFocusAudioMixer(rows: 2, columns: 2, outputRoute: .headphones)
        #expect(headphoneMixer.renderingAlgorithm == .HRTFHQ)

        let speakerMixer = SpatialFocusAudioMixer(rows: 2, columns: 2, outputRoute: .builtInSpeakers)
        #expect(speakerMixer.renderingAlgorithm == .equalPowerPanning)

        // 左上タイル中心 (0.25, 0.25) にカーソルを置く。
        let mixes = headphoneMixer.computeMix(normalizedCursor: CGPoint(x: 0.25, y: 0.25), tileCount: 4)
        #expect(mixes.count == 4)
        #expect(mixes[0].isFocused)
        #expect(mixes[0].vocalStemGain == 1.0)
        #expect(mixes[3].vocalStemGain < 1.0)
        #expect(mixes[0].masterGain > mixes[3].masterGain)
    }

    @Test func voiceprintDirectorIgnoresCrosstalkEnforcesHysteresisAndSplitsOnDualSpeech() {
        var director = VoiceprintAutoDirector(
            initialPlayerIndex: 0,
            voiceActivityFloorDB: -38.0,
            dualOverlapMaxDeltaDB: 4.5,
            minimumHoldSeconds: 1.2
        )

        // クロストーク (player 0: -12dB, player 1: -26dB) -> 単一維持
        let crosstalk = director.evaluate(frame: VocalEnvelopeFrame(timestamp: 1.0, vocalDecibels: [-12, -26]))
        #expect(crosstalk == .single(playerIndex: 0))

        // 短時間の瞬発交代 (0.3s後) -> ヒステリシスで維持
        let tooSoon = director.evaluate(frame: VocalEnvelopeFrame(timestamp: 1.3, vocalDecibels: [-28, -10]))
        #expect(tooSoon == .single(playerIndex: 0))

        // 1.2s 経過後 -> player 1 へ単独切替
        let switched = director.evaluate(frame: VocalEnvelopeFrame(timestamp: 2.3, vocalDecibels: [-28, -10]))
        #expect(switched == .single(playerIndex: 1))

        // 2人同時発話 (差 2.0dB <= 4.5dB) & 保持時間経過 -> 自動2分割
        let split = director.evaluate(frame: VocalEnvelopeFrame(timestamp: 4.0, vocalDecibels: [-11, -9]))
        #expect(split == .splitDual(primaryIndex: 1, secondaryIndex: 0))
    }
}
