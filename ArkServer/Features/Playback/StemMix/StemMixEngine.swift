import Combine
import Foundation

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
final class LivingPauseController: ObservableObject {
  @Published var isEnabled: Bool = true {
    didSet {
      if !isEnabled && isActive {
        exitPause()
      }
    }
  }
  @Published private(set) var isActive: Bool = false
  @Published private(set) var ambientLoopGain: Float = 0
  @Published private(set) var microZoomScale: Double = 1.0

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
