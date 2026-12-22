import Foundation

/// 再生画面で選ぶ自動テンポの種類（#143 / #149）。
nonisolated enum AdaptiveTempoMode: Hashable, Sendable {
  /// 自動テンポを使わない（選んだ再生速度のまま）。
  case off
  /// オートグライド（#143）。視聴の記録だけを使い，よく飛ばす区間を速く，よく見る区間を通常速度にする。
  case autoGlide
  /// 時間の予算（#149）。動画の尺に対する割合（例: 0.5 なら半分の時間）で観られるよう 0.9x〜3.0x で伸縮する。
  case budget(fraction: Double)

  /// 再生画面のメニューに並べる候補。
  static let menuChoices: [AdaptiveTempoMode] = [
    .off,
    .autoGlide,
    .budget(fraction: 0.75),
    .budget(fraction: 0.5),
    .budget(fraction: 1.0 / 3.0)
  ]

  /// メニューの文言。`durationSeconds` が分かっていれば予算の時間も添える。
  func title(durationSeconds: Double) -> String {
    switch self {
    case .off:
      return "オフ"
    case .autoGlide:
      return "オートグライド（よく飛ばす所を速く）"
    case .budget(let fraction):
      let percent = Int((fraction * 100).rounded())
      guard durationSeconds.isFinite, durationSeconds > 0 else {
        return "時間の予算 \(percent)%"
      }
      return "時間の予算 \(percent)%（\(Self.clockText(durationSeconds * fraction))で観る）"
    }
  }

  /// 「1:05:00」「12:30」の形。
  static func clockText(_ seconds: Double) -> String {
    let total = max(0, Int(seconds.rounded()))
    if total >= 3600 {
      return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
    return String(format: "%d:%02d", total / 60, total % 60)
  }
}

/// シーン抽出の解析結果を，可変テンポに要る形（区間ごとの盛り上がりと会話らしさ）へ縮めたもの（#149）。
///
/// 解析はシーン抽出と同じ `VideoAnalysisPipeline` を使う。結果は動画ごとに JSON で保存し，
/// 次に同じ動画で使うときは解析し直さない。
nonisolated struct TempoAnalysisSummary: Codable, Equatable, Sendable {
  /// 形式を変えたら上げる。古い形式の保存は読み捨てて解析し直す。
  static let currentVersion = 1

  let version: Int
  let videoID: UUID
  let durationSeconds: Double
  let binDurationSeconds: Double
  /// 区間ごとの盛り上がり（0〜1）。動画の中での順位に直してあるので，素材ごとの音量差に左右されない。
  let climaxScores: [Double]
  /// 区間ごとに「会話らしい」か。発話の途中で速くしないための減速ゲートに使う。
  let speechFlags: [Bool]

  func climaxScore(atSeconds time: Double) -> Double? {
    guard let index = binIndex(atSeconds: time, count: climaxScores.count) else { return nil }
    return climaxScores[index]
  }

  func hasSpeech(atSeconds time: Double) -> Bool {
    guard let index = binIndex(atSeconds: time, count: speechFlags.count) else { return false }
    return speechFlags[index]
  }

  private func binIndex(atSeconds time: Double, count: Int) -> Int? {
    guard count > 0, time.isFinite, binDurationSeconds > 0 else { return nil }
    return min(max(0, Int(max(0, time) / binDurationSeconds)), count - 1)
  }

  /// 解析結果から作る。
  ///
  /// - 盛り上がり: 区間に入る `FeatureVector.combinedScore` の平均を，動画内の順位（0〜1）へ直す。
  /// - 会話らしさ: 専用の音声区間検出（VAD）は無いので，音声の特徴から簡易に判定する。
  ///   無音ではなく，100〜1500Hz 帯（声の帯域）のエネルギーが平均並み以上で，しかも窓ごとに細かく揺れている
  ///   （音節の抑揚）区間を会話らしいとみなす。一定に鳴り続ける音楽や環境音は揺れが小さいので外れやすい。
  static func make(
    videoID: UUID,
    durationSeconds: Double,
    binDurationSeconds: Double,
    mergedFeatures: [FeatureVector],
    audioFeatures: [AudioFeaturePoint]
  ) -> TempoAnalysisSummary {
    let safeBin = max(0.5, binDurationSeconds.isFinite ? binDurationSeconds : 2)
    let safeDuration = max(safeBin, durationSeconds.isFinite ? durationSeconds : safeBin)
    let count = max(1, Int(ceil(safeDuration / safeBin)))

    func index(of time: Double) -> Int? {
      guard time.isFinite, time >= 0 else { return nil }
      return min(Int(time / safeBin), count - 1)
    }

    // 盛り上がり：区間ごとの平均。点の無い区間は前後から埋める。
    var sums = [Double](repeating: 0, count: count)
    var counts = [Int](repeating: 0, count: count)
    for feature in mergedFeatures {
      guard let idx = index(of: feature.time), feature.combinedScore.isFinite else { continue }
      sums[idx] += feature.combinedScore
      counts[idx] += 1
    }
    var averages: [Double?] = (0..<count).map { counts[$0] > 0 ? sums[$0] / Double(counts[$0]) : nil }
    fillGaps(&averages)
    let climax = rankNormalized(averages.map { $0 ?? 0.5 })

    // 会話らしさ
    let speech = detectSpeech(audioFeatures: audioFeatures, count: count, index: index(of:))

    return TempoAnalysisSummary(
      version: currentVersion,
      videoID: videoID,
      durationSeconds: safeDuration,
      binDurationSeconds: safeBin,
      climaxScores: climax,
      speechFlags: speech
    )
  }

  /// 無音とみなす RMS（およそ -40dBFS）。
  static let silenceRMS = 0.01
  /// 区間の窓のうち，声の帯域が鳴っている割合がこれ以上なら候補にする。
  static let speechActiveFraction = 0.5
  /// 区間の揺れ（隣の窓との差の平均）が動画全体の平均のこれ倍以上なら会話らしいとする。
  static let speechModulationRatio = 0.9

  private static func detectSpeech(
    audioFeatures: [AudioFeaturePoint],
    count: Int,
    index: (Double) -> Int?
  ) -> [Bool] {
    guard !audioFeatures.isEmpty else { return [Bool](repeating: false, count: count) }
    let globalModulation = audioFeatures.reduce(0.0) { $0 + abs($1.delta) } / Double(audioFeatures.count)
    var active = [Int](repeating: 0, count: count)
    var total = [Int](repeating: 0, count: count)
    var modulation = [Double](repeating: 0, count: count)
    for point in audioFeatures {
      guard let idx = index(point.time) else { continue }
      total[idx] += 1
      modulation[idx] += abs(point.delta)
      if point.rms >= silenceRMS, point.zScore >= -0.25 {
        active[idx] += 1
      }
    }
    return (0..<count).map { idx in
      guard total[idx] > 0 else { return false }
      let activeFraction = Double(active[idx]) / Double(total[idx])
      let meanModulation = modulation[idx] / Double(total[idx])
      let isModulated = globalModulation > 0 && meanModulation >= globalModulation * speechModulationRatio
      return activeFraction >= speechActiveFraction && isModulated
    }
  }

  /// nil の区間を，近い方の値で埋める（先頭・末尾は隣の値）。
  private static func fillGaps(_ values: inout [Double?]) {
    var last: Double?
    for i in values.indices {
      if let value = values[i] { last = value } else if let last { values[i] = last }
    }
    var next: Double?
    for i in values.indices.reversed() {
      if let value = values[i] { next = value } else if let next { values[i] = next }
    }
  }

  /// 値を動画内の順位（0〜1）へ直す。同じ値は同じ順位。すべて同じなら 0.5。
  static func rankNormalized(_ values: [Double]) -> [Double] {
    guard values.count > 1 else { return values.map { _ in 0.5 } }
    let sorted = values.sorted()
    guard let first = sorted.first, let last = sorted.last, last > first else {
      return values.map { _ in 0.5 }
    }
    let denominator = Double(values.count - 1)
    return values.map { value in
      // 同じ値の範囲の中央の順位を使う。
      let lower = sorted.firstIndex(where: { $0 >= value }) ?? 0
      let upper = sorted.lastIndex(where: { $0 <= value }) ?? lower
      return (Double(lower + upper) / 2) / denominator
    }
  }
}

/// 視聴の記録（`VideoHeatmapProfile`）と解析結果から，`AdaptiveTempoEngine` へ渡す区間を作る（#143 / #149）。
nonisolated enum TempoSegmentBuilder {
  /// テンポを決める区間の長さ（秒）。視聴の記録のビン幅（`VideoHeatmapProfile` の既定）に合わせる。
  static let binDurationSeconds = 2.0

  /// 時間の予算（#149）用。盛り上がりは解析結果，関心度は視聴の記録（無ければ 0.5），会話は解析結果。
  static func budgetSegments(
    durationSeconds: Double,
    profile: VideoHeatmapProfile?,
    analysis: TempoAnalysisSummary
  ) -> [TempoInputSegment] {
    bins(durationSeconds: durationSeconds).map { start, end in
      let mid = (start + end) / 2
      let heat = profile?.interestScore(atSeconds: mid) ?? 0.5
      return TempoInputSegment(
        startSeconds: start,
        endSeconds: end,
        climaxScore: analysis.climaxScore(atSeconds: mid) ?? 0.5,
        heatmapInterest: heat,
        hasSpeechVAD: analysis.hasSpeech(atSeconds: mid)
      )
    }
  }

  /// オートグライド（#143）用。**飛ばしたことのある区間だけ**を速くし，記録の無い区間と見返した区間は通常速度にする。
  /// そのため関心度 0.5 以上（未計測・見返し）は重要度 1 として扱う。解析結果があれば会話区間は速くしない。
  static func autoGlideSegments(
    durationSeconds: Double,
    profile: VideoHeatmapProfile?,
    analysis: TempoAnalysisSummary?
  ) -> [TempoInputSegment] {
    bins(durationSeconds: durationSeconds).map { start, end in
      let mid = (start + end) / 2
      let interest = profile?.interestScore(atSeconds: mid) ?? 0.5
      let importance = interest >= 0.5 ? 1.0 : max(0, interest / 0.5)
      return TempoInputSegment(
        startSeconds: start,
        endSeconds: end,
        climaxScore: importance,
        heatmapInterest: importance,
        hasSpeechVAD: analysis?.hasSpeech(atSeconds: mid) ?? false
      )
    }
  }

  /// オートグライドの計画。上限は 2.0x（`AVPlayer` で音声が安定して出る範囲）に抑える。
  static func autoGlidePlan(
    durationSeconds: Double,
    profile: VideoHeatmapProfile?,
    analysis: TempoAnalysisSummary?
  ) -> TempoPlan {
    AdaptiveTempoEngine.solveTempoPlan(
      segments: autoGlideSegments(durationSeconds: durationSeconds, profile: profile, analysis: analysis),
      targetDurationSeconds: nil,
      minRate: 1.0,
      maxRate: 2.0,
      maxRateSlopePerSecond: 0.8,
      autoGlideScale: 1.0
    )
  }

  /// 時間の予算の計画。0.9x〜3.0x で，尺 × `fraction` に収まるよう解く。
  static func budgetPlan(
    durationSeconds: Double,
    fraction: Double,
    profile: VideoHeatmapProfile?,
    analysis: TempoAnalysisSummary
  ) -> TempoPlan {
    let safeFraction = fraction.isFinite ? min(max(fraction, 0.2), 1.0) : 1.0
    return AdaptiveTempoEngine.solveTempoPlan(
      segments: budgetSegments(durationSeconds: durationSeconds, profile: profile, analysis: analysis),
      targetDurationSeconds: durationSeconds * safeFraction,
      minRate: AdaptiveTempoEngine.defaultMinRate,
      maxRate: AdaptiveTempoEngine.defaultMaxRate
    )
  }

  private static func bins(durationSeconds: Double) -> [(Double, Double)] {
    guard durationSeconds.isFinite, durationSeconds > 0 else { return [] }
    let count = max(1, Int(ceil(durationSeconds / binDurationSeconds)))
    return (0..<count).map { index in
      let start = Double(index) * binDurationSeconds
      return (start, min(durationSeconds, start + binDurationSeconds))
    }
  }
}

/// 計画から，いま再生へ当てる速度を決める（#143 / #149）。
///
/// - 区間の中央どうしを線形につなぎ，区間の境目で速度が段差にならないようにする。
/// - 先（`landingLookaheadSeconds`）に遅い区間があれば，そこへ入る前から減速しておく（減速着地）。
/// - 1 回の更新で動かす幅を `maxStepPerUpdate` に抑え，耳と目に分かる急な変速を避ける。
nonisolated struct TempoRateFollower: Sendable {
  var landingLookaheadSeconds: Double = 2.0
  var maxStepPerUpdate: Double = 0.25
  private(set) var currentRate: Double?

  init(landingLookaheadSeconds: Double = 2.0, maxStepPerUpdate: Double = 0.25) {
    self.landingLookaheadSeconds = landingLookaheadSeconds
    self.maxStepPerUpdate = maxStepPerUpdate
  }

  /// 計画が目指す速度（なめらかにする前）。
  static func targetRate(atSeconds time: Double, in plan: TempoPlan, lookahead: Double) -> Double? {
    guard !plan.points.isEmpty, time.isFinite else { return nil }
    let interpolated = interpolatedRate(atSeconds: time, in: plan)
    guard lookahead > 0 else { return interpolated }
    let ahead = AdaptiveTempoEngine.playbackRate(atSeconds: time + lookahead, in: plan)
    return min(interpolated, ahead)
  }

  static func interpolatedRate(atSeconds time: Double, in plan: TempoPlan) -> Double {
    let points = plan.points
    guard let first = points.first, let last = points.last else { return 1.0 }
    func center(_ point: TempoCurvePoint) -> Double { (point.startSeconds + point.endSeconds) / 2 }
    if time <= center(first) { return first.rate }
    if time >= center(last) { return last.rate }
    // 区間は時刻順に並んでいるので二分探索する。
    var low = 0
    var high = points.count - 1
    while low + 1 < high {
      let mid = (low + high) / 2
      if center(points[mid]) <= time { low = mid } else { high = mid }
    }
    let left = points[low]
    let right = points[high]
    let span = center(right) - center(left)
    guard span > 0 else { return left.rate }
    let t = (time - center(left)) / span
    return left.rate + (right.rate - left.rate) * t
  }

  /// 次に当てる速度。`startingRate` は追従を始めるときの速度（いまの再生速度）。
  mutating func nextRate(atSeconds time: Double, in plan: TempoPlan, startingRate: Double) -> Double? {
    guard let target = Self.targetRate(atSeconds: time, in: plan, lookahead: landingLookaheadSeconds) else {
      return nil
    }
    let current = currentRate ?? startingRate
    let step = max(0.01, maxStepPerUpdate)
    let next = current + min(max(target - current, -step), step)
    currentRate = next
    return next
  }

  /// シークや動画の切り替え・モード変更のあとに呼ぶ。次の更新はいまの再生速度から始める。
  mutating func reset() {
    currentRate = nil
  }
}
