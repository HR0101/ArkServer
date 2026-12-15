import AVFoundation
import CoreVideo
import Foundation
import Observation
import Testing
@testable import ArkServer

/// シークバーをなぞったときのプレビュー画像（#109）。
/// `@Observable` に移したあとも，動画の切り替えでの片付け，同じ動画での再準備の省略，
/// 画像ができたときの画面への通知が働くことを確かめる。
@MainActor
@Suite(.serialized)
struct ScrubPreviewGeneratorTests {
  /// onChange が呼ばれたかどうかを，Sendable な形で持つ箱。
  private final class ChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var changed = false

    var isChanged: Bool {
      lock.lock()
      defer { lock.unlock() }
      return changed
    }

    func markChanged() {
      lock.lock()
      changed = true
      lock.unlock()
    }
  }

  @Test("作っただけでは，画像は無い")
  func startsEmpty() {
    let generator = ScrubPreviewGenerator()
    #expect(generator.image == nil)
    #expect(generator.seconds == 0)
  }

  @Test("準備していなければ，要求しても何も起きない")
  func requestWithoutPreparationIsIgnored() async throws {
    let generator = ScrubPreviewGenerator()
    generator.request(seconds: 3)
    try await Task.sleep(for: .milliseconds(200))
    #expect(generator.image == nil)
  }

  @Test("動画が無いまま準備すると，画像は無く，要求しても何も起きない")
  func preparingWithoutAnAssetIsHarmless() async throws {
    let generator = ScrubPreviewGenerator()
    generator.prepare(asset: nil, videoID: UUID())
    generator.request(seconds: 3)
    try await Task.sleep(for: .milliseconds(200))
    #expect(generator.image == nil)
  }

  @Test(
    "実際の動画で，なぞった位置の画像ができ，画面へ通知される",
    .disabled(if: isRunningOnCIOrInVirtualMachine(), "画面のない仮想環境(CI)では，H.264 の書き出しが固まることがあるため。手元の Mac では実行する")
  )
  func producesAnImageForARealVideo() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("scrub-\(UUID().uuidString).mp4")
    defer { try? FileManager.default.removeItem(at: url) }
    try await writeSmallVideo(to: url, seconds: 4)

    let generator = ScrubPreviewGenerator()
    let videoID = UUID()
    generator.prepare(asset: AVURLAsset(url: url), videoID: videoID)

    let flag = ChangeFlag()
    withObservationTracking {
      _ = generator.image
    } onChange: {
      flag.markChanged()
    }
    generator.request(seconds: 2)

    let deadline = Date().addingTimeInterval(5)
    while Date() < deadline, generator.image == nil {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(generator.image != nil)
    #expect(flag.isChanged, "画像ができると，画像を読んでいる画面へ通知される")
    #expect(generator.seconds > 0)

    // 同じ動画を準備し直しても，作り直さない（画像はそのまま，通知もしない）。
    let afterSamePrepare = ChangeFlag()
    withObservationTracking {
      _ = generator.image
    } onChange: {
      afterSamePrepare.markChanged()
    }
    generator.prepare(asset: AVURLAsset(url: url), videoID: videoID)
    #expect(generator.image != nil, "同じ動画では作り直さない")
    #expect(!afterSamePrepare.isChanged)

    // 別の動画を準備すると，前の動画の画像を片付け，画面へ通知される。
    let cleared = ChangeFlag()
    withObservationTracking {
      _ = generator.image
    } onChange: {
      cleared.markChanged()
    }
    generator.prepare(asset: nil, videoID: UUID())
    #expect(generator.image == nil)
    #expect(cleared.isChanged, "動画が変わると画像を片付け，画面へ通知される")
  }

  /// 小さな H.264 の動画を書き出す（1 秒 10 コマ，160×90）。
  private func writeSmallVideo(to url: URL, seconds: Int) async throws {
    let width = 160, height = 90, framesPerSecond: Int32 = 10
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
      kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
    ])
    writer.add(input)
    #expect(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<(seconds * Int(framesPerSecond)) {
      let deadline = Date().addingTimeInterval(30)
      while !input.isReadyForMoreMediaData {
        if writer.status == .failed || Date() > deadline { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        try await Task.sleep(for: .milliseconds(2))
      }
      var buffer: CVPixelBuffer?
      CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
      let pixelBuffer = try #require(buffer)
      CVPixelBufferLockBaseAddress(pixelBuffer, [])
      let base = try #require(CVPixelBufferGetBaseAddress(pixelBuffer)).assumingMemoryBound(to: UInt8.self)
      let stride = CVPixelBufferGetBytesPerRow(pixelBuffer)
      for y in 0..<height {
        for x in 0..<width {
          let value = UInt8(truncatingIfNeeded: x + y + frame * 7)
          let pixel = base + y * stride + x * 4
          pixel[0] = value; pixel[1] = value; pixel[2] = value; pixel[3] = 255
        }
      }
      CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
      #expect(adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: framesPerSecond)))
    }
    input.markAsFinished()
    await writer.finishWriting()
    #expect(writer.status == .completed)
  }
}
