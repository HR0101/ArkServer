import Foundation
import Testing
@testable import ArkServer

/// ITU-R BS.1770-4 (-14 LUFS) ラウドネス正規化・オートダッキング・設定互換性（#133）。
struct AudioLoudnessAndDuckingTests {
  private func makeSineWave(
    frequencyHz: Double,
    rmsAmplitude: Double,
    durationSeconds: Double,
    sampleRate: Double = 48_000
  ) -> [Float] {
    let peak = rmsAmplitude * sqrt(2.0)
    let count = Int((durationSeconds * sampleRate).rounded())
    return (0..<count).map { index in
      let t = Double(index) / sampleRate
      return Float(peak * sin(2.0 * .pi * frequencyHz * t))
    }
  }

  @Test func integratedLUFSMeasuresAccurateLevelAndRejectsSilence() throws {
    // 1 kHz 正弦波 (RMS -20 dBFS): K-weighting (+0.69 dB @ 1kHz) + (-0.691 dB) ≈ -20.0 LUFS
    let quietSine = makeSineWave(frequencyHz: 1_000, rmsAmplitude: 0.1, durationSeconds: 2.0)
    let quietLUFS = try #require(AudioLoudnessAnalyzer.measureIntegratedLUFS(samples: quietSine, sampleRate: 48_000))
    #expect(abs(quietLUFS - (-20.0)) < 1.2)

    // 振幅を 2 倍 (+6.02 dB) にすると計測値も約 +6 LU 上がる。
    let louderSine = makeSineWave(frequencyHz: 1_000, rmsAmplitude: 0.2, durationSeconds: 2.0)
    let louderLUFS = try #require(AudioLoudnessAnalyzer.measureIntegratedLUFS(samples: louderSine, sampleRate: 48_000))
    #expect(abs((louderLUFS - quietLUFS) - 6.02) < 0.3)

    // 完全無音は nil を返す。
    let silence = [Float](repeating: 0, count: 48_000)
    #expect(AudioLoudnessAnalyzer.measureIntegratedLUFS(samples: silence, sampleRate: 48_000) == nil)
  }

  @Test func targetLUFSGainBoostsQuietAttenuatesLoudAndClampsExtremes() {
    let unityGain = AudioLoudnessAnalyzer.gainForTargetLUFS(measuredLUFS: -14.0)
    #expect(abs(unityGain - 1.0) < 0.001)

    // -20 LUFS -> -14 LUFS は +6 dB（線形約 1.995 倍）
    let boostGain = AudioLoudnessAnalyzer.gainForTargetLUFS(measuredLUFS: -20.0)
    #expect(abs(boostGain - Float(pow(10.0, 6.0 / 20.0))) < 0.01)

    // -8 LUFS -> -14 LUFS は -6 dB（線形約 0.501 倍）
    let cutGain = AudioLoudnessAnalyzer.gainForTargetLUFS(measuredLUFS: -8.0)
    #expect(abs(cutGain - Float(pow(10.0, -6.0 / 20.0))) < 0.01)

    // 極端な無音寄り音声でも +12 dB 上限でクランプされる。
    let clampedBoost = AudioLoudnessAnalyzer.gainForTargetLUFS(measuredLUFS: -50.0, maxBoostDB: 12.0)
    #expect(abs(clampedBoost - Float(pow(10.0, 12.0 / 20.0))) < 0.01)

    // nil（計測不能）時は 1.0（無補正）。
    #expect(AudioLoudnessAnalyzer.gainForTargetLUFS(measuredLUFS: nil) == 1.0)
  }

  @Test func speechActivityDetectionAndDuckingRampsAreMonotonicAndAccurate() throws {
    let sampleRate = 16_000.0
    var samples = [Float](repeating: 0, count: Int(5.0 * sampleRate))
    // 1.5s〜2.7s に声帯域（1 kHz）を配置する。
    let startIdx = Int(1.5 * sampleRate)
    let endIdx = Int(2.7 * sampleRate)
    for i in startIdx..<endIdx {
      let t = Double(i) / sampleRate
      samples[i] = Float(0.25 * sin(2.0 * .pi * 1_000 * t))
    }

    let windows = AudioAutoDuckingPlanner.detectSpeechActivityWindows(
      samples: samples,
      sampleRate: sampleRate
    )
    #expect(windows.count == 1)
    let first = try #require(windows.first)
    #expect(first.lowerBound >= 1.35 && first.lowerBound <= 1.65)
    #expect(first.upperBound >= 2.55 && first.upperBound <= 2.85)

    // フェード込みでダッキングランプ列を生成し、重なり無し＆区間内で正しく減衰されることを検証。
    let segments = AudioAutoDuckingPlanner.buildDuckingRamps(
      activityWindows: windows,
      totalDuration: 5.0,
      baseGain: 1.5,
      duckDB: -9.0,
      attackSeconds: 0.15,
      releaseSeconds: 0.35,
      fadeSeconds: 0.5
    )
    #expect(!segments.isEmpty)
    for i in segments.indices {
      #expect(segments[i].end > segments[i].start)
      if i > 0 {
        #expect(abs(segments[i].start - segments[i - 1].end) < 0.0001)
        #expect(abs(segments[i].startGain - segments[i - 1].endGain) < 0.001)
      }
    }
    #expect(segments.first?.start == 0)
    #expect(segments.first?.startGain == 0)
    #expect(abs((segments.last?.end ?? 0) - 5.0) < 0.0001)
    #expect(segments.last?.endGain == 0)

    // 発話中（~2.0s 付近）は元の baseGain (1.5) より十分下がっている。
    let duringSpeech = try #require(segments.first { $0.start <= 2.0 && $0.end >= 2.0 })
    let expectedDuckedGain = Float(1.5 * pow(10.0, -9.0 / 20.0))
    #expect(abs(duringSpeech.startGain - expectedDuckedGain) < 0.02)
  }

  @Test func lookTuningCodablePreservesDefaultsWhenNewKeysAbsent() throws {
    let legacyJSON = #"{"fitMode":"fit","transition":"crossfade","fadeSeconds":1.0,"sourceAudio":"low"}"#
    let decoded = try JSONDecoder().decode(MusicVideoLookTuning.self, from: Data(legacyJSON.utf8))
    #expect(decoded.fitMode == .fit)
    #expect(decoded.transition == .crossfade)
    #expect(decoded.sourceAudio == .low)
    #expect(!decoded.loudnessNormalizationEnabled)
    #expect(!decoded.autoDuckingEnabled)

    var updated = MusicVideoLookTuning()
    updated.loudnessNormalizationEnabled = true
    updated.autoDuckingEnabled = true
    let encoded = try JSONEncoder().encode(updated)
    let roundTripped = try JSONDecoder().decode(MusicVideoLookTuning.self, from: encoded)
    #expect(roundTripped == updated)
  }
}
