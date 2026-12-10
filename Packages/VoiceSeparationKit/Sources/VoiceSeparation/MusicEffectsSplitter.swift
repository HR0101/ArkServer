import Foundation

/// 声を取り除いた残りを、音楽と効果音に分ける。
///
/// 音楽は、一定の時間のあいだ持続して鳴る調和成分（和音・伴奏・環境の連続音）。
/// 効果音は、短く突発的かつ広帯域に鳴る打撃・環境遷移音。そこで、周波数帯ごとの振幅スペクトログラムに対して
/// 2D HPSS（時間方向メディアンで持続調和音 $H$、周波数方向メディアンで突発打撃音 $P$）を適用し、
/// Wiener ソフトマスク $H^2 / (H^2 + P^2 + \epsilon)$ で音楽と効果音に分ける。
/// さらに外から与える「音楽の度合い」「効果音の度合い」のゲートを掛け合わせる。
struct MusicEffectsSplitter {
  let configuration: VoiceSeparationConfiguration

  /// 帯に束ねるビンの数。ビンごとの細かいばらつきを抑えつつ、和音と効果音の帯域構造を保つ。
  private static let bandWidth = 4

  func split(
    _ background: AudioSignal, musicActivity: VoiceActivity, effectsActivity: VoiceActivity? = nil
  ) -> (music: AudioSignal, effects: AudioSignal) {
    let frameCount = background.frameCount
    let empty = AudioSignal(sampleRate: background.sampleRate, channels: background.channels.map { _ in [Float](repeating: 0, count: frameCount) })
    guard frameCount > 0, background.sampleRate > 0, !musicActivity.values.isEmpty else { return (empty, background) }

    let stft = STFT(fftSize: configuration.fftSize, hop: configuration.hopSize)
    let frames = stft.frameCount(forLength: frameCount)
    let bins = stft.bins
    let decision = stft.analyze(background.monoMix())
    let magnitude = decision.magnitudes()

    // 1. 周波数の帯ごとの強さ。
    let width = Self.bandWidth
    let bands = (bins + width - 1) / width
    var level = [Float](repeating: 0, count: frames * bands)
    for frame in 0..<frames {
      let frameBase = frame * bins
      let bandBase = frame * bands
      for band in 0..<bands {
        let first = band * width
        let last = min(bins, first + width)
        var sum: Float = 0
        for bin in first..<last { sum += magnitude[frameBase + bin] }
        level[bandBase + band] = sum / Float(last - first)
      }
    }

    // 2. 2D HPSS により、各帯の「持続的な音楽成分（Harmonic）」の割合を求める。
    let timeHalfWindow = max(2, Int((configuration.musicStationarySeconds * background.sampleRate / Double(configuration.hopSize)).rounded()))
    let freqHalfWindow = max(3, min(12, bands / 16))
    let share = HPSS.harmonicMask(
      magnitude: level,
      frames: frames,
      bins: bands,
      timeHalfWindow: timeHalfWindow,
      freqHalfWindow: freqHalfWindow,
      timeStride: 2,
      power: 2.0
    )

    // 3. 音楽の度合いで、区間ごとに音楽を認めるかを決める（低ければ、すべて効果音）。
    let low = configuration.musicGateLow
    let high = max(configuration.musicGateHigh, low + 1e-3)
    let gate: [Float] = (0..<frames).map { frame in
      let time = stft.centerTime(ofFrame: frame, sampleRate: background.sampleRate)
      let activity = musicActivity.value(at: time) ?? 0
      let x = min(max((activity - low) / (high - low), 0), 1)
      return x * x * (3 - 2 * x)
    }

    // 効果音の度合いが分かるときは、効果音が起きている区間の突発的な成分だけを効果音とし、それ以外は音楽とする
    // （効果音が起きていない所で、音楽のドラムなどを効果音と誤らない）。分からないときは、調和音成分だけを音楽とする。
    //   音楽の割合 = 音楽の区間の度合い ×（1 − 突発成分の割合 × 効果音の区間の度合い）
    var gains = [Float](repeating: 0, count: frames * bins)
    if let effectsActivity, !effectsActivity.values.isEmpty {
      let effectsLow = configuration.effectsGateLow
      let effectsHigh = max(configuration.effectsGateHigh, effectsLow + 1e-3)
      for frame in 0..<frames where gate[frame] > 0 {
        let time = stft.centerTime(ofFrame: frame, sampleRate: background.sampleRate)
        let x = min(max(((effectsActivity.value(at: time) ?? 0) - effectsLow) / (effectsHigh - effectsLow), 0), 1)
        let effectsGate = x * x * (3 - 2 * x)
        let frameBase = frame * bins
        let bandBase = frame * bands
        for bin in 0..<bins {
          let transient = 1 - share[bandBase + bin / width]
          gains[frameBase + bin] = gate[frame] * (1 - transient * effectsGate)
        }
      }
    } else {
      for frame in 0..<frames where gate[frame] > 0 {
        let frameBase = frame * bins
        let bandBase = frame * bands
        for bin in 0..<bins {
          gains[frameBase + bin] = share[bandBase + bin / width] * gate[frame]
        }
      }
    }

    // 4. 全チャンネルに同じ割合を当てる。音楽 + 効果音 = 入力。
    var musicChannels: [[Float]] = []
    var effectsChannels: [[Float]] = []
    for (channelIndex, samples) in background.channels.enumerated() {
      var spectrogram = (channelIndex == 0 && background.channels.count == 1)
        ? decision
        : stft.analyze(samples)
      spectrogram.applyGains(gains)
      let music = stft.synthesize(spectrogram, length: frameCount)
      musicChannels.append(music)
      effectsChannels.append(AudioSignal.subtract(samples, music))
    }
    return (
      AudioSignal(sampleRate: background.sampleRate, channels: musicChannels),
      AudioSignal(sampleRate: background.sampleRate, channels: effectsChannels)
    )
  }
}
