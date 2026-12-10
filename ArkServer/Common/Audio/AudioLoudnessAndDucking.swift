import AVFoundation
import Foundation
import MediaToolbox

// MARK: - 2次 Biquad フィルタ（ITU-R BS.1770-4 K-weighting / 音声帯域フィルタ共通）

nonisolated struct BiquadFilter: Sendable {
  let b0: Double
  let b1: Double
  let b2: Double
  let a1: Double
  let a2: Double

  private var z1: Double = 0
  private var z2: Double = 0

  init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
    self.b0 = b0
    self.b1 = b1
    self.b2 = b2
    self.a1 = a1
    self.a2 = a2
  }

  /// ITU-R BS.1770-4 第1段：頭部音響回折を模した高域シェルフフィルタ。
  static func kWeightingStage1(sampleRate: Double) -> BiquadFilter {
    let f0 = 1681.974450955533
    let gainDB = 3.999843853973347
    let q = 0.7071752369554196
    let k = tan(.pi * f0 / max(sampleRate, 8_000))
    let vh = pow(10.0, gainDB / 20.0)
    let vb = pow(vh, 0.4996667741545416)
    let a0 = 1.0 + k / q + k * k
    return BiquadFilter(
      b0: (vh + vb * k / q + k * k) / a0,
      b1: 2.0 * (k * k - vh) / a0,
      b2: (vh - vb * k / q + k * k) / a0,
      a1: 2.0 * (k * k - 1.0) / a0,
      a2: (1.0 - k / q + k * k) / a0
    )
  }

  /// ITU-R BS.1770-4 第2段：RLB（Revised Low-frequency B-curve）ハイパスフィルタ。
  static func kWeightingStage2(sampleRate: Double) -> BiquadFilter {
    let f0 = 38.13547087602444
    let q = 0.5003270373238773
    let k = tan(.pi * f0 / max(sampleRate, 8_000))
    let a0 = 1.0 + k / q + k * k
    return BiquadFilter(
      b0: 1.0 / a0,
      b1: -2.0 / a0,
      b2: 1.0 / a0,
      a1: 2.0 * (k * k - 1.0) / a0,
      a2: (1.0 - k / q + k * k) / a0
    )
  }

  /// 音声／ボーカル帯域（約 300 Hz 〜 3.4 kHz）を抜き出すバンドパスフィルタ。
  static func bandPass(centerHz: Double, q: Double, sampleRate: Double) -> BiquadFilter {
    let omega = 2.0 * .pi * min(centerHz, sampleRate * 0.45) / max(sampleRate, 1_000)
    let alpha = sin(omega) / (2.0 * max(q, 0.1))
    let a0 = 1.0 + alpha
    return BiquadFilter(
      b0: alpha / a0,
      b1: 0.0,
      b2: -alpha / a0,
      a1: -2.0 * cos(omega) / a0,
      a2: (1.0 - alpha) / a0
    )
  }

  mutating func process(_ x: Double) -> Double {
    let y = b0 * x + z1
    z1 = b1 * x - a1 * y + z2
    z2 = b2 * x - a2 * y
    return y
  }
}

// MARK: - ITU-R BS.1770-4 / -14 LUFS ラウドネス計測（#133）

nonisolated enum AudioLoudnessAnalyzer: Sendable {
  /// 配信・動画向けの標準ターゲットラウドネス（EBU R128 / 配信プラットフォーム基準）。
  static let targetIntegratedLUFS: Double = -14.0
  /// BS.1770-4 絶対ゲート閾値（LUFS）。
  static let absoluteGateLUFS: Double = -70.0
  /// BS.1770-4 相対ゲート閾値（非ゲート平均に対する LU 差）。
  static let relativeGateOffsetLU: Double = -10.0

  /// モノラル PCM 配列から K-weighted 統合ラウドネス（LUFS）を計測する。
  /// 完全無音や極短（< 50 ms）など有効サンプルが無い場合は `nil` を返す。
  static func measureIntegratedLUFS(samples: [Float], sampleRate: Double) -> Double? {
    guard !samples.isEmpty, sampleRate >= 8_000 else { return nil }

    var stage1 = BiquadFilter.kWeightingStage1(sampleRate: sampleRate)
    var stage2 = BiquadFilter.kWeightingStage2(sampleRate: sampleRate)

    var filteredSquares = [Double](repeating: 0, count: samples.count)
    for i in samples.indices {
      let s = Double(samples[i])
      let w1 = stage1.process(s.isFinite ? s : 0)
      let w2 = stage2.process(w1)
      filteredSquares[i] = w2 * w2
    }

    let blockLength = max(1, Int((0.400 * sampleRate).rounded()))
    let hopLength = max(1, Int((0.100 * sampleRate).rounded()))

    // 0.4 秒未満の極短クリップは全体の平均二乗で評価する。
    if filteredSquares.count < blockLength {
      let meanSquare = filteredSquares.reduce(0, +) / Double(filteredSquares.count)
      guard meanSquare > 1e-12 else { return nil }
      let lufs = -0.691 + 10.0 * log10(meanSquare)
      return lufs >= absoluteGateLUFS ? lufs : nil
    }

    var blockMeanSquares: [Double] = []
    blockMeanSquares.reserveCapacity((filteredSquares.count - blockLength) / hopLength + 1)

    // 移動和で O(N) 計算する。
    var windowSum = filteredSquares[0..<blockLength].reduce(0, +)
    var start = 0
    while start + blockLength <= filteredSquares.count {
      blockMeanSquares.append(windowSum / Double(blockLength))
      let nextStart = start + hopLength
      if nextStart + blockLength > filteredSquares.count { break }
      for i in start..<nextStart {
        windowSum -= filteredSquares[i]
      }
      for i in (start + blockLength)..<(nextStart + blockLength) {
        windowSum += filteredSquares[i]
      }
      start = nextStart
    }

    // 1. 絶対ゲート（-70 LUFS）を通過したブロックで仮の平均ラウドネスを算出。
    let absoluteMinMeanSquare = pow(10.0, (absoluteGateLUFS + 0.691) / 10.0)
    let ungatedBlocks = blockMeanSquares.filter { $0 >= absoluteMinMeanSquare }
    guard !ungatedBlocks.isEmpty else { return nil }

    let ungatedMean = ungatedBlocks.reduce(0, +) / Double(ungatedBlocks.count)
    let ungatedLUFS = -0.691 + 10.0 * log10(ungatedMean)

    // 2. 相対ゲート（ungatedLUFS - 10 LU）を通過したブロックで最終統合ラウドネスを算出。
    let relativeGateLUFS = ungatedLUFS + relativeGateOffsetLU
    let relativeMinMeanSquare = pow(10.0, (relativeGateLUFS + 0.691) / 10.0)
    let gatedBlocks = ungatedBlocks.filter { $0 >= relativeMinMeanSquare }
    guard !gatedBlocks.isEmpty else { return nil }

    let finalMean = gatedBlocks.reduce(0, +) / Double(gatedBlocks.count)
    guard finalMean > 0 else { return nil }
    return -0.691 + 10.0 * log10(finalMean)
  }

  /// ファイルの指定区間の統合ラウドネス（LUFS）を計測する。
  static func measureIntegratedLUFS(url: URL, timeRange: CMTimeRange? = nil) async -> Double? {
    guard let pcm = await AudioPCMExtractor.loadMonoPCM(
      from: url,
      timeRange: timeRange,
      sampleRate: 48_000,
      maxDurationSeconds: 180
    ) else {
      return nil
    }
    return measureIntegratedLUFS(samples: pcm.samples, sampleRate: pcm.sampleRate)
  }

  /// 計測済みラウドネスからターゲット（既定 `-14.0 LUFS`）へ揃える線形ゲインを返す。
  /// 計測不可（`nil`）時は `1.0`（補正なし）を返す。過度なブースト・減衰を防ぐため上下限をクランプする。
  static func gainForTargetLUFS(
    measuredLUFS: Double?,
    targetLUFS: Double = targetIntegratedLUFS,
    maxBoostDB: Double = 12.0,
    maxCutDB: Double = 18.0
  ) -> Float {
    guard let measuredLUFS, measuredLUFS.isFinite else { return 1.0 }
    let rawDeltaDB = targetLUFS - measuredLUFS
    let clampedDB = min(max(rawDeltaDB, -abs(maxCutDB)), abs(maxBoostDB))
    return Float(pow(10.0, clampedDB / 20.0))
  }
}

// MARK: - 音声／ボーカル区間検出とオートダッキング計画（#133）

/// 時間区間上の線形ゲイン変化（`start` -> `end` で `startGain` から `endGain` へ補間）。
nonisolated struct AudioGainSegment: Equatable, Sendable {
  let start: Double
  let end: Double
  let startGain: Float
  let endGain: Float
}

nonisolated enum AudioAutoDuckingPlanner: Sendable {
  /// オートダッキング時の BGM 減衰量（dB）。
  static let defaultDuckingDB: Double = -9.0
  /// 声が立ち上がった際に BGM を下げる時間（秒）。
  static let defaultAttackSeconds: Double = 0.15
  /// 声が終わった後に BGM を元の音量へ戻す時間（秒）。
  static let defaultReleaseSeconds: Double = 0.35

  /// 声・ボーカル帯域（300 Hz〜3.4 kHz）の短時間 RMS を解析し、発話・ボーカル活性区間を返す。
  static func detectSpeechActivityWindows(
    samples: [Float],
    sampleRate: Double,
    hopSeconds: Double = 0.05,
    thresholdDB: Double = -34.0,
    minDuration: Double = 0.12,
    mergeGap: Double = 0.25
  ) -> [ClosedRange<Double>] {
    guard !samples.isEmpty, sampleRate >= 4_000, hopSeconds > 0 else { return [] }

    var bandPass = BiquadFilter.bandPass(centerHz: 1_100, q: 0.7, sampleRate: sampleRate)
    let hopSamples = max(1, Int((hopSeconds * sampleRate).rounded()))

    var frameDBs: [Double] = []
    frameDBs.reserveCapacity(samples.count / hopSamples + 1)

    var index = 0
    while index < samples.count {
      let end = min(samples.count, index + hopSamples)
      var sumSquares = 0.0
      for i in index..<end {
        let filtered = bandPass.process(Double(samples[i]))
        sumSquares += filtered * filtered
      }
      let rms = sqrt(sumSquares / Double(max(1, end - index)))
      let db = rms > 1e-7 ? 20.0 * log10(rms) : -140.0
      frameDBs.append(db)
      index = end
    }

    guard !frameDBs.isEmpty else { return [] }

    // 適応フロア（極端な無音でない場合、下位 20% 点を基準に環境雑音に埋もれない閾値を取る）。
    let nonSilentDBs = frameDBs.filter { $0 > -90.0 }.sorted()
    let effectiveEnterThreshold: Double
    if nonSilentDBs.count >= 10 {
      let noiseFloor = nonSilentDBs[max(0, nonSilentDBs.count / 5)]
      effectiveEnterThreshold = max(thresholdDB, min(-16.0, noiseFloor + 10.0))
    } else {
      effectiveEnterThreshold = thresholdDB
    }
    let effectiveExitThreshold = effectiveEnterThreshold - 4.0

    var active = false
    var activeStart: Double?
    var rawWindows: [ClosedRange<Double>] = []

    for (frameIdx, db) in frameDBs.enumerated() {
      let tStart = Double(frameIdx) * hopSeconds
      if !active {
        if db >= effectiveEnterThreshold {
          active = true
          activeStart = tStart
        }
      } else if db < effectiveExitThreshold {
        if let s = activeStart {
          rawWindows.append(s...tStart)
        }
        active = false
        activeStart = nil
      }
    }
    if active, let s = activeStart {
      let totalDuration = Double(samples.count) / sampleRate
      rawWindows.append(s...totalDuration)
    }

    guard !rawWindows.isEmpty else { return [] }

    // 近接する窓をマージし、極短パルスを除去する。
    var merged: [ClosedRange<Double>] = []
    for window in rawWindows {
      if let last = merged.last, window.lowerBound - last.upperBound <= mergeGap {
        merged[merged.count - 1] = last.lowerBound...max(last.upperBound, window.upperBound)
      } else {
        merged.append(window)
      }
    }

    return merged.filter { $0.upperBound - $0.lowerBound >= minDuration }
  }

  /// 発話活性区間と全体フェードから、重複のない単調増加タイムライン上の BGM ゲインランプ列を生成する。
  static func buildDuckingRamps(
    activityWindows: [ClosedRange<Double>],
    totalDuration: Double,
    baseGain: Float,
    duckDB: Double = defaultDuckingDB,
    attackSeconds: Double = defaultAttackSeconds,
    releaseSeconds: Double = defaultReleaseSeconds,
    fadeSeconds: Double = 0
  ) -> [AudioGainSegment] {
    guard totalDuration > 0 else { return [] }

    let duckFactor = pow(10.0, duckDB / 20.0)
    let clampedFade = min(max(0, fadeSeconds), totalDuration / 2.0)

    var breakpoints: [Double] = [0.0, totalDuration]
    if clampedFade > 0 {
      breakpoints.append(clampedFade)
      breakpoints.append(totalDuration - clampedFade)
    }

    let validWindows = activityWindows
      .map { max(0, $0.lowerBound)...min(totalDuration, $0.upperBound) }
      .filter { $0.upperBound > $0.lowerBound }
      .sorted { $0.lowerBound < $1.lowerBound }

    for window in validWindows {
      breakpoints.append(max(0, window.lowerBound - attackSeconds))
      breakpoints.append(window.lowerBound)
      breakpoints.append(window.upperBound)
      breakpoints.append(min(totalDuration, window.upperBound + releaseSeconds))
    }

    // ソート＆重複統合（0.5 ms 未満を同一時刻とみなす）。
    breakpoints.sort()
    var uniquePoints: [Double] = []
    for point in breakpoints {
      if let last = uniquePoints.last, point - last < 0.0005 { continue }
      uniquePoints.append(point)
    }
    if uniquePoints.last != totalDuration {
      if let last = uniquePoints.last, abs(totalDuration - last) < 0.0005 {
        uniquePoints[uniquePoints.count - 1] = totalDuration
      } else {
        uniquePoints.append(totalDuration)
      }
    }
    guard uniquePoints.count >= 2 else { return [] }

    func fadeEnvelope(at t: Double) -> Double {
      guard clampedFade > 0 else { return 1.0 }
      if t < clampedFade { return max(0, t / clampedFade) }
      if t > totalDuration - clampedFade { return max(0, (totalDuration - t) / clampedFade) }
      return 1.0
    }

    func duckEnvelope(at t: Double) -> Double {
      var minMultiplier = 1.0
      for window in validWindows {
        let attackStart = window.lowerBound - attackSeconds
        let releaseEnd = window.upperBound + releaseSeconds
        if t <= attackStart || t >= releaseEnd {
          continue
        }
        let mult: Double
        if t >= window.lowerBound && t <= window.upperBound {
          mult = duckFactor
        } else if t < window.lowerBound, attackSeconds > 0 {
          let progress = (t - attackStart) / attackSeconds
          mult = 1.0 + (duckFactor - 1.0) * min(max(0, progress), 1)
        } else if t > window.upperBound, releaseSeconds > 0 {
          let progress = (t - window.upperBound) / releaseSeconds
          mult = duckFactor + (1.0 - duckFactor) * min(max(0, progress), 1)
        } else {
          mult = duckFactor
        }
        if mult < minMultiplier { minMultiplier = mult }
      }
      return minMultiplier
    }

    func gain(at t: Double) -> Float {
      Float(Double(baseGain) * fadeEnvelope(at: t) * duckEnvelope(at: t))
    }

    var segments: [AudioGainSegment] = []
    segments.reserveCapacity(uniquePoints.count - 1)
    for i in 0..<(uniquePoints.count - 1) {
      let s = uniquePoints[i]
      let e = uniquePoints[i + 1]
      guard e > s else { continue }
      segments.append(AudioGainSegment(
        start: s,
        end: e,
        startGain: gain(at: s),
        endGain: gain(at: e)
      ))
    }
    return segments
  }
}

// MARK: - ソフトリミッタ付きタイムラインゲイン・オーディオタップ

/// 1.0 超のラウドネス正規化ブーストおよび時間変化するダッキングゲインをリアルタイム/書き出し双方へ適用するタップ。
/// `AVMutableAudioMixInputParameters.setVolume` は `[0, 1]` に制限されるため、ブーストやダッキング合成時に使用する。
final class AudioGainEnvelopeStorage: @unchecked Sendable {
  let segments: [AudioGainSegment]
  let defaultGain: Float
  var sampleRate: Double = 44_100
  var fallbackProcessedFrames: Int64 = 0

  init(segments: [AudioGainSegment], defaultGain: Float) {
    self.segments = segments
    self.defaultGain = defaultGain
  }

  func gain(atSeconds t: Double) -> Float {
    guard !segments.isEmpty else { return defaultGain }
    if let first = segments.first, t <= first.start { return first.startGain }
    for seg in segments {
      if t >= seg.start && t <= seg.end {
        let len = seg.end - seg.start
        guard len > 0 else { return seg.endGain }
        let ratio = Float(min(max((t - seg.start) / len, 0), 1))
        return seg.startGain + (seg.endGain - seg.startGain) * ratio
      }
    }
    return segments.last?.endGain ?? defaultGain
  }
}

nonisolated enum AudioGainEnvelopeTap: Sendable {
  /// 音割れ（ハードクリップ）を防ぐソフトリミッタの天井（-1.0 dBFS）。
  private static let limiterCeiling: Float = 0.89125

  static func makeAudioMixParameters(
    for track: AVAssetTrack,
    segments: [AudioGainSegment],
    defaultGain: Float
  ) -> AVMutableAudioMixInputParameters {
    let parameters = AVMutableAudioMixInputParameters(track: track)
    let box = AudioGainEnvelopeStorage(segments: segments, defaultGain: defaultGain)
    let clientInfo = UnsafeMutableRawPointer(Unmanaged.passRetained(box).toOpaque())

    var callbacks = MTAudioProcessingTapCallbacks(
      version: kMTAudioProcessingTapCallbacksVersion_0,
      clientInfo: clientInfo,
      init: envelopeTapInit,
      finalize: envelopeTapFinalize,
      prepare: envelopeTapPrepare,
      unprepare: nil,
      process: envelopeTapProcess
    )

    var tap: MTAudioProcessingTap?
    let status = MTAudioProcessingTapCreate(
      kCFAllocatorDefault,
      &callbacks,
      kMTAudioProcessingTapCreationFlag_PreEffects,
      &tap
    )
    if status == noErr, let tap {
      parameters.audioTapProcessor = tap
    } else {
      Unmanaged<AudioGainEnvelopeStorage>.fromOpaque(clientInfo).release()
      parameters.setVolume(min(max(defaultGain, 0), 1), at: .zero)
    }
    return parameters
  }

  fileprivate static func softClip(_ sample: Float) -> Float {
    let magnitude = abs(sample)
    guard magnitude > limiterCeiling else { return sample }
    let headroom = 1.0 - limiterCeiling
    let limited = limiterCeiling + headroom * tanh((magnitude - limiterCeiling) / headroom)
    return sample >= 0 ? limited : -limited
  }
}

private let envelopeTapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, tapStorageOut in
  tapStorageOut.pointee = clientInfo
}

private let envelopeTapFinalize: MTAudioProcessingTapFinalizeCallback = { tap in
  guard let storage = MTAudioProcessingTapGetStorage(tap) as UnsafeMutableRawPointer? else { return }
  Unmanaged<AudioGainEnvelopeStorage>.fromOpaque(storage).release()
}

private let envelopeTapPrepare: MTAudioProcessingTapPrepareCallback = { tap, _, processingFormat in
  guard let storage = MTAudioProcessingTapGetStorage(tap) as UnsafeMutableRawPointer? else { return }
  let box = Unmanaged<AudioGainEnvelopeStorage>.fromOpaque(storage).takeUnretainedValue()
  let rate = processingFormat.pointee.mSampleRate
  if rate.isFinite, rate > 0 {
    box.sampleRate = rate
  }
  box.fallbackProcessedFrames = 0
}

private let envelopeTapProcess: MTAudioProcessingTapProcessCallback = {
  tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in

  var timeRange = CMTimeRange.invalid
  let status = MTAudioProcessingTapGetSourceAudio(
    tap, numberFrames, bufferListInOut, flagsOut, &timeRange, numberFramesOut
  )
  guard status == noErr else { return }

  guard let storage = MTAudioProcessingTapGetStorage(tap) as UnsafeMutableRawPointer? else { return }
  let box = Unmanaged<AudioGainEnvelopeStorage>.fromOpaque(storage).takeUnretainedValue()

  let frameCount = Int(numberFramesOut.pointee)
  guard frameCount > 0 else { return }

  let sampleRate = box.sampleRate > 0 ? box.sampleRate : 44_100
  let startSeconds: Double
  if timeRange.isValid, timeRange.start.isValid, timeRange.start.seconds.isFinite {
    startSeconds = max(0, timeRange.start.seconds)
  } else {
    startSeconds = Double(box.fallbackProcessedFrames) / sampleRate
  }
  box.fallbackProcessedFrames += Int64(frameCount)

  let startGain = box.gain(atSeconds: startSeconds)
  let endGain = box.gain(atSeconds: startSeconds + Double(frameCount) / sampleRate)
  let buffers = UnsafeMutableAudioBufferListPointer(bufferListInOut)

  if buffers.count >= 2 {
    for channelIndex in 0..<buffers.count {
      applyEnvelopeGain(
        startGain: startGain,
        endGain: endGain,
        to: buffers[channelIndex],
        frameCount: frameCount,
        interleavedChannels: 1
      )
    }
  } else if let first = buffers.first {
    let channels = max(1, Int(first.mNumberChannels))
    applyEnvelopeGain(
      startGain: startGain,
      endGain: endGain,
      to: first,
      frameCount: frameCount,
      interleavedChannels: channels
    )
  }
}

private func applyEnvelopeGain(
  startGain: Float,
  endGain: Float,
  to buffer: AudioBuffer,
  frameCount: Int,
  interleavedChannels: Int
) {
  guard let data = buffer.mData else { return }
  let samples = data.assumingMemoryBound(to: Float.self)
  let totalFloatCapacity = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
  let framesToProcess = min(frameCount, totalFloatCapacity / max(1, interleavedChannels))
  guard framesToProcess > 0 else { return }

  let deltaGain = framesToProcess > 1 ? (endGain - startGain) / Float(framesToProcess - 1) : 0
  var frame = 0
  if interleavedChannels == 1 {
    while frame < framesToProcess {
      let gain = startGain + deltaGain * Float(frame)
      samples[frame] = AudioGainEnvelopeTap.softClip(samples[frame] * gain)
      frame += 1
    }
  } else {
    while frame < framesToProcess {
      let gain = startGain + deltaGain * Float(frame)
      let base = frame * interleavedChannels
      for c in 0..<interleavedChannels {
        samples[base + c] = AudioGainEnvelopeTap.softClip(samples[base + c] * gain)
      }
      frame += 1
    }
  }
}
