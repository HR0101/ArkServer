import AVFoundation
import Foundation
import Testing
@testable import ArkServer

/// GCC-PHAT 音声相互相関によるオフセット推定・正規化・`SynchronizedPlayerGroup` 反映（#134）。
struct AudioGCCPHATAlignerTests {
  /// 広帯域チャープログ波形（疑似乱数 + マルチトーン）を生成する。
  private func makeRichSignal(durationSeconds: Double, sampleRate: Double) -> [Float] {
    let count = Int((durationSeconds * sampleRate).rounded())
    var state: UInt64 = 0x1234_5678_9ABC_DEF0
    return (0..<count).map { index in
      // 決定論的 xorshift64 雑音 + 変調パルスで高い自己相関ピークを作る。
      state ^= state << 13
      state ^= state >> 7
      state ^= state << 17
      let white = Float(Int64(bitPattern: state) % 10_000) / 25_000.0
      let t = Double(index) / sampleRate
      let env = 0.5 + 0.5 * sin(2.0 * .pi * 2.3 * t)
      return Float(env) * white
    }
  }

  private func shiftSignal(_ source: [Float], bySamples shift: Int, totalCount: Int) -> [Float] {
    var result = [Float](repeating: 0, count: totalCount)
    for i in 0..<totalCount {
      let srcIdx = i - shift
      if srcIdx >= 0 && srcIdx < source.count {
        result[i] = source[srcIdx]
      }
    }
    return result
  }

  @Test func estimatesPositiveNegativeAndZeroOffsetsAccurately() {
    let sampleRate = 16_000.0
    let count = Int(8.0 * sampleRate)
    let full = makeRichSignal(durationSeconds: 8.0, sampleRate: sampleRate)

    // ゼロシフト
    let zeroEstimate = AudioGCCPHATAligner.estimateOffset(
      reference: full,
      target: full,
      sampleRate: sampleRate,
      maxLagSeconds: 3.0
    )
    #expect(abs(zeroEstimate.offsetSeconds) < 0.002)
    #expect(zeroEstimate.confidence > 0.5)

    // target が +0.35 秒遅れているケース
    let positiveTarget = shiftSignal(full, bySamples: Int((0.35 * sampleRate).rounded()), totalCount: count)
    let positiveEstimate = AudioGCCPHATAligner.estimateOffset(
      reference: full,
      target: positiveTarget,
      sampleRate: sampleRate,
      maxLagSeconds: 3.0
    )
    #expect(abs(positiveEstimate.offsetSeconds - 0.35) < 0.005)
    #expect(positiveEstimate.confidence > 0.35)

    // target が -0.60 秒先行しているケース
    let negativeTarget = shiftSignal(full, bySamples: Int((-0.60 * sampleRate).rounded()), totalCount: count)
    let negativeEstimate = AudioGCCPHATAligner.estimateOffset(
      reference: full,
      target: negativeTarget,
      sampleRate: sampleRate,
      maxLagSeconds: 3.0
    )
    #expect(abs(negativeEstimate.offsetSeconds - (-0.60)) < 0.005)
    #expect(negativeEstimate.confidence > 0.35)
  }

  @Test func recoversOffsetWithBackgroundNoiseAndRejectsSilence() {
    let sampleRate = 16_000.0
    let count = Int(6.0 * sampleRate)
    let clean = makeRichSignal(durationSeconds: 6.0, sampleRate: sampleRate)
    var noisyTarget = shiftSignal(clean, bySamples: Int((0.42 * sampleRate).rounded()), totalCount: count)

    var noiseState: UInt64 = 0xCAFE_BABE_1122_3344
    for i in noisyTarget.indices {
      noiseState ^= noiseState << 13
      noiseState ^= noiseState >> 7
      noiseState ^= noiseState << 17
      let noise = Float(Int64(bitPattern: noiseState) % 10_000) / 80_000.0
      noisyTarget[i] += noise
    }

    let estimate = AudioGCCPHATAligner.estimateOffset(
      reference: clean,
      target: noisyTarget,
      sampleRate: sampleRate,
      maxLagSeconds: 3.0
    )
    #expect(abs(estimate.offsetSeconds - 0.42) < 0.01)
    #expect(estimate.confidence > 0.2)

    let silence = [Float](repeating: 0, count: 16_000)
    let silentEstimate = AudioGCCPHATAligner.estimateOffset(
      reference: clean,
      target: silence,
      sampleRate: sampleRate
    )
    #expect(silentEstimate.confidence == 0)
  }

  @Test func normalizeOffsetsAndBuildMappingsPreserveSyncPoint() {
    let normalized = AudioGCCPHATAligner.normalizeOffsets([0.0, -0.5, 0.25])
    #expect(normalized == [0.5, 0.0, 0.75])

    let built = AudioGCCPHATAligner.buildTimelineMappings(
      offsets: normalized,
      durations: [10.0, 10.0, 10.0]
    )
    // Track 2 の 0.75 開始が一番残尺が短いので 10 - 0.75 = 9.25 秒
    #expect(abs(built.commonDuration - 9.25) < 0.001)
    #expect(abs(built.mappings[0].videoTime(forLogicalTime: 2.0) - 2.5) < 0.001)
    #expect(abs(built.mappings[1].videoTime(forLogicalTime: 2.0) - 2.0) < 0.001)
    #expect(abs(built.mappings[2].videoTime(forLogicalTime: 2.0) - 2.75) < 0.001)
  }

  @Test @MainActor
  func alignFilesAndApplyToSynchronizedPlayerGroup() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("GCCPHATAlignFilesTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let sampleRate = 16_000.0
    let baseSignal = makeRichSignal(durationSeconds: 3.0, sampleRate: sampleRate)
    let shiftSamples = Int((0.40 * sampleRate).rounded())
    let delayedSignal = shiftSignal(baseSignal, bySamples: shiftSamples, totalCount: baseSignal.count)

    let urlA = root.appendingPathComponent("trackA.wav")
    let urlB = root.appendingPathComponent("trackB.wav")
    try writeWav(samples: baseSignal, sampleRate: sampleRate, to: urlA)
    try writeWav(samples: delayedSignal, sampleRate: sampleRate, to: urlB)

    let aligned = try #require(await AudioGCCPHATAligner.alignFiles(
      urls: [urlA, urlB],
      sampleRate: sampleRate,
      analysisWindowSeconds: 5.0,
      maxLagSeconds: 2.0
    ))
    #expect(abs(aligned.normalizedOffsets[0] - 0.0) < 0.01)
    #expect(abs(aligned.normalizedOffsets[1] - 0.40) < 0.02)
    #expect(aligned.confidences[1] > 0.2)

    let group = SynchronizedPlayerGroup(urls: [urlA, urlB])
    defer { group.cleanup() }
    group.applyTimelineAlignment(
      mappings: aligned.timelineMappings.map(Optional.some),
      commonTimelineDuration: aligned.commonDuration,
      seekTo: 0
    )
    #expect(group.commonTimelineDuration != nil)
    #expect(group.timelineMappings.count == 2)

    group.resetTimelineAlignment()
    #expect(group.commonTimelineDuration == nil)
    #expect(group.timelineMappings.allSatisfy { $0 == nil })
  }

  private func writeWav(samples: [Float], sampleRate: Double, to url: URL) throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
    let frames = AVAudioFrameCount(samples.count)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
    buffer.frameLength = frames
    if let ptr = buffer.floatChannelData?[0] {
      for i in samples.indices { ptr[i] = samples[i] }
    }
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    try file.write(from: buffer)
  }
}
