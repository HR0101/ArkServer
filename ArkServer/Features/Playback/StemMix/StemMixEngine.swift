import Combine
import Foundation
import Observation

// MARK: - ステム・クロススプリット (#138)

/// 分割比較プレイヤーにおけるボーカル／伴奏ステム配合モード（#138）。
nonisolated enum StemCrossSplitMode: String, Codable, CaseIterable, Hashable, Sendable {
  case blend
  case vocalLockSwapLeft
  case vocalLockSwapRight

  var displayName: String {
    switch self {
    case .blend: return "標準ミックス"
    case .vocalLockSwapLeft: return "左ボーカル固定（右演奏スワップ）"
    case .vocalLockSwapRight: return "右ボーカル固定（左演奏スワップ）"
    }
  }
}

/// 等パワー曲線で計算された左右トラックのステムゲイン。
nonisolated struct StemCrossSplitGains: Equatable, Sendable {
  let leftVocal: Float
  let leftAccompaniment: Float
  let rightVocal: Float
  let rightAccompaniment: Float
}

nonisolated enum StemCrossSplitCalculator: Sendable {
  /// 分割比率 `splitRatio`（0 = 完全に左、1 = 完全に右）から、
  /// 等パワー曲線（`cos` / `sin`）による各ステムゲインを算出する。
  /// ボーカル固定モードでは位相干渉（コムフィルタ効果）を防ぐため、他方のボーカルを完全に 0 にミュートする。
  static func gains(splitRatio: Double, mode: StemCrossSplitMode) -> StemCrossSplitGains {
    let clamped = splitRatio.isFinite ? min(max(splitRatio, 0), 1) : 0.5
    let theta = clamped * (.pi / 2.0)
    let leftGain = Float(cos(theta))
    let rightGain = Float(sin(theta))

    switch mode {
    case .blend:
      return StemCrossSplitGains(
        leftVocal: leftGain,
        leftAccompaniment: leftGain,
        rightVocal: rightGain,
        rightAccompaniment: rightGain
      )
    case .vocalLockSwapLeft:
      return StemCrossSplitGains(
        leftVocal: 1.0,
        leftAccompaniment: leftGain,
        rightVocal: 0.0,
        rightAccompaniment: rightGain
      )
    case .vocalLockSwapRight:
      return StemCrossSplitGains(
        leftVocal: 0.0,
        leftAccompaniment: leftGain,
        rightVocal: 1.0,
        rightAccompaniment: rightGain
      )
    }
  }
}

// MARK: - Stem-Aware Dynamic Mix & Fallback (#144)

/// 声 / BGM / 環境音の 3 ステムフェーダー設定（0〜1.5）。
nonisolated struct StemFaderLevels: Codable, Equatable, Sendable {
  var voice: Float
  var bgm: Float
  var ambience: Float

  init(voice: Float = 1.0, bgm: Float = 1.0, ambience: Float = 1.0) {
    self.voice = Self.clamp(voice)
    self.bgm = Self.clamp(bgm)
    self.ambience = Self.clamp(ambience)
  }

  private static func clamp(_ v: Float) -> Float {
    v.isFinite ? min(max(v, 0), 1.5) : 1.0
  }
}

/// Auto-Focus 適用後の動的ミックス出力ゲインおよびステレオ空間幅。
nonisolated struct DynamicStemOutput: Equatable, Sendable {
  let voiceGain: Float
  let bgmGain: Float
  let ambienceGain: Float
  let stereoWidth: Float
}

nonisolated enum StemDynamicMixer: Sendable {
  /// 発話活性度・クライマックス盛り上がりスコアとフェーダー値から最終ミックスゲインと空間幅を計算する。
  static func resolve(
    levels: StemFaderLevels,
    autoFocusEnabled: Bool,
    speechActivity: Double,
    climaxEnergy: Double
  ) -> DynamicStemOutput {
    let speech = speechActivity.isFinite ? min(max(speechActivity, 0), 1) : 0
    let climax = climaxEnergy.isFinite ? min(max(climaxEnergy, 0), 1) : 0

    guard autoFocusEnabled else {
      return DynamicStemOutput(
        voiceGain: levels.voice,
        bgmGain: levels.bgm,
        ambienceGain: levels.ambience,
        stereoWidth: 1.0
      )
    }

    // 発話活性が 0.35 を超えると声を最大 +20% 強調し、BGM を最大 -35% ダッキングする。
    let speechStrength = max(0, (speech - 0.35) / 0.65)
    let voiceMultiplier = Float(1.0 + 0.20 * speechStrength)
    let bgmMultiplier = Float(1.0 - 0.35 * speechStrength)
    // クライマックス（> 0.6）でステレオ幅を 1.0 -> 1.35 へ拡張する。
    let climaxStrength = max(0, (climax - 0.60) / 0.40)
    let stereoWidth = Float(1.0 + 0.35 * climaxStrength)

    return DynamicStemOutput(
      voiceGain: levels.voice * voiceMultiplier,
      bgmGain: levels.bgm * bgmMultiplier,
      ambienceGain: levels.ambience,
      stereoWidth: stereoWidth
    )
  }

  /// シーク先の未分離区間においてオリジナル音声からステム分離キャッシュへクロスフェード移行する。
  static func fallbackCrossfadeGains(stemReadyProgress: Double) -> (originalGain: Float, stemGain: Float) {
    let p = stemReadyProgress.isFinite ? min(max(stemReadyProgress, 0), 1) : 0
    let theta = p * (.pi / 2.0)
    return (originalGain: Float(cos(theta)), stemGain: Float(sin(theta)))
  }
}

// MARK: - Living Pause 一時停止余韻コントローラ (#144)

/// 一時停止中に環境音／BGM の小音量ループと穏やかな微ズーム余韻を保つコントローラ（#144）。
@MainActor
@Observable
final class LivingPauseController {
  var isEnabled: Bool = true {
    didSet {
      if !isEnabled && isActive {
        exitPause()
      }
    }
  }
  private(set) var isActive: Bool = false
  private(set) var ambientLoopGain: Float = 0
  private(set) var microZoomScale: Double = 1.0

  static let activeAmbientGain: Float = 0.28
  static let activeMicroZoomScale: Double = 1.035

  init(isEnabled: Bool = true) {
    self.isEnabled = isEnabled
  }

  func enterPause(reduceMotion: Bool) {
    guard isEnabled else {
      exitPause()
      return
    }
    isActive = true
    ambientLoopGain = Self.activeAmbientGain
    microZoomScale = reduceMotion ? 1.0 : Self.activeMicroZoomScale
  }

  func exitPause() {
    isActive = false
    ambientLoopGain = 0
    microZoomScale = 1.0
  }
}

// MARK: - 再生中のステムミックスの目標値（#138 / #144 共通）

/// ステムミキサーが 1 本の動画の音へ掛ける目標値。画面ごとの決め方（フェーダー・分割比較）をここへ揃える。
nonisolated struct StemMixTarget: Equatable, Sendable {
  /// 分けた声に掛けるゲイン。
  var voice: Float
  /// 分けた音楽（BGM・伴奏）に掛けるゲイン。
  var music: Float
  /// 分けた効果音（環境音）に掛けるゲイン。
  var effects: Float
  /// 音楽・効果音のステレオの広がり（1 = そのまま）。
  var stereoWidth: Float
  /// 分けた音を使わないとき（分離が済んでいない区間など）に、元の音を鳴らす割合。
  var original: Float
  /// 分けた音を使ってよいか。false なら、分離済みの区間でも元の音で鳴らす。
  var useStems: Bool

  /// 元の音をそのまま鳴らす。
  static let passthrough = StemMixTarget(voice: 1, music: 1, effects: 1, stereoWidth: 1, original: 1, useStems: false)

  /// 通常再生のフェーダー（#144）から。分けた音が使えない区間は、元の音をそのまま鳴らす。
  init(dynamic output: DynamicStemOutput) {
    self.init(
      voice: output.voiceGain, music: output.bgmGain, effects: output.ambienceGain,
      stereoWidth: output.stereoWidth, original: 1, useStems: true
    )
  }

  init(voice: Float, music: Float, effects: Float, stereoWidth: Float, original: Float, useStems: Bool) {
    self.voice = voice
    self.music = music
    self.effects = effects
    self.stereoWidth = stereoWidth
    self.original = original
    self.useStems = useStems
  }
}

/// 分割比較（#138）で、左右それぞれの動画に掛ける目標値を決める。
nonisolated enum StemCrossSplitTargets: Sendable {
  /// - Parameters:
  ///   - leftVisibleFraction: 画面のうち左の動画が見えている割合（0〜1、境界ハンドルの位置）。
  ///   - mode: 配合モード。
  ///   - stemsEnabled: 分けた音を使う設定か。
  ///   - bothStemsReady: 左右とも、いまの再生位置の分離が済んでいるか。
  /// - Returns: 左・右の目標値。
  ///
  /// 片方のボーカルだけを残すモードは、両方の分離が済んでいるときだけ効かせる。片方が元の音のままだと、
  /// 消したはずのボーカルが元の音に混ざって鳴ってしまう（同じ歌が二重になり、コムフィルタのように濁る）。
  /// そのときは、両方とも元の音を境界の位置で配合する。
  static func targets(
    leftVisibleFraction: Double,
    mode: StemCrossSplitMode,
    stemsEnabled: Bool,
    bothStemsReady: Bool
  ) -> (left: StemMixTarget, right: StemMixTarget) {
    let fraction = leftVisibleFraction.isFinite ? min(max(leftVisibleFraction, 0), 1) : 0.5
    // 計算器の分割比率は「0 = 完全に左、1 = 完全に右」。左が全部見えている（fraction = 1）ときが 0。
    let splitRatio = 1 - fraction
    let blend = StemCrossSplitCalculator.gains(splitRatio: splitRatio, mode: .blend)
    let modeAllowed = mode == .blend || bothStemsReady
    let useStems = stemsEnabled && modeAllowed
    let gains = StemCrossSplitCalculator.gains(splitRatio: splitRatio, mode: modeAllowed ? mode : .blend)
    let left = StemMixTarget(
      voice: gains.leftVocal, music: gains.leftAccompaniment, effects: gains.leftAccompaniment,
      stereoWidth: 1, original: blend.leftAccompaniment, useStems: useStems
    )
    let right = StemMixTarget(
      voice: gains.rightVocal, music: gains.rightAccompaniment, effects: gains.rightAccompaniment,
      stereoWidth: 1, original: blend.rightAccompaniment, useStems: useStems
    )
    return (left, right)
  }
}

// MARK: - 事前分離の区切り方（#144）

/// 動画の音を、一定の長さの区間に区切って順に分ける計画。
///
/// 長い動画を一度に分けると、終わるまで何も使えず、メモリも大きく使う。区間ごとに分けて保存し、
/// 済んだ区間から使う。いま観ている位置の区間を先に分け、そこから先へ進み、最後に先頭側へ戻る。
nonisolated struct StemChunkPlan: Equatable, Sendable {
  let duration: Double
  let chunkLength: Double
  /// 最後の区間がこれより短くなるなら、1 つ前の区間へ含める（短すぎる音は声の判定ができない）。
  static let minimumTail: Double = 2

  init(duration: Double, chunkLength: Double = 20) {
    self.duration = duration.isFinite ? max(duration, 0) : 0
    self.chunkLength = chunkLength.isFinite && chunkLength > 0 ? chunkLength : 20
  }

  var count: Int {
    guard duration > 0 else { return 0 }
    var n = Int((duration / chunkLength).rounded(.up))
    if n > 1, duration - Double(n - 1) * chunkLength < Self.minimumTail { n -= 1 }
    return max(n, 1)
  }

  /// `index` 番目の区間（秒）。
  func range(at index: Int) -> (start: Double, end: Double) {
    let start = Double(index) * chunkLength
    let end = index >= count - 1 ? duration : min(duration, start + chunkLength)
    return (start, end)
  }

  /// `time` を含む区間の番号。範囲外なら nil。
  func index(containing time: Double) -> Int? {
    guard count > 0, time.isFinite, time >= 0, time <= duration else { return nil }
    return min(Int(time / chunkLength), count - 1)
  }

  /// 次に分ける区間。`priorityTime` の区間から先へ探し、無ければ先頭から探す。全部済んでいれば nil。
  func nextIndex(excluding done: Set<Int>, priorityTime: Double) -> Int? {
    guard count > 0 else { return nil }
    let first = index(containing: min(max(priorityTime.isFinite ? priorityTime : 0, 0), duration)) ?? 0
    for index in first..<count where !done.contains(index) { return index }
    for index in 0..<first where !done.contains(index) { return index }
    return nil
  }
}

// MARK: - 声の度合い・盛り上がりの時系列（Auto-Focus 用，#144）

/// 再生位置での声の度合いと、盛り上がりの度合い（どちらも 0〜1）。
nonisolated struct StemActivitySample: Equatable, Sendable {
  var speech: Double
  var climax: Double

  static let neutral = StemActivitySample(speech: 0, climax: 0)
}

/// 分けた音から測った、一定間隔ごとの声・音楽・効果音の強さ。Auto-Focus はこれを再生位置で引く。
nonisolated struct StemActivityTimeline: Equatable, Sendable {
  static let windowSeconds: Double = 0.5

  /// 1 窓ぶんの強さ（RMS）。
  nonisolated struct Levels: Equatable, Sendable {
    var voice: Float
    var music: Float
    var effects: Float
  }

  private(set) var windows: [Int: Levels] = [:]
  /// 盛り上がりの基準にする強さ（測れた窓の強さの 90 パーセンタイル）。
  private(set) var reference: Float = 0

  /// `startTime` から始まる区間の窓ごとの強さを登録する。
  mutating func record(startTime: Double, levels: [Levels]) {
    let first = Int((startTime / Self.windowSeconds).rounded())
    for (offset, value) in levels.enumerated() {
      windows[first + offset] = value
    }
    let totals = windows.values.map(Self.total).sorted()
    reference = totals.isEmpty ? 0 : totals[min(totals.count - 1, Int(Double(totals.count) * 0.9))]
  }

  func sample(at time: Double) -> StemActivitySample {
    guard time.isFinite, let levels = windows[Int(time / Self.windowSeconds)] else { return .neutral }
    let voicePower = levels.voice * levels.voice
    let restPower = levels.music * levels.music + levels.effects * levels.effects
    let power = voicePower + restPower
    let speech = power > 1e-10 ? Double(voicePower / power) : 0
    let climax = reference > 1e-6 ? Double(min(Self.total(levels) / reference, 1)) : 0
    return StemActivitySample(speech: speech, climax: climax)
  }

  private static func total(_ levels: Levels) -> Float {
    (levels.voice * levels.voice + levels.music * levels.music + levels.effects * levels.effects).squareRoot()
  }

  /// 3 つの成分の音（同じ長さ・同じサンプルレートのモノラル相当）から窓ごとの RMS を測る。
  static func levels(voice: [Float], music: [Float], effects: [Float], sampleRate: Double) -> [Levels] {
    let window = max(1, Int(sampleRate * windowSeconds))
    let count = min(voice.count, music.count, effects.count)
    guard count > 0 else { return [] }
    var result: [Levels] = []
    var start = 0
    while start < count {
      let end = min(count, start + window)
      result.append(Levels(
        voice: rms(voice, start, end), music: rms(music, start, end), effects: rms(effects, start, end)
      ))
      start = end
    }
    return result
  }

  private static func rms(_ samples: [Float], _ start: Int, _ end: Int) -> Float {
    guard end > start else { return 0 }
    var sum: Float = 0
    for index in start..<end { sum += samples[index] * samples[index] }
    return (sum / Float(end - start)).squareRoot()
  }
}

// MARK: - Living Pause のループ範囲（#144）

nonisolated enum StemLivingPauseLoop: Sendable {
  /// 余韻としてループさせる長さ（秒）。
  static let length: Double = 8
  /// これより短い範囲しか取れないときは、区間の先頭から取る。
  static let minimumLength: Double = 2

  /// 一時停止した位置の直前の音をループさせる。分けた音は区間ごとのファイルなので、
  /// 一時停止した位置を含む区間の中から選ぶ。返す開始位置は区間の先頭からの秒数。
  static func window(pauseTime: Double, chunkStart: Double, chunkEnd: Double) -> (start: Double, duration: Double)? {
    guard pauseTime.isFinite, chunkEnd > chunkStart else { return nil }
    let chunkLength = chunkEnd - chunkStart
    let end = min(max(pauseTime, chunkStart), chunkEnd)
    let start = max(chunkStart, end - length)
    if end - start >= minimumLength {
      return (start - chunkStart, end - start)
    }
    let fallback = min(length, chunkLength)
    guard fallback >= minimumLength else { return nil }
    return (0, fallback)
  }
}
