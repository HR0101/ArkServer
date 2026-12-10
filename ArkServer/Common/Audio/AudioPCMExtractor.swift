import AVFoundation
import Foundation

/// 解析や音量計測に使うモノラル PCM バッファ。
nonisolated struct AudioPCMBuffer: Sendable {
  let samples: [Float]
  let sampleRate: Double

  var duration: Double {
    guard sampleRate > 0 else { return 0 }
    return Double(samples.count) / sampleRate
  }
}

/// `AVAsset` の音声トラックからモノラル Float32 PCM を抽出するユーティリティ。
nonisolated enum AudioPCMExtractor: Sendable {
  /// 指定 URL の最初の音声トラックを `sampleRate` Hz のモノラル Float32 PCM として読み込む。
  /// 音声トラックが無い、または有効なサンプルが読み出せない場合は `nil` を返す。
  static func loadMonoPCM(
    from url: URL,
    timeRange: CMTimeRange? = nil,
    sampleRate: Double = 16_000,
    maxDurationSeconds: Double? = nil
  ) async -> AudioPCMBuffer? {
    guard sampleRate > 0, !Task.isCancelled else { return nil }
    let asset = AVURLAsset(url: url)
    guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
          let trackRange = try? await track.load(.timeRange) else {
      return nil
    }

    var effectiveRange = timeRange ?? trackRange
    if let timeRange {
      let clippedStart = max(timeRange.start, trackRange.start)
      let clippedEnd = min(timeRange.end, trackRange.end)
      let clippedDuration = CMTimeSubtract(clippedEnd, clippedStart)
      guard clippedDuration > .zero else { return nil }
      effectiveRange = CMTimeRange(start: clippedStart, duration: clippedDuration)
    }

    if let maxDurationSeconds, maxDurationSeconds.isFinite, maxDurationSeconds > 0 {
      let maxDuration = CMTime(seconds: maxDurationSeconds, preferredTimescale: 600)
      if effectiveRange.duration > maxDuration {
        effectiveRange = CMTimeRange(start: effectiveRange.start, duration: maxDuration)
      }
    }

    guard effectiveRange.duration > .zero,
          let reader = try? AVAssetReader(asset: asset) else {
      return nil
    }
    reader.timeRange = effectiveRange

    let outputSettings: [String: Any] = [
      AVFormatIDKey: kAudioFormatLinearPCM,
      AVLinearPCMBitDepthKey: 32,
      AVLinearPCMIsFloatKey: true,
      AVLinearPCMIsBigEndianKey: false,
      AVLinearPCMIsNonInterleaved: false,
      AVSampleRateKey: sampleRate,
      AVNumberOfChannelsKey: 1
    ]
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else { return nil }
    reader.add(output)
    guard reader.startReading() else { return nil }

    let expectedCount = Int(ceil(effectiveRange.duration.seconds * sampleRate))
    var samples: [Float] = []
    if expectedCount > 0 && expectedCount < 10_000_000 {
      samples.reserveCapacity(expectedCount)
    }

    while !Task.isCancelled, let sampleBuffer = output.copyNextSampleBuffer() {
      guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
      let byteLength = CMBlockBufferGetDataLength(blockBuffer)
      let frameCount = byteLength / MemoryLayout<Float>.size
      guard frameCount > 0 else { continue }

      let oldCount = samples.count
      samples.append(contentsOf: repeatElement(0, count: frameCount))
      let copyStatus = samples.withUnsafeMutableBytes { dstBytes in
        guard let base = dstBytes.baseAddress else { return noErr }
        return CMBlockBufferCopyDataBytes(
          blockBuffer,
          atOffset: 0,
          dataLength: frameCount * MemoryLayout<Float>.size,
          destination: base.advanced(by: oldCount * MemoryLayout<Float>.size)
        )
      }
      if copyStatus != noErr {
        samples.removeLast(frameCount)
      }
    }

    if Task.isCancelled {
      reader.cancelReading()
      return nil
    }
    guard !samples.isEmpty else { return nil }
    return AudioPCMBuffer(samples: samples, sampleRate: sampleRate)
  }
}
