import XCTest
@testable import VoiceSeparation

final class HPSSAndMidSideTests: XCTestCase {
  private let rate = TestSignals.sampleRate

  func testVectorizedAudioSignalOperationsMatchElementwiseMath() {
    let a: [Float] = [1.5, -2.0, 4.25, 0.0, 9.0]
    let b: [Float] = [0.5, 3.0, -1.25, 2.0, 3.5]

    let added = AudioSignal.add(a, b)
    let subtracted = AudioSignal.subtract(a, b)
    let scaled = AudioSignal.scale(a, by: 0.5)
    let logged = AudioSignal.logFloor([0.0, 1.0, 9.0], floor: 1e-3)

    for i in 0..<a.count {
      XCTAssertEqual(added[i], a[i] + b[i], accuracy: 1e-6)
      XCTAssertEqual(subtracted[i], a[i] - b[i], accuracy: 1e-6)
      XCTAssertEqual(scaled[i], a[i] * 0.5, accuracy: 1e-6)
    }
    XCTAssertEqual(logged[0], log(Float(1e-3)), accuracy: 1e-5)
    XCTAssertEqual(logged[1], log(Float(1.001)), accuracy: 1e-5)
    XCTAssertEqual(logged[2], log(Float(9.001)), accuracy: 1e-5)
  }

  func testMidSideStereoPreservesHardPannedTonalEffectWithoutLeftBleed() {
    let duration = 3.0
    let voice = TestSignals.voice(duration: duration)
    // 声の倍音域に重なる電子音を右チャンネルのみに配置。
    let pannedEffect = TestSignals.beep(total: duration, start: 0.8, length: 1.2, frequency: 660, amplitude: 0.35)
    let left = voice
    let right = TestSignals.add(voice, pannedEffect)

    let result = VoiceSeparator().separate(AudioSignal(sampleRate: rate, channels: [left, right]))
    XCTAssertEqual(result.background.channels.count, 2)
    XCTAssertEqual(result.voice.channels.count, 2)

    // 完全再構成不変条件: voice + background == input（左右とも）
    for i in stride(from: 0, to: left.count, by: 13) {
      XCTAssertEqual(result.voice.channels[0][i] + result.background.channels[0][i], left[i], accuracy: 1e-5)
      XCTAssertEqual(result.voice.channels[1][i] + result.background.channels[1][i], right[i], accuracy: 1e-5)
    }

    // 中央の声は除去され、左には副作用の滲みがほとんど出ない一方、右のパン済み効果音は高い割合で残る。
    let leftResidual = TestSignals.energy(result.background.channels[0], from: 0.8, to: 2.0)
    let rightKept = TestSignals.energy(result.background.channels[1], from: 0.8, to: 2.0)
    let rightReference = TestSignals.energy(pannedEffect, from: 0.8, to: 2.0)
    XCTAssertGreaterThan(rightKept / rightReference, 0.7, "右パン効果音が 70% 以上残る（実測 \(rightKept / rightReference)）")
    XCTAssertGreaterThan(rightKept, leftResidual * 6, "左への滲みが小さく抑えられる（右 \(rightKept), 左 \(leftResidual)）")
  }

  func testHPSSHarmonicMaskDistinguishesSustainedToneFromBroadbandClick() {
    let frames = 21
    let bins = 65
    var mag = [Float](repeating: 0.01, count: frames * bins)

    // 持続する狭い調和音成分（bin 20, 全フレーム）
    for t in 0..<frames {
      mag[t * bins + 20] = 5.0
      mag[t * bins + 21] = 2.0
    }
    // 突発的・広帯域な打撃成分（frame 10, 全ビン）
    for f in 0..<bins {
      mag[10 * bins + f] = max(mag[10 * bins + f], 4.0)
    }

    let mask = HPSS.harmonicMask(
      magnitude: mag,
      frames: frames,
      bins: bins,
      timeHalfWindow: 4,
      freqHalfWindow: 10,
      power: 2.0
    )

    // 定常和音フレーム（frame 3, bin 20）は高い harmonic mask、打撃フレームの広帯域ビン（frame 10, bin 45）は低い harmonic mask
    XCTAssertGreaterThan(mask[3 * bins + 20], 0.85)
    XCTAssertLessThan(mask[10 * bins + 45], 0.2)
  }

  func testHPSSProtectsPercussiveImpactOverlappingWithVoice() {
    let duration = 3.5
    let voice = TestSignals.voice(duration: duration)
    let bursts = TestSignals.add(
      TestSignals.noiseBurst(total: duration, start: 0.9, length: 0.12, amplitude: 0.5, seed: 41),
      TestSignals.noiseBurst(total: duration, start: 2.1, length: 0.12, amplitude: 0.5, seed: 42)
    )
    let mix = TestSignals.add(voice, bursts)
    let result = VoiceSeparator().separate(AudioSignal(sampleRate: rate, channels: [mix]))

    let before = TestSignals.sdr(mix, reference: bursts, from: 0.5, to: 3.0)
    let after = TestSignals.sdr(result.background.channels[0], reference: bursts, from: 0.5, to: 3.0)
    XCTAssertGreaterThan(after - before, 10, "打撃効果音の SDR が 10dB 以上改善する（\(before) -> \(after)）")
  }

  func testAccelerateStereoSeparationCompletesQuickly() {
    let duration = 3.0
    let left = TestSignals.add(
      TestSignals.voice(duration: duration),
      TestSignals.chord(duration: duration, frequencies: [262, 330, 392], amplitude: 0.15)
    )
    let right = TestSignals.add(
      left,
      TestSignals.noiseBurst(total: duration, start: 1.0, length: 0.25, amplitude: 0.4, seed: 55)
    )
    let signal = AudioSignal(sampleRate: rate, channels: [left, right])

    let start = Date()
    let result = VoiceSeparator().separate(signal)
    let elapsed = Date().timeIntervalSince(start)

    XCTAssertEqual(result.background.frameCount, left.count)
    XCTAssertLessThan(elapsed, 2.5, "Accelerate により Debug ビルドでも 3 秒ステレオ分離が 2.5 秒未満で完了する（実測 \(elapsed)s）")
  }
}
