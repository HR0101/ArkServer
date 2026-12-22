import AVFoundation
import Foundation
import MediaToolbox

// MARK: - 分けた成分の音（ステム）へ掛けるゲイン（#138 / #144）
//
// ステムは 1 成分につき 1 本の音声トラックとして再生する。トラックごとに処理タップを挟み、
// そこでゲインとステレオの広がりを掛ける（AVAudioMix の音量は、再生中に滑らかに動かせないため）。

/// ステム 1 本ぶんの音声パラメータ。処理タップ（リアルタイムの音声スレッド）から毎回読まれる。
///
/// `AudioTapSettings` と同じく、音声スレッドを止めないようロックは取らない。受け渡すのは Float だけで、
/// 反映が数ミリ秒遅れても、フェーダーの操作としては問題にならない。
nonisolated final class StemTrackGain: @unchecked Sendable {
  private(set) var gain: Float = 0
  private(set) var stereoWidth: Float = 1
  /// 動画ごとの音量・ミュート・定位。元の音と同じものを掛ける（同時再生のミキサーの設定がそのまま効く）。
  let channel: AudioTapSettings

  init(channel: AudioTapSettings) {
    self.channel = channel
  }

  func set(gain: Float, stereoWidth: Float) {
    self.gain = gain.isFinite ? min(max(gain, 0), 2) : 0
    self.stereoWidth = stereoWidth.isFinite ? min(max(stereoWidth, 0), 2) : 1
  }
}

nonisolated enum StemAudioTap {
  /// `track` に処理タップを挟んだ入力パラメータを作る。作れなければ nil。
  static func makeInputParameters(for track: AVAssetTrack, gain: StemTrackGain) -> AVMutableAudioMixInputParameters? {
    let parameters = AVMutableAudioMixInputParameters(track: track)
    let clientInfo = UnsafeMutableRawPointer(Unmanaged.passRetained(gain).toOpaque())

    var callbacks = MTAudioProcessingTapCallbacks(
      version: kMTAudioProcessingTapCallbacksVersion_0,
      clientInfo: clientInfo,
      init: stemTapInit,
      finalize: stemTapFinalize,
      prepare: nil,
      unprepare: nil,
      process: stemTapProcess
    )

    var tap: MTAudioProcessingTap?
    let status = MTAudioProcessingTapCreate(
      kCFAllocatorDefault,
      &callbacks,
      kMTAudioProcessingTapCreationFlag_PreEffects,
      &tap
    )
    guard status == noErr, let tap else {
      // 生成に失敗したら finalize が呼ばれないので、ここで retain を戻す。
      Unmanaged<StemTrackGain>.fromOpaque(clientInfo).release()
      return nil
    }
    parameters.audioTapProcessor = tap
    return parameters
  }
}

private let stemTapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, tapStorageOut in
  tapStorageOut.pointee = clientInfo
}

private let stemTapFinalize: MTAudioProcessingTapFinalizeCallback = { tap in
  guard let storage = MTAudioProcessingTapGetStorage(tap) as UnsafeMutableRawPointer? else { return }
  Unmanaged<StemTrackGain>.fromOpaque(storage).release()
}

private let stemTapProcess: MTAudioProcessingTapProcessCallback = {
  tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in

  let status = MTAudioProcessingTapGetSourceAudio(
    tap, numberFrames, bufferListInOut, flagsOut, nil, numberFramesOut
  )
  guard status == noErr else { return }

  let storage = MTAudioProcessingTapGetStorage(tap)
  let settings = Unmanaged<StemTrackGain>.fromOpaque(storage).takeUnretainedValue()
  let gain = settings.gain
  let width = settings.stereoWidth
  let channelGains = settings.channel.channelGains
  let left = gain * channelGains.left
  let right = gain * channelGains.right

  let buffers = UnsafeMutableAudioBufferListPointer(bufferListInOut)
  let frameCount = Int(numberFramesOut.pointee)

  if buffers.count >= 2,
     let leftData = buffers[0].mData?.assumingMemoryBound(to: Float.self),
     let rightData = buffers[1].mData?.assumingMemoryBound(to: Float.self) {
    // 非インターリーブ（チャンネルごとに別バッファ）。AVFoundation の既定はこちら。
    let available = min(Int(buffers[0].mDataByteSize), Int(buffers[1].mDataByteSize)) / MemoryLayout<Float>.size
    let count = min(frameCount, available)
    for i in 0..<count {
      // 中央（M）と左右差（S）に分け、左右差だけを広げる／狭める。
      let mid = (leftData[i] + rightData[i]) * 0.5
      let side = (leftData[i] - rightData[i]) * 0.5 * width
      leftData[i] = (mid + side) * left
      rightData[i] = (mid - side) * right
    }
  } else if let buffer = buffers.first, let data = buffer.mData?.assumingMemoryBound(to: Float.self) {
    let available = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
    if buffer.mNumberChannels == 2 {
      let count = min(frameCount * 2, available)
      var i = 0
      while i + 1 < count {
        let mid = (data[i] + data[i + 1]) * 0.5
        let side = (data[i] - data[i + 1]) * 0.5 * width
        data[i] = (mid + side) * left
        data[i + 1] = (mid - side) * right
        i += 2
      }
    } else {
      // モノラルは広がりを付けようがないので、音量だけ反映する。
      let mono = (left + right) * 0.5
      for i in 0..<min(frameCount, available) { data[i] *= mono }
    }
  }
}

extension MultiPlayerAudio {
  /// 元の動画の音声トラックすべてに、`settings`（音量・定位・元の音の割合）を掛ける audioMix を作る。
  /// 音声トラックが複数ある動画で、どれが選ばれていても元の音を下げられるよう、全部に挟む。
  static func makeSourceAudioMix(for tracks: [AVAssetTrack], settings: AudioTapSettings) -> AVAudioMix? {
    let parameters = tracks.compactMap { track in
      MultiPlayerAudio.makeAudioMix(for: track, settings: settings)?.inputParameters
    }.flatMap { $0 }
    guard !parameters.isEmpty else { return nil }
    let mix = AVMutableAudioMix()
    mix.inputParameters = parameters
    return mix
  }
}

// MARK: - 分けた音のファイルの読み出し

nonisolated enum StemAudioFileReader {
  /// 保存したステム（ステレオの CAF）を読み出す。モノラルなら同じ音を左右に入れる。
  static func readStereo(_ url: URL) throws -> (left: [Float], right: [Float], sampleRate: Double) {
    let file = try AVAudioFile(forReading: url)
    let format = file.processingFormat
    let frames = AVAudioFrameCount(max(0, file.length))
    guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
      return ([], [], format.sampleRate)
    }
    try file.read(into: buffer)
    let count = Int(buffer.frameLength)
    guard let channels = buffer.floatChannelData else { return ([], [], format.sampleRate) }
    let left = Array(UnsafeBufferPointer(start: channels[0], count: count))
    let right = format.channelCount > 1 ? Array(UnsafeBufferPointer(start: channels[1], count: count)) : left
    return (left, right, format.sampleRate)
  }

  /// 3 つの成分のファイルから、Auto-Focus 用の窓ごとの強さを測る。
  static func activityLevels(of files: SourceAudioComponentFiles) throws -> [StemActivityTimeline.Levels] {
    let voice = try readStereo(files.voice)
    let music = try readStereo(files.music)
    let effects = try readStereo(files.effects)
    func mono(_ audio: (left: [Float], right: [Float], sampleRate: Double)) -> [Float] {
      zip(audio.left, audio.right).map { ($0 + $1) * 0.5 }
    }
    return StemActivityTimeline.levels(
      voice: mono(voice), music: mono(music), effects: mono(effects), sampleRate: voice.sampleRate
    )
  }
}
