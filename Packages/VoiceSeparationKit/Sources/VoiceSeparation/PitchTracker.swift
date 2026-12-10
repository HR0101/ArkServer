import Foundation

/// 時間枠ごとの声の高さ。`frequencies` が 0 の枠は、声が無い（または高さが分からない）。
struct PitchTrack {
  /// 基本周波数（Hz）。声が無い枠は 0。
  var frequencies: [Float]
  /// 選んだ高さでの「倍音の山と谷の差」（対数振幅、nat）。声が無い枠は 0。
  var strengths: [Float]
}

/// 倍音が等間隔に並んでいる所を探して、声の基本周波数を追う。
///
/// 各候補の周波数 f について「f の整数倍の位置の山」と「その中間の位置の山」の差を、倍音ごとに平均する。
/// 雑音や衝撃音は山と谷の差が出ないので 0 付近になり、声のように倍音が並ぶ音だけが大きくなる。
/// そのあと時間方向に最もつながりのよい高さの流れをビタビ法で選び、声の有無も同時に決める。
struct PitchTracker {
  let configuration: VoiceSeparationConfiguration
  let sampleRate: Double
  let fftSize: Int

  /// 1 オクターブを刻む候補の数。
  private static let stepsPerOctave = 48.0
  /// 1 枠で動ける候補の幅。声の高さは 1 枠（約 20ms）で数％までしか変わらない。
  private static let maximumJump = 6
  /// 声らしさを測るのに最低限使う倍音の数（少なすぎると、雑音の偶然の並びを声と誤る）。
  private static let minimumHarmonicCount = 6

  private struct HarmonicRange {
    let peakLow: Int32
    let peakHigh: Int32
    let valleyLow: Int32
    let valleyHigh: Int32
    let weight: Float
  }

  private struct CandidateSpan {
    let frequency: Double
    let start: Int
    let count: Int
    let totalWeight: Float
    let tilt: Float
  }

  private func makeCandidates(bins: Int) -> (spans: [CandidateSpan], ranges: [HarmonicRange]) {
    let binHz = sampleRate / Double(fftSize)
    let octaves = log2(configuration.maximumPitch / configuration.minimumPitch)
    let count = Int(octaves * Self.stepsPerOctave) + 1
    var spans: [CandidateSpan] = []
    var ranges: [HarmonicRange] = []
    spans.reserveCapacity(count)
    ranges.reserveCapacity(count * 24)

    let limit = min(configuration.pitchSearchLimit / binHz, Double(bins - 2))
    let maxBin = Int32(max(0, bins - 1))

    for index in 0..<count {
      let frequency = configuration.minimumPitch * pow(2, Double(index) / Self.stepsPerOctave)
      let spacing = frequency / binHz
      let start = ranges.count
      var weightSum: Float = 0
      var harmonic = 1
      while true {
        let peakCenter = Double(harmonic) * spacing
        let valleyCenter = (Double(harmonic) + 0.5) * spacing
        if valleyCenter > limit { break }
        let tolerance = min(max(1.0, 0.012 * peakCenter), 0.3 * spacing)
        let weight = Float(1 / Double(harmonic).squareRoot())
        ranges.append(
          HarmonicRange(
            peakLow: min(max(0, Int32((peakCenter - tolerance).rounded())), maxBin),
            peakHigh: min(max(0, Int32((peakCenter + tolerance).rounded())), maxBin),
            valleyLow: min(max(0, Int32((valleyCenter - tolerance).rounded())), maxBin),
            valleyHigh: min(max(0, Int32((valleyCenter + tolerance).rounded())), maxBin),
            weight: weight
          )
        )
        weightSum += weight
        harmonic += 1
      }
      let tilt = configuration.lowPitchBias * Float(log2(frequency / configuration.minimumPitch))
      spans.append(
        CandidateSpan(
          frequency: frequency,
          start: start,
          count: ranges.count - start,
          totalWeight: weightSum,
          tilt: tilt
        )
      )
    }
    return (spans, ranges)
  }

  /// - Parameters:
  ///   - logMagnitude: 時間枠×ビンの対数振幅（`frames * bins`）。
  ///   - activity: 時間枠ごとの声の度合い（0...1）。nil なら全部を 1 とみなす。
  func track(logMagnitude: [Float], frames: Int, bins: Int, activity: [Float]?) -> PitchTrack {
    guard frames > 0, bins > 0 else { return PitchTrack(frequencies: [], strengths: []) }
    let (spans, ranges) = makeCandidates(bins: bins)
    let count = spans.count
    guard count > 0 else {
      return PitchTrack(frequencies: [Float](repeating: 0, count: frames), strengths: [Float](repeating: 0, count: frames))
    }

    // 1. 枠ごと・候補ごとの、倍音の山と谷の差（UnsafeBufferPointer で境界検査を省く）。
    var salience = [Float](repeating: 0, count: frames * count)
    logMagnitude.withUnsafeBufferPointer { logBuf in
      spans.withUnsafeBufferPointer { spanBuf in
        ranges.withUnsafeBufferPointer { rangeBuf in
          salience.withUnsafeMutableBufferPointer { salBuf in
            guard let logPtr = logBuf.baseAddress,
                  let spanPtr = spanBuf.baseAddress,
                  let rangePtr = rangeBuf.baseAddress,
                  let salPtr = salBuf.baseAddress else { return }

            for frame in 0..<frames {
              let rowPtr = logPtr + (frame * bins)
              let salRow = salPtr + (frame * count)
              for index in 0..<count {
                let candidate = spanPtr[index]
                guard candidate.totalWeight > 0 else { continue }
                let hCount = candidate.count
                let hStart = candidate.start
                let minimumCount = min(Self.minimumHarmonicCount, hCount)
                var cumulative: Float = 0
                var weightSum: Float = 0
                var best = -Float.infinity

                for position in 0..<hCount {
                  let h = rangePtr[hStart + position]
                  var peak = -Float.infinity
                  var b = Int(h.peakLow)
                  let peakEnd = Int(h.peakHigh)
                  while b <= peakEnd {
                    let v = rowPtr[b]
                    if v > peak { peak = v }
                    b += 1
                  }
                  var valley = -Float.infinity
                  b = Int(h.valleyLow)
                  let valleyEnd = Int(h.valleyHigh)
                  while b <= valleyEnd {
                    let v = rowPtr[b]
                    if v > valley { valley = v }
                    b += 1
                  }
                  if peak.isFinite && valley.isFinite {
                    cumulative += h.weight * (peak - valley)
                  }
                  weightSum += h.weight
                  if position + 1 >= minimumCount {
                    let mean = cumulative / weightSum
                    if mean > best { best = mean }
                  }
                }
                salRow[index] = (best.isFinite ? best : 0) - candidate.tilt
              }
            }
          }
        }
      }
    }

    // 2. ビタビ法。状態は「各候補の高さ」と「声なし」。
    let unvoiced = count
    let states = count + 1
    let threshold = configuration.voicingThreshold
    let switchCost = threshold * 0.5
    let stepCost = configuration.pitchChangePenalty * 0.05
    var previous = [Float](repeating: 0, count: states)
    var current = [Float](repeating: 0, count: states)
    var back = [Int16](repeating: 0, count: frames * states)
    let negativeInfinity = -Float.greatestFiniteMagnitude

    for frame in 0..<frames {
      let act = activity?[frame] ?? 1
      // 声の度合いが低い所では、声と認めるのに強い証拠を求める（声なしの得点を上げる）。
      let unvoicedScore = threshold * (1 + configuration.activityInfluence * 2 * (1 - act))

      if frame == 0 {
        for index in 0..<count { current[index] = salience[index] }
        current[unvoiced] = unvoicedScore
        for index in 0..<states { back[index] = Int16(index) }
      } else {
        var bestVoiced = negativeInfinity
        var bestVoicedIndex = 0
        for index in 0..<count where previous[index] > bestVoiced {
          bestVoiced = previous[index]
          bestVoicedIndex = index
        }
        let salBase = frame * count
        let backBase = frame * states
        for index in 0..<count {
          var best = negativeInfinity
          var from = index
          let low = max(0, index - Self.maximumJump)
          let high = min(count - 1, index + Self.maximumJump)
          for other in low...high {
            let score = previous[other] - stepCost * Float(abs(other - index))
            if score > best { best = score; from = other }
          }
          let fromUnvoiced = previous[unvoiced] - switchCost
          if fromUnvoiced > best { best = fromUnvoiced; from = unvoiced }
          current[index] = best + salience[salBase + index]
          back[backBase + index] = Int16(from)
        }
        var best = previous[unvoiced]
        var from = unvoiced
        if bestVoiced - switchCost > best { best = bestVoiced - switchCost; from = bestVoicedIndex }
        current[unvoiced] = best + unvoicedScore
        back[backBase + unvoiced] = Int16(from)
      }
      swap(&previous, &current)
    }

    // 3. 最後から辿って、高さの流れを取り出す。
    var state = 0
    var bestScore = negativeInfinity
    for index in 0..<states where previous[index] > bestScore {
      bestScore = previous[index]
      state = index
    }
    var frequencies = [Float](repeating: 0, count: frames)
    var strengths = [Float](repeating: 0, count: frames)
    for frame in stride(from: frames - 1, through: 0, by: -1) {
      if state != unvoiced {
        frequencies[frame] = Float(spans[state].frequency)
        strengths[frame] = salience[frame * count + state]
      }
      state = Int(back[frame * states + state])
    }
    return PitchTrack(frequencies: frequencies, strengths: strengths)
  }
}
