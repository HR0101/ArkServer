#if canImport(Accelerate)
import Accelerate
#endif
import Foundation

/// 声の高さの流れ（診断や表示に使う）。
public struct PitchContour: Equatable, Sendable {
  /// 各時間枠の中心の時刻（秒）。
  public var times: [Double]
  /// 基本周波数（Hz）。声が無い枠は 0。
  public var frequencies: [Float]
  /// 声らしさ（倍音の山と谷の差、対数振幅 nat）。声が無い枠は 0。
  public var strengths: [Float]

  /// 声がある枠の割合（0...1）。
  public var voicedRatio: Double {
    guard !frequencies.isEmpty else { return 0 }
    return Double(frequencies.filter { $0 > 0 }.count) / Double(frequencies.count)
  }
}

/// 声の分離結果。`voice + background` は入力にほぼ一致する。
public struct SeparationResult: Sendable {
  /// 取り除いた声。
  public var voice: AudioSignal
  /// 声を取り除いた残り（効果音・環境音・音楽など）。
  public var background: AudioSignal
  public var pitch: PitchContour
}

/// 人の声と、それ以外の音を分ける。
///
/// 学習済みのモデルは使わず、声の倍音（基本周波数の整数倍に並ぶ山）を信号処理で見つけて削る。
/// ステレオ入力時は Mid/Side 分離で中央定位の声を中心に除去し、左右に振られた効果音を残す。
/// また 2D HPSS により、声と重なって鳴る突発的・広帯域な効果音を保護する。
public struct VoiceSeparator: Sendable {
  public var configuration: VoiceSeparationConfiguration

  /// 息の音を弱める周波数の下限（Hz）。これより下には声の本体があり、倍音として別に扱う。
  private static let breathLowestFrequency = 1_500.0

  public init(configuration: VoiceSeparationConfiguration = VoiceSeparationConfiguration()) {
    self.configuration = configuration
  }

  /// - Parameters:
  ///   - signal: 分けたい音。ステレオなら既定で Mid/Side 分離を使い、中央定位の声だけを中心に削る。
  ///   - voiceActivity: 時間ごとの声の度合い（`VoiceActivity`）。与えると、声が無いと分かっている区間を壊さない。
  public func separate(_ signal: AudioSignal, voiceActivity: VoiceActivity? = nil) -> SeparationResult {
    let frameCount = signal.frameCount
    guard frameCount > 0, signal.sampleRate > 0 else {
      return SeparationResult(
        voice: AudioSignal(sampleRate: signal.sampleRate, channels: signal.channels.map { _ in [] }),
        background: signal,
        pitch: PitchContour(times: [], frequencies: [], strengths: [])
      )
    }

    let stft = STFT(fftSize: configuration.fftSize, hop: configuration.hopSize)
    let frames = stft.frameCount(forLength: frameCount)
    let bins = stft.bins

    let isStereoMidSide = signal.channels.count == 2 && configuration.usesMidSideStereo
    let midSamples: [Float]
    let sideSamples: [Float]?
    if isStereoMidSide {
      let left = signal.channels[0]
      let right = signal.channels[1]
      midSamples = AudioSignal.scale(AudioSignal.add(left, right), by: 0.5)
      sideSamples = AudioSignal.scale(AudioSignal.subtract(left, right), by: 0.5)
    } else {
      midSamples = signal.monoMix()
      sideSamples = nil
    }

    var decisionSpectrogram = stft.analyze(midSamples)
    let magnitude = decisionSpectrogram.magnitudes()

    let peak: Float
    #if canImport(Accelerate)
    if magnitude.isEmpty {
      peak = 0
    } else {
      var p: Float = 0
      magnitude.withUnsafeBufferPointer { ptr in
        vDSP_maxv(ptr.baseAddress!, 1, &p, vDSP_Length(magnitude.count))
      }
      peak = p
    }
    #else
    peak = magnitude.max() ?? 0
    #endif

    let floorLevel = max(peak * 1e-4, 1e-9)
    let logMagnitude = AudioSignal.logFloor(magnitude, floor: floorLevel)

    let times = (0..<frames).map { stft.centerTime(ofFrame: $0, sampleRate: signal.sampleRate) }
    let activity: [Float]? = voiceActivity.map { activity in
      times.map { min(max(activity.value(at: $0) ?? 1, 0), 1) }
    }

    let tracker = PitchTracker(configuration: configuration, sampleRate: signal.sampleRate, fftSize: configuration.fftSize)
    let pitch = tracker.track(logMagnitude: logMagnitude, frames: frames, bins: bins, activity: activity)
    var gains = HarmonicRemover(configuration: configuration, sampleRate: signal.sampleRate, fftSize: configuration.fftSize)
      .gains(magnitude: magnitude, frames: frames, bins: bins, pitch: pitch)

    // 声の度合いがほぼ 0 の枠は削らない（ピッチ追跡が誤って声と判断していても守る）。0.25 以上では何もしない。
    if let activity, configuration.activityInfluence > 0 {
      for frame in 0..<frames {
        let protection = configuration.activityInfluence * (1 - min(max(activity[frame] * 4, 0), 1))
        guard protection > 0 else { continue }
        let base = frame * bins
        for bin in 0..<bins {
          let index = base + bin
          gains[index] += (1 - gains[index]) * protection
        }
      }
    }

    // 声の高さが見つからない枠（息の音・子音）は、声の区間にあるときだけ、高い周波数を弱める。
    if let activity, configuration.breathReduction > 0 {
      let binHz = signal.sampleRate / Double(configuration.fftSize)
      let firstBin = min(bins - 1, Int(Self.breathLowestFrequency / binHz))
      for frame in 0..<frames where pitch.frequencies[frame] == 0 && activity[frame] >= 0.5 {
        let gain = 1 - configuration.breathReduction * activity[frame]
        let base = frame * bins
        for bin in firstBin..<bins { gains[base + bin] = min(gains[base + bin], gain) }
      }
    }

    // 2D HPSS で広帯域・突発的なパーカッシブ効果音を保護し、声との同時鳴りで削れすぎないようにする。
    // 実際に減衰するビン（gain < 1）が存在する範囲までだけ HPSS を計算し、無声時や高域への不要な走査を省く。
    let percussiveProtection = min(max(configuration.percussiveProtectionStrength, 0), 1)
    if percussiveProtection > 0, configuration.hpssFrequencyWindowBins > 0, configuration.hpssTimeWindowFrames > 0 {
      var maxAffectedBin = -1
      for frame in 0..<frames {
        let base = frame * bins
        for bin in 0..<bins where gains[base + bin] < 1 {
          if bin > maxAffectedBin { maxAffectedBin = bin }
        }
      }
      if maxAffectedBin >= 0 {
        let evaluatedBins = maxAffectedBin + 1
        let harmonicMask = HPSS.harmonicMask(
          magnitude: magnitude,
          frames: frames,
          bins: bins,
          evaluatedBins: evaluatedBins,
          timeHalfWindow: configuration.hpssTimeWindowFrames,
          freqHalfWindow: configuration.hpssFrequencyWindowBins,
          power: 2.0
        )
        for frame in 0..<frames {
          let gainBase = frame * bins
          let maskBase = frame * evaluatedBins
          for bin in 0..<evaluatedBins where gains[gainBase + bin] < 1 {
            let protection = percussiveProtection * (1 - harmonicMask[maskBase + bin])
            gains[gainBase + bin] += (1 - gains[gainBase + bin]) * protection
          }
        }
      }
    }

    // ステレオ Mid/Side パス: Mid 成分のみにゲインを適用（Side が強いパン済み成分は除外）し、Side をそのまま残す。
    if let side = sideSamples {
      let sideSpectrogram = stft.analyze(side)
      let sideMagnitude = sideSpectrogram.magnitudes()
      for i in 0..<gains.count where gains[i] < 1 {
        let m = magnitude[i]
        let s = sideMagnitude[i]
        let centerWeight: Float = m > 1e-9 ? max(0, m - s) / m : 0
        gains[i] = 1 - (1 - gains[i]) * centerWeight
      }

      decisionSpectrogram.applyGains(gains)
      let bgMid = stft.synthesize(decisionSpectrogram, length: frameCount)
      let bgLeft = AudioSignal.add(bgMid, side)
      let bgRight = AudioSignal.subtract(bgMid, side)
      let voiceLeft = AudioSignal.subtract(signal.channels[0], bgLeft)
      let voiceRight = AudioSignal.subtract(signal.channels[1], bgRight)

      return SeparationResult(
        voice: AudioSignal(sampleRate: signal.sampleRate, channels: [voiceLeft, voiceRight]),
        background: AudioSignal(sampleRate: signal.sampleRate, channels: [bgLeft, bgRight]),
        pitch: PitchContour(times: times, frequencies: pitch.frequencies, strengths: pitch.strengths)
      )
    }

    // モノラル・非 Mid/Side マルチチャンネルパス
    var backgroundChannels: [[Float]] = []
    var voiceChannels: [[Float]] = []
    for (channelIndex, samples) in signal.channels.enumerated() {
      var spectrogram = (channelIndex == 0 && signal.channels.count == 1)
        ? decisionSpectrogram
        : stft.analyze(samples)
      spectrogram.applyGains(gains)
      let background = stft.synthesize(spectrogram, length: frameCount)
      backgroundChannels.append(background)
      voiceChannels.append(AudioSignal.subtract(samples, background))
    }

    return SeparationResult(
      voice: AudioSignal(sampleRate: signal.sampleRate, channels: voiceChannels),
      background: AudioSignal(sampleRate: signal.sampleRate, channels: backgroundChannels),
      pitch: PitchContour(times: times, frequencies: pitch.frequencies, strengths: pitch.strengths)
    )
  }
}
