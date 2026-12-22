import Foundation

/// 可変テンポ再生ソルバーへの区間入力（AI クライマックススコア＋HoldBoost 関心度＋発話 VAD）（#143 / #149）。
nonisolated struct TempoInputSegment: Equatable, Sendable {
  let startSeconds: Double
  let endSeconds: Double
  let climaxScore: Double
  let heatmapInterest: Double
  let hasSpeechVAD: Bool

  var duration: Double {
    max(0, endSeconds - startSeconds)
  }
}

nonisolated struct TempoCurvePoint: Equatable, Sendable {
  let startSeconds: Double
  let endSeconds: Double
  let rate: Double
}

nonisolated struct TempoPlan: Equatable, Sendable {
  let points: [TempoCurvePoint]
  let sourceDurationSeconds: Double
  let estimatedPlaybackDurationSeconds: Double

  var timeSavedSeconds: Double {
    max(0, sourceDurationSeconds - estimatedPlaybackDurationSeconds)
  }
}

/// オートグライド・ヒートリズム（#143）と Adaptive Tempo Flow（#149）を統合した可変テンポ計算エンジン。
/// - 発話区間（`hasSpeechVAD == true`）は早口聞き取り破綻を防ぐため常に `speechMaxRate`（既定 `1.05x`）以下に保護する。
/// - `targetDurationSeconds` 指定時は二分探索により予算時間に収束させ、勾配制限で滑らかに変速させる。
nonisolated enum AdaptiveTempoEngine: Sendable {
  static let defaultMinRate: Double = 0.9
  static let defaultMaxRate: Double = 3.0
  static let speechMaxRate: Double = 1.05

  static func solveTempoPlan(
    segments: [TempoInputSegment],
    targetDurationSeconds: Double? = nil,
    minRate: Double = defaultMinRate,
    maxRate: Double = defaultMaxRate,
    speechMaxRate: Double = speechMaxRate,
    maxRateSlopePerSecond: Double = 0.8,
    autoGlideScale: Double = 0.45
  ) -> TempoPlan {
    let validSegments = segments.filter { $0.duration > 0 }
    guard !validSegments.isEmpty else {
      return TempoPlan(points: [], sourceDurationSeconds: 0, estimatedPlaybackDurationSeconds: 0)
    }

    let safeMin = min(max(0.25, minRate), 4.0)
    let safeMax = min(max(safeMin, maxRate), 4.0)
    let safeSpeechCap = min(max(safeMin, speechMaxRate), safeMax)

    // 重要度（0 = 退屈・早送り履歴あり、1 = 高盛り上がり・見返し箇所）
    let importances = validSegments.map { seg -> Double in
      let climax = seg.climaxScore.isFinite ? min(max(seg.climaxScore, 0), 1) : 0.5
      let heat = seg.heatmapInterest.isFinite ? min(max(seg.heatmapInterest, 0), 1) : 0.5
      return min(max(0.6 * climax + 0.4 * heat, 0), 1)
    }

    func rawRates(scale: Double) -> [Double] {
      zip(validSegments, importances).map { seg, importance in
        let ceiling = seg.hasSpeechVAD ? safeSpeechCap : safeMax
        if seg.hasSpeechVAD {
          // 会話区間は極力 1.0x 付近に保つ。
          let raw = safeMin + (1.0 - importance) * scale * 0.25
          return min(max(raw, safeMin), ceiling)
        }
        let raw = safeMin + (1.0 - importance) * scale * (ceiling - safeMin)
        return min(max(raw, safeMin), ceiling)
      }
    }

    func smoothed(_ rates: [Double]) -> [Double] {
      guard rates.count > 1, maxRateSlopePerSecond > 0 else { return rates }
      var result = rates
      // Forward pass: 最大立ち上がり勾配を制限
      for i in 1..<result.count {
        let dt = max(0.1, validSegments[i - 1].duration)
        let maxStep = maxRateSlopePerSecond * dt
        result[i] = min(result[i], result[i - 1] + maxStep)
        result[i] = max(result[i], result[i - 1] - maxStep)
      }
      // Backward pass: 次の遅い/会話区間へ向かって手前から滑らかに減速させる
      for i in stride(from: result.count - 2, through: 0, by: -1) {
        let dt = max(0.1, validSegments[i].duration)
        let maxStep = maxRateSlopePerSecond * dt
        result[i] = min(result[i], result[i + 1] + maxStep)
        result[i] = max(result[i], result[i + 1] - maxStep)
        let cap = validSegments[i].hasSpeechVAD ? safeSpeechCap : safeMax
        result[i] = min(max(result[i], safeMin), cap)
      }
      return result
    }

    func estimatedDuration(for rates: [Double]) -> Double {
      zip(validSegments, rates).reduce(0.0) { acc, pair in
        acc + pair.0.duration / max(0.1, pair.1)
      }
    }

    let finalRates: [Double]
    if let target = targetDurationSeconds, target.isFinite, target > 0 {
      var low = 0.0
      var high = 4.0
      for _ in 0..<40 {
        let mid = 0.5 * (low + high)
        let est = estimatedDuration(for: smoothed(rawRates(scale: mid)))
        if est > target {
          low = mid
        } else {
          high = mid
        }
      }
      finalRates = smoothed(rawRates(scale: 0.5 * (low + high)))
    } else {
      // オートグライドモード（予算未指定）：既定は通常よりやや抑えめの緩急 (0.9x 〜 ~1.8x)。
      // 再生画面のオートグライドは `autoGlideScale: 1` で，飛ばしてきた区間だけを上限近くまで上げる。
      let scale = autoGlideScale.isFinite ? min(max(autoGlideScale, 0), 4) : 0.45
      finalRates = smoothed(rawRates(scale: scale))
    }

    let points = zip(validSegments, finalRates).map { seg, rate in
      TempoCurvePoint(startSeconds: seg.startSeconds, endSeconds: seg.endSeconds, rate: rate)
    }
    let sourceTotal = validSegments.reduce(0.0) { $0 + $1.duration }
    let playbackTotal = estimatedDuration(for: finalRates)
    return TempoPlan(
      points: points,
      sourceDurationSeconds: sourceTotal,
      estimatedPlaybackDurationSeconds: playbackTotal
    )
  }

  static func playbackRate(atSeconds time: Double, in plan: TempoPlan) -> Double {
    guard !plan.points.isEmpty, time.isFinite else { return 1.0 }
    if time <= plan.points[0].startSeconds { return plan.points[0].rate }
    for point in plan.points {
      if time >= point.startSeconds && time <= point.endSeconds {
        return point.rate
      }
    }
    return plan.points.last?.rate ?? 1.0
  }
}
