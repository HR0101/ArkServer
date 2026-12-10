#if canImport(SoundAnalysis)
import AVFoundation
import XCTest
@testable import VoiceSeparation
import VoiceSeparationSoundAnalysis

final class SpeechActivityDetectorTests: XCTestCase {
  /// バンドル済みの話し声フィクスチャを読み込む（ヘッドレス CI の `/usr/bin/say` 無音化を回避する）。
  private func bundledSpeechSignal() throws -> AudioSignal {
    guard let url = Bundle.module.url(forResource: "speech-sample", withExtension: "m4a", subdirectory: "Resources")
      ?? Bundle.module.url(forResource: "speech-sample", withExtension: "m4a") else {
      XCTFail("テスト用音声リソース speech-sample.m4a が見つかりません")
      throw CocoaError(.fileNoSuchFile)
    }

    let file = try AVAudioFile(forReading: url)
    let sampleRate = file.processingFormat.sampleRate
    guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false) else {
      XCTFail("モノラル Float32 フォーマットを作成できません")
      throw CocoaError(.fileReadCorruptFile)
    }
    let chunkCapacity: AVAudioFrameCount = 8192
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkCapacity) else {
      XCTFail("音声読み込み用バッファを作成できません")
      throw CocoaError(.fileReadCorruptFile)
    }

    var samples: [Float] = []
    samples.reserveCapacity(Int(file.length))
    while file.framePosition < file.length {
      let remaining = AVAudioFrameCount(min(Int64(chunkCapacity), file.length - file.framePosition))
      buffer.frameLength = 0
      try file.read(into: buffer, frameCount: remaining)
      let count = Int(buffer.frameLength)
      if count == 0 { break }
      if let channelData = buffer.floatChannelData?[0] {
        samples.append(contentsOf: UnsafeBufferPointer(start: channelData, count: count))
      }
    }

    XCTAssertFalse(samples.isEmpty, "speech-sample.m4a から音声サンプルを読み込めませんでした")
    let meanSquare = samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(1, samples.count))
    XCTAssertGreaterThan(sqrt(meanSquare), 0.01, "speech-sample.m4a が無音です")
    return AudioSignal(sampleRate: sampleRate, channels: [samples])
  }

  func testFindsSpeechAndIgnoresSoundEffects() throws {
    let speech = try bundledSpeechSignal()
    let rate = speech.sampleRate
    // 前の 4 秒は効果音（雑音の衝撃）だけ、そのあとが話し声、最後に再び効果音。
    let before = TestSignals.noiseBurst(total: 4, start: 0.5, length: 0.6, amplitude: 0.4, seed: 21)
    let after = TestSignals.noiseBurst(total: 4, start: 1.0, length: 0.6, amplitude: 0.4, seed: 22)
    let samples = before + speech.channels[0] + after
    let signal = AudioSignal(sampleRate: rate, channels: [samples])
    let speechStart = 4.0
    let speechEnd = 4.0 + speech.duration

    let activity = try SpeechActivityDetector().detect(signal)
    XCTAssertFalse(activity.values.isEmpty)
    // 話し声の中ほどでは高く、効果音だけの所では低い。
    let inside = stride(from: speechStart + 1, to: speechEnd - 1, by: 0.5).compactMap { activity.value(at: $0) }
    let outside = stride(from: 0.2, to: speechStart - 1, by: 0.5).compactMap { activity.value(at: $0) }
    XCTAssertGreaterThan(inside.min() ?? 0, 0.5, "話し声の中は 0.5 より高い")
    XCTAssertLessThan(outside.max() ?? 1, 0.3, "効果音だけの所は 0.3 より低い")
  }

  func testVeryShortAudioReturnsNoInformationInsteadOfFailing() throws {
    let signal = AudioSignal(sampleRate: 44_100, channels: [TestSignals.whiteNoise(duration: 0.2)])
    let activity = try SpeechActivityDetector().detect(signal)
    XCTAssertNil(activity.value(at: 0.1), "窓より短い音では、判断できないので値を返さない")
  }

  func testDetectorFeedsTheSeparatorToProtectEffectsBeforeTheVoice() throws {
    let speech = try bundledSpeechSignal()
    let rate = speech.sampleRate
    let lead = 3.0
    // 先頭の効果音（声の前）が、声の除去で壊れないこと。
    let effect = TestSignals.noiseBurst(total: lead, start: 0.4, length: 0.8, amplitude: 0.4, seed: 5)
    let samples = effect + speech.channels[0]
    let signal = AudioSignal(sampleRate: rate, channels: [samples])
    let activity = try SpeechActivityDetector().detect(signal)

    let withActivity = VoiceSeparator().separate(signal, voiceActivity: activity)
    let kept = TestSignals.decibels(TestSignals.energy(withActivity.background.channels[0], from: 0, to: lead) / TestSignals.energy(samples, from: 0, to: lead))
    XCTAssertGreaterThan(kept, -0.5, "声の前の効果音はそのまま残る（実測 \(kept) dB）")
    let removed = TestSignals.decibels(TestSignals.energy(withActivity.background.channels[0], from: lead + 0.5, to: lead + speech.duration - 0.5) / TestSignals.energy(samples, from: lead + 0.5, to: lead + speech.duration - 0.5))
    XCTAssertLessThan(removed, -8, "声のある所では声が減る（実測 \(removed) dB）")
  }
}
#endif
