import AVFoundation
import Foundation

/// Living Pause（#144）の音：一時停止した位置の直前の BGM・環境音を、小さな音で途切れなくループさせる。
///
/// 声は入れない（止めた場面の空気だけを残す）。分けた音のファイルから範囲を切り出してメモリに置き、
/// `AVAudioPlayerNode` の `.loops` で繰り返す。継ぎ目が目立たないよう、両端を短くフェードさせる。
@MainActor
final class LivingPauseAudioPlayer {
  private var engine: AVAudioEngine?
  private var node: AVAudioPlayerNode?
  private var loadTask: Task<Void, Never>?
  private var fadeTask: Task<Void, Never>?
  /// 鳴らし始めから目標の音量に届くまで（秒）。
  private static let fadeInSeconds: Double = 1.5
  private static let fadeOutSeconds: Double = 0.25
  /// ループの両端のフェードの長さ（秒）。
  private static let edgeFadeSeconds: Double = 0.4

  /// `files` の `start` 秒から `duration` 秒を、BGM と環境音の割合を付けてループさせる。
  func start(
    files: SourceAudioComponentFiles,
    start: Double,
    duration: Double,
    musicLevel: Float,
    ambienceLevel: Float,
    volume: Float
  ) {
    stop(immediately: true)
    let edge = Self.edgeFadeSeconds
    loadTask = Task { [weak self] in
      let samples = await Task.detached(priority: .userInitiated) { () -> LoopSamples? in
        guard let music = try? StemAudioFileReader.readStereo(files.music),
              let effects = try? StemAudioFileReader.readStereo(files.effects) else { return nil }
        return LivingPauseAudioPlayer.makeLoopSamples(
          music: music, effects: effects, start: start, duration: duration,
          musicLevel: musicLevel, ambienceLevel: ambienceLevel, edgeFade: edge
        )
      }.value
      guard let self, !Task.isCancelled, let samples, let buffer = Self.makeBuffer(samples) else { return }
      self.play(buffer, volume: volume)
    }
  }

  /// ループを止める。`immediately` でなければ短くフェードアウトしてから止める。
  func stop(immediately: Bool = false) {
    loadTask?.cancel()
    loadTask = nil
    fadeTask?.cancel()
    fadeTask = nil
    guard let node, let engine else { return }
    self.node = nil
    self.engine = nil
    if immediately {
      node.stop()
      engine.stop()
      return
    }
    fade(node: node, from: node.volume, to: 0, seconds: Self.fadeOutSeconds) {
      node.stop()
      engine.stop()
    }
  }

  private func play(_ buffer: AVAudioPCMBuffer, volume: Float) {
    let engine = AVAudioEngine()
    let node = AVAudioPlayerNode()
    engine.attach(node)
    engine.connect(node, to: engine.mainMixerNode, format: buffer.format)
    node.volume = 0
    do {
      try engine.start()
    } catch {
      return
    }
    node.scheduleBuffer(buffer, at: nil, options: .loops)
    node.play()
    self.engine = engine
    self.node = node
    fade(node: node, from: 0, to: max(0, min(volume, 1)), seconds: Self.fadeInSeconds) {}
  }

  private func fade(node: AVAudioPlayerNode, from: Float, to: Float, seconds: Double, completion: @escaping () -> Void) {
    let task = Task { @MainActor in
      let startedAt = Date()
      while true {
        let progress = Float(min(1, Date().timeIntervalSince(startedAt) / max(seconds, 0.01)))
        node.volume = from + (to - from) * progress
        if progress >= 1 { break }
        try? await Task.sleep(nanoseconds: 30_000_000)
        // フェードインは、止められたら途中でやめる（止める側が音量を引き継いでフェードアウトする）。
        if Task.isCancelled { return }
      }
      completion()
    }
    // フェードアウト（止める側）は、次の開始に取り消されないよう自分の作業として持たない。
    if to > from { fadeTask = task }
  }

  /// ループ用の音（左右）。
  nonisolated private struct LoopSamples: Sendable {
    var left: [Float]
    var right: [Float]
    var sampleRate: Double
  }

  /// BGM と環境音を足し、両端をフェードさせたループ用の音を作る。
  nonisolated private static func makeLoopSamples(
    music: (left: [Float], right: [Float], sampleRate: Double),
    effects: (left: [Float], right: [Float], sampleRate: Double),
    start: Double,
    duration: Double,
    musicLevel: Float,
    ambienceLevel: Float,
    edgeFade: Double
  ) -> LoopSamples? {
    let rate = music.sampleRate
    let available = min(music.left.count, music.right.count, effects.left.count, effects.right.count)
    let first = max(0, min(available, Int(start * rate)))
    let count = max(0, min(available - first, Int(duration * rate)))
    guard count > 0 else { return nil }
    let fadeFrames = max(1, min(count / 2, Int(edgeFade * rate)))
    var left = [Float](repeating: 0, count: count)
    var right = [Float](repeating: 0, count: count)
    for i in 0..<count {
      let source = first + i
      var envelope: Float = 1
      if i < fadeFrames {
        envelope = Float(0.5 - 0.5 * cos(Double.pi * Double(i) / Double(fadeFrames)))
      } else if i >= count - fadeFrames {
        envelope = Float(0.5 - 0.5 * cos(Double.pi * Double(count - 1 - i) / Double(fadeFrames)))
      }
      left[i] = (music.left[source] * musicLevel + effects.left[source] * ambienceLevel) * envelope
      right[i] = (music.right[source] * musicLevel + effects.right[source] * ambienceLevel) * envelope
    }
    return LoopSamples(left: left, right: right, sampleRate: rate)
  }

  private static func makeBuffer(_ samples: LoopSamples) -> AVAudioPCMBuffer? {
    let count = samples.left.count
    guard count > 0,
          let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: samples.sampleRate, channels: 2, interleaved: false),
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
          let channels = buffer.floatChannelData else { return nil }
    buffer.frameLength = AVAudioFrameCount(count)
    for i in 0..<count {
      channels[0][i] = samples.left[i]
      channels[1][i] = samples.right[i]
    }
    return buffer
  }
}
