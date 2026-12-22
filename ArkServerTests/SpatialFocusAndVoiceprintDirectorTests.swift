// ArkServerTests/SpatialFocusAndVoiceprintDirectorTests.swift

import CoreGraphics
import Foundation
import Testing
@testable import ArkServer

struct SpatialFocusAndVoiceprintDirectorTests {
    // MARK: - 空間フォーカス（#150）

    private let twoByTwo = MultiViewStageLayout.gridFrames(rows: [[0, 1], [2, 3]], count: 4)

    @Test func spatialFocusFocusesTileUnderCursorAndAttenuatesOthersVocals() {
        let mixer = SpatialFocusAudioMixer()
        // 左上タイルの中心にカーソルを置く。
        let mixes = mixer.computeMix(normalizedCursor: CGPoint(x: 0.25, y: 0.25), tileFrames: twoByTwo)
        #expect(mixes.count == 4)
        #expect(mixes[0].isFocused)
        #expect(mixes.filter(\.isFocused).count == 1)
        #expect(mixes[0].vocalGain == 1.0)
        #expect(mixes[0].masterGain == 1.0)
        #expect(mixes[3].vocalGain < 1.0)
        #expect(mixes[3].vocalGain >= mixer.offFocusVocalFloor)
        #expect(mixes[0].masterGain > mixes[3].masterGain)
        // 遠いタイルほど声も音量も下がる（右上より右下が遠い）。
        #expect(mixes[1].masterGain > mixes[3].masterGain)
    }

    @Test func spatialFocusPansTilesByDirectionFromCursor() {
        let mixer = SpatialFocusAudioMixer()
        let mixes = mixer.computeMix(normalizedCursor: CGPoint(x: 0.25, y: 0.25), tileFrames: twoByTwo)
        // カーソルの右にあるタイルは右から，真下のタイルは中央から鳴る。
        #expect(mixes[1].pan > 0.5)
        #expect(abs(mixes[2].pan) < 0.001)
        #expect(abs(mixes[0].pan) < 0.001)

        // カーソルを右上へ動かすと，左上のタイルは左から鳴る。
        let moved = mixer.computeMix(normalizedCursor: CGPoint(x: 0.75, y: 0.25), tileFrames: twoByTwo)
        #expect(moved[1].isFocused)
        #expect(moved[0].pan < -0.5)
    }

    @Test func spatialFocusUsesContainingTileEvenIfAnotherCenterIsCloser() {
        // 横長の大きなタイルの端（隣の小さいタイルの中心のほうが近い位置）でも，カーソルの入っているタイルを聴く。
        let frames = [
            CGRect(x: 0, y: 0, width: 1, height: 0.8),
            CGRect(x: 0.375, y: 0.8, width: 0.25, height: 0.2),
        ]
        let mixes = SpatialFocusAudioMixer().computeMix(normalizedCursor: CGPoint(x: 0.5, y: 0.75), tileFrames: frames)
        #expect(mixes[0].isFocused)
        #expect(!mixes[1].isFocused)
    }

    @Test func spatialFocusClampsCursorAndHandlesNoTiles() {
        let mixer = SpatialFocusAudioMixer()
        #expect(mixer.computeMix(normalizedCursor: .zero, tileFrames: []).isEmpty)
        let outside = mixer.computeMix(normalizedCursor: CGPoint(x: 5, y: -3), tileFrames: twoByTwo)
        #expect(outside[1].isFocused, "画面の外は右上の角として扱う")
    }

    // MARK: - タイルの枠

    @Test func gridFramesMatchMultiPlayerLayoutRows() {
        let frames = MultiViewStageLayout.gridFrames(rows: [[0, 1], [2]], count: 3)
        #expect(frames[0] == CGRect(x: 0, y: 0, width: 0.5, height: 0.5))
        #expect(frames[1] == CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5))
        #expect(frames[2] == CGRect(x: 0, y: 0.5, width: 1, height: 0.5))
    }

    @Test func directedFramesFeatureSpeakerAndSplitDualSideBySide() {
        let single = MultiViewStageLayout.directedFrames(count: 4, layout: .single(playerIndex: 2))
        #expect(single[2] == CGRect(x: 0, y: 0, width: 1, height: 0.8))
        for index in [0, 1, 3] {
            #expect(single[index].minY == 0.8)
            #expect(abs(single[index].height - 0.2) < 0.0001)
            #expect(abs(single[index].width - 0.25) < 0.0001)
        }

        // 2 分割は番号の小さいほうを左に置く（主・副が入れ替わっても左右が変わらない）。
        let split = MultiViewStageLayout.directedFrames(count: 3, layout: .splitDual(primaryIndex: 2, secondaryIndex: 0))
        #expect(split[0] == CGRect(x: 0, y: 0, width: 0.5, height: 0.8))
        #expect(split[2] == CGRect(x: 0.5, y: 0, width: 0.5, height: 0.8))
        #expect(split[1].minY == 0.8)

        // 2 本だけで 2 分割なら下の帯は作らない。
        let both = MultiViewStageLayout.directedFrames(count: 2, layout: .splitDual(primaryIndex: 0, secondaryIndex: 1))
        #expect(both[0].height == 1)
        #expect(both[1].height == 1)
    }

    // MARK: - 声の帯域を下げる処理（#150）

    @Test func peakingFilterCutsVocalBandAndKeepsLowFrequencies() {
        let coefficients = BiquadCoefficients.peaking(
            linearGain: 0.25,
            centerFrequency: TileAudioRenderState.vocalCenterFrequency,
            q: TileAudioRenderState.vocalBandQ,
            sampleRate: 48_000
        )
        #expect(abs(coefficients.magnitude(atFrequency: 1_500, sampleRate: 48_000) - 0.25) < 0.01)
        #expect(coefficients.magnitude(atFrequency: 40, sampleRate: 48_000) > 0.95)
        #expect(BiquadCoefficients.peaking(linearGain: 1, centerFrequency: 1_500, q: 0.6, sampleRate: 48_000)
            .magnitude(atFrequency: 1_500, sampleRate: 48_000) > 0.999)
    }

    /// 片方だけ・両方に同じ音を入れた左右の信号に，声を下げる処理を何バッファか掛けて，最後のバッファの RMS を返す。
    private func processedRMS(frequency: Double, sideOnly: Bool, targetGain: Float) -> (left: Float, input: Float) {
        let sampleRate = 48_000.0
        let state = TileAudioRenderState()
        state.prepare(sampleRate: sampleRate)
        let frames = 1_024
        var phase = 0
        var lastLeft: [Float] = []
        var lastInput: [Float] = []
        for _ in 0..<40 {
            var left = (0..<frames).map { Float(sin(2 * Double.pi * frequency * Double(phase + $0) / sampleRate)) * 0.5 }
            var right = sideOnly ? left.map { -$0 } : left
            lastInput = left
            phase += frames
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    state.attenuateVocals(
                        left: l.baseAddress!, right: r.baseAddress!, stride: 1, frameCount: frames, targetGain: targetGain
                    )
                }
            }
            lastLeft = left
        }
        func rms(_ values: [Float]) -> Float {
            (values.reduce(0) { $0 + $1 * $1 } / Float(values.count)).squareRoot()
        }
        return (rms(lastLeft), rms(lastInput))
    }

    @Test func renderStateAttenuatesCenteredVocalBandOnly() {
        let vocal = processedRMS(frequency: 1_500, sideOnly: false, targetGain: 0.2)
        #expect(vocal.left < vocal.input * 0.3, "中央の声の帯域は下がる")

        let bass = processedRMS(frequency: 50, sideOnly: false, targetGain: 0.2)
        #expect(bass.left > bass.input * 0.9, "低音はほぼそのまま")

        let side = processedRMS(frequency: 1_500, sideOnly: true, targetGain: 0.2)
        #expect(abs(side.left - side.input) < side.input * 0.01, "左右に分かれた成分はそのまま")

        let untouched = processedRMS(frequency: 1_500, sideOnly: false, targetGain: 1)
        #expect(abs(untouched.left - untouched.input) < 0.0001, "下げないときは何もしない")
    }

    @Test func renderStateRampsGainsFromPreviousBuffer() {
        let state = TileAudioRenderState()
        let first = state.gainRampStart(to: (left: 0.5, right: 1))
        #expect(first.left == 0.5 && first.right == 1, "最初のバッファは目標の値から始める")
        let second = state.gainRampStart(to: (left: 1, right: 0))
        #expect(second.left == 0.5 && second.right == 1, "次のバッファは前回の終わりの値から始める")
    }

    // MARK: - 声の大きさ（#151）

    @Test func envelopeIsTenHertzAndDiscountsNonVoice() {
        let sampleRate = 16_000.0
        let samples = (0..<16_000).map { Float(sin(2 * Double.pi * 440 * Double($0) / sampleRate)) * 0.5 }
        let raw = VocalEnvelopeAnalyzer.envelope(samples: samples, sampleRate: sampleRate, voiceProbability: nil)
        #expect(raw.count == 10)
        // 振幅 0.5 の正弦波の RMS は約 -9dB。
        #expect(abs(raw[5] - (-9.03)) < 0.2)

        // 前半は声，後半は声でない（BGM だけ）とすると，後半は大きく割り引かれる。
        let gated = VocalEnvelopeAnalyzer.envelope(samples: samples, sampleRate: sampleRate) { time in
            time < 0.5 ? 1 : 0.01
        }
        #expect(abs(gated[1] - raw[1]) < 0.01)
        #expect(gated[8] < raw[8] - 35)
        #expect(gated.allSatisfy { $0 >= VocalEnvelope.floorDecibels && $0 <= 0 })
    }

    @Test func vocalEnvelopeFillsProgressivelyAndReportsPeaks() {
        var envelope = VocalEnvelope()
        #expect(envelope.decibels(at: 0) == nil)
        envelope.write([-30, -20, -40], startingAt: 0)
        #expect(envelope.decibels(at: 0.15) == -20)
        #expect(envelope.decibels(at: 0.35) == nil, "まだ解析していない時刻")
        #expect(envelope.peakDecibels(from: 0, to: 0.3) == -20)
        #expect(envelope.peakDecibels(from: 1, to: 2) == nil)

        // 間が空いた区切りを書くと，間は無音で埋める。
        envelope.write([-10], startingAt: 5)
        #expect(envelope.decibels(at: 0.4) == VocalEnvelope.floorDecibels)
        #expect(envelope.decibels(at: 0.5) == -10)
        #expect(envelope.analyzedDuration == 0.6)
    }

    // MARK: - オートディレクター（#151）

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

    @Test func voiceprintDirectorTreatsSwappedDualSpeakersAsSameLayout() {
        var director = VoiceprintAutoDirector(initialPlayerIndex: 0, minimumHoldSeconds: 1.0)
        _ = director.evaluate(frame: VocalEnvelopeFrame(timestamp: 0, vocalDecibels: [-10, -11, -80]))
        _ = director.evaluate(frame: VocalEnvelopeFrame(timestamp: 1.5, vocalDecibels: [-10, -11, -80]))
        #expect(director.currentLayout == .splitDual(primaryIndex: 0, secondaryIndex: 1))

        // どちらの声が大きいかが入れ替わっただけでは切り替えない（保持時間も数え直さない）。
        _ = director.evaluate(frame: VocalEnvelopeFrame(timestamp: 2.0, vocalDecibels: [-11, -10, -80]))
        #expect(director.currentLayout == .splitDual(primaryIndex: 0, secondaryIndex: 1))

        // 3 人目だけが話し始めたら，前の切り替えから保持時間が過ぎていればすぐ移る。
        let third = director.evaluate(frame: VocalEnvelopeFrame(timestamp: 2.6, vocalDecibels: [-80, -80, -12]))
        #expect(third == .single(playerIndex: 2))
        #expect(AutoDirectorLayout.splitDual(primaryIndex: 1, secondaryIndex: 0).featuredIndices == [0, 1])
    }
}
