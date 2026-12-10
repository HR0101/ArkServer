// ArkServerTests/MusicVideoExportImprovementsTests.swift

import AVFoundation
import CoreMedia
import Foundation
import Testing
import VideoToolbox
@testable import ArkServer

@Suite(.serialized, .timeLimit(.minutes(5)))
struct MusicVideoExportImprovementsTests {

  // MARK: - テスト補助

  private struct TestWaitTimeout: Error {}

  private final class LockedProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [Double] = []

    func append(_ value: Double) {
      lock.lock()
      entries.append(value)
      lock.unlock()
    }

    var values: [Double] {
      lock.lock()
      defer { lock.unlock() }
      return entries
    }
  }

  private func makeTempDir(_ name: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("mv-imp-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func writeSilenceWAV(to url: URL, duration: Double, sampleRate: Double = 44_100) throws {
    let count = Int(duration * sampleRate)
    let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
    buffer.frameLength = AVAudioFrameCount(count)
    let data = try #require(buffer.floatChannelData?[0])
    for index in 0..<count { data[index] = 0 }
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    try file.write(from: buffer)
  }

  private func makeHDRClip(
    at url: URL,
    transferFunction: CFString,
    leftValue: Float,
    rightValue: Float,
    duration: Double = 2.0,
    fps: Int32 = 30
  ) async throws {
    let width = 160
    let height = 90
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.hevc,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height,
        AVVideoColorPropertiesKey: [
          AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
          AVVideoTransferFunctionKey: transferFunction as String,
          AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020
        ],
        AVVideoCompressionPropertiesKey: [
          AVVideoAverageBitRateKey: 4_000_000,
          kVTCompressionPropertyKey_ProfileLevel as String: kVTProfileLevel_HEVC_Main10_AutoLevel as String
        ]
      ]
    )
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64RGBAHalf,
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height
      ]
    )
    writer.add(input)
    #expect(writer.startWriting())
    writer.startSession(atSourceTime: .zero)

    let leftBits = Float16(leftValue).bitPattern
    let rightBits = Float16(rightValue).bitPattern
    let alphaBits = Float16(1.0).bitPattern

    for frame in 0..<Int(duration * Double(fps)) {
      while !input.isReadyForMoreMediaData {
        try await Task.sleep(for: .milliseconds(2))
      }
      var pixelBuffer: CVPixelBuffer?
      CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_64RGBAHalf, nil, &pixelBuffer)
      let buffer = try #require(pixelBuffer)
      CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
      CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, transferFunction, .shouldPropagate)
      CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)

      CVPixelBufferLockBaseAddress(buffer, [])
      let base = try #require(CVPixelBufferGetBaseAddress(buffer))
      let stride = CVPixelBufferGetBytesPerRow(buffer)
      for y in 0..<height {
        let row = (base + y * stride).assumingMemoryBound(to: UInt16.self)
        for x in 0..<width {
          let value = x < width / 2 ? leftBits : rightBits
          row[x * 4 + 0] = value
          row[x * 4 + 1] = value
          row[x * 4 + 2] = value
          row[x * 4 + 3] = alphaBits
        }
      }
      CVPixelBufferUnlockBaseAddress(buffer, [])
      #expect(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: fps)))
    }
    input.markAsFinished()
    await writer.finishWriting()
    #expect(writer.status == .completed)
  }

  private func makeVideoWithContinuousTone(
    at url: URL,
    duration: Double,
    frequency: Double = 440,
    amplitude: Float = 0.5,
    sampleRate: Double = 44_100
  ) async throws {
    let dir = url.deletingLastPathComponent()
    let videoURL = dir.appendingPathComponent("silent-\(UUID().uuidString).mp4")
    let audioURL = dir.appendingPathComponent("tone-\(UUID().uuidString).wav")
    defer {
      try? FileManager.default.removeItem(at: videoURL)
      try? FileManager.default.removeItem(at: audioURL)
    }

    try await makeTestVideo(at: videoURL, duration: duration) { _ in 120 }

    let totalSamples = Int(duration * sampleRate)
    let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(totalSamples)))
    buffer.frameLength = AVAudioFrameCount(totalSamples)
    let data = try #require(buffer.floatChannelData?[0])
    for i in 0..<totalSamples {
      data[i] = amplitude * Float(sin(2 * .pi * frequency * (Double(i) / sampleRate)))
    }
    do {
      let file = try AVAudioFile(forWriting: audioURL, settings: format.settings)
      try file.write(from: buffer)
    }

    let composition = AVMutableComposition()
    var keptAssets: [AVURLAsset] = []
    for (srcURL, mediaType) in [(videoURL, AVMediaType.video), (audioURL, .audio)] {
      let asset = AVURLAsset(url: srcURL)
      keptAssets.append(asset)
      let sourceTrack = try #require(try await asset.loadTracks(withMediaType: mediaType).first)
      let track = try #require(composition.addMutableTrack(withMediaType: mediaType, preferredTrackID: kCMPersistentTrackID_Invalid))
      try track.insertTimeRange(CMTimeRange(start: .zero, duration: try await asset.load(.duration)), of: sourceTrack, at: .zero)
    }
    let session = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
    try await session.export(to: url, as: .mov)
    _ = keptAssets.count
  }

  private func readAudioPeaks(
    of composed: MusicVideoComposition,
    from start: Double,
    length: Double,
    block: Double
  ) throws -> [(time: Double, peak: Float)] {
    let sampleRate = 44_100.0
    let reader = try AVAssetReader(asset: composed.composition)
    let tracks = composed.composition.tracks(withMediaType: .audio)
    let output = AVAssetReaderAudioMixOutput(
      audioTracks: tracks,
      audioSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
        AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: 1
      ]
    )
    output.audioMix = composed.audioMix
    reader.add(output)
    reader.timeRange = CMTimeRange(
      start: CMTime(seconds: start, preferredTimescale: 600),
      duration: CMTime(seconds: length, preferredTimescale: 600)
    )
    #expect(reader.startReading())

    var samples: [Float] = []
    while let sb = output.copyNextSampleBuffer() {
      guard let dataBuffer = CMSampleBufferGetDataBuffer(sb) else { continue }
      let bytes = CMBlockBufferGetDataLength(dataBuffer)
      guard bytes > 0 else { continue }
      var chunk = [Float](repeating: 0, count: bytes / MemoryLayout<Float>.size)
      _ = chunk.withUnsafeMutableBytes {
        CMBlockBufferCopyDataBytes(dataBuffer, atOffset: 0, dataLength: bytes, destination: $0.baseAddress!)
      }
      samples.append(contentsOf: chunk)
    }

    let step = max(1, Int(block * sampleRate))
    return stride(from: 0, to: max(0, samples.count - step), by: step).map { idx in
      let t = start + Double(idx) / sampleRate
      let peak = samples[idx..<(idx + step)].map { abs($0) }.max() ?? 0
      return (t, peak)
    }
  }

  private func readAudioRMS(of composed: MusicVideoComposition, from start: Double, length: Double) throws -> Double {
    let sampleRate = 44_100.0
    let reader = try AVAssetReader(asset: composed.composition)
    let output = AVAssetReaderAudioMixOutput(
      audioTracks: composed.composition.tracks(withMediaType: .audio),
      audioSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
        AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: 1
      ]
    )
    output.audioMix = composed.audioMix
    reader.add(output)
    reader.timeRange = CMTimeRange(
      start: CMTime(seconds: start, preferredTimescale: 600),
      duration: CMTime(seconds: length, preferredTimescale: 600)
    )
    #expect(reader.startReading())

    var sumSquares = 0.0
    var count = 0
    while let sb = output.copyNextSampleBuffer() {
      guard let dataBuffer = CMSampleBufferGetDataBuffer(sb) else { continue }
      let bytes = CMBlockBufferGetDataLength(dataBuffer)
      guard bytes > 0 else { continue }
      var chunk = [Float](repeating: 0, count: bytes / MemoryLayout<Float>.size)
      _ = chunk.withUnsafeMutableBytes {
        CMBlockBufferCopyDataBytes(dataBuffer, atOffset: 0, dataLength: bytes, destination: $0.baseAddress!)
      }
      for sample in chunk {
        sumSquares += Double(sample) * Double(sample)
      }
      count += chunk.count
    }
    guard count > 0 else { return 0 }
    return sqrt(sumSquares / Double(count))
  }

  // MARK: - #88: HDR 色空間判定・保持・BT.709 トーンマップ書き出し

  @Test
  func colorSpaceDetectionAndExportResolutionWorkForAllVariants() {
    #expect(MusicVideoColorSpace.detect(
      primaries: AVVideoColorPrimaries_ITU_R_2020,
      transferFunction: AVVideoTransferFunction_ITU_R_2100_HLG,
      isHDRCharacteristic: true
    ) == .hdrHLG)
    #expect(MusicVideoColorSpace.detect(
      primaries: AVVideoColorPrimaries_ITU_R_2020,
      transferFunction: AVVideoTransferFunction_SMPTE_ST_2084_PQ,
      isHDRCharacteristic: true
    ) == .hdrPQ)
    #expect(MusicVideoColorSpace.detect(
      primaries: AVVideoColorPrimaries_P3_D65,
      transferFunction: AVVideoTransferFunction_ITU_R_709_2,
      isHDRCharacteristic: false
    ) == .sdrDisplayP3)
    #expect(MusicVideoColorSpace.detect(
      primaries: AVVideoColorPrimaries_ITU_R_709_2,
      transferFunction: AVVideoTransferFunction_ITU_R_709_2,
      isHDRCharacteristic: false
    ) == .sdrRec709)

    #expect(MusicVideoColorSpace.resolve(sources: [.sdrRec709, .hdrHLG]) == .hdrHLG)
    #expect(MusicVideoColorSpace.resolve(sources: [.sdrRec709, .hdrPQ]) == .hdrPQ)
    #expect(MusicVideoColorSpace.resolve(sources: [.sdrRec709, .sdrDisplayP3]) == .sdrDisplayP3)
    #expect(MusicVideoColorSpace.resolve(sources: [.sdrRec709]) == .sdrRec709)

    #expect(MusicVideoColorSpace.resolveExportColorSpace(source: .hdrHLG, codec: .hevc10Bit) == .hdrHLG)
    #expect(MusicVideoColorSpace.resolveExportColorSpace(source: .hdrPQ, codec: .hevc10Bit) == .hdrPQ)
    #expect(MusicVideoColorSpace.resolveExportColorSpace(source: .hdrHLG, codec: .h264) == .sdrRec709)
    #expect(MusicVideoColorSpace.resolveExportColorSpace(source: .hdrPQ, codec: .h264) == .sdrRec709)
  }

  @Test
  func hdrSourcesPreserveColorSpaceInHEVCAndToneMapInH264() async throws {
    let dir = try makeTempDir("hdr-export")
    defer { try? FileManager.default.removeItem(at: dir) }

    let hlgURL = dir.appendingPathComponent("hlg.mp4")
    let pqURL = dir.appendingPathComponent("pq.mp4")
    let musicURL = dir.appendingPathComponent("music.wav")
    try await makeHDRClip(
      at: hlgURL,
      transferFunction: AVVideoTransferFunction_ITU_R_2100_HLG as CFString,
      leftValue: 0.75,
      rightValue: 0.98
    )
    try await makeHDRClip(
      at: pqURL,
      transferFunction: AVVideoTransferFunction_SMPTE_ST_2084_PQ as CFString,
      leftValue: 0.58,
      rightValue: 0.75
    )
    try writeSilenceWAV(to: musicURL, duration: 2.0)

    let composer = MusicVideoComposer()
    let render = MusicVideoRenderSettings(width: 320, height: 180, framesPerSecond: 30)

    for (expectedColorSpace, clipURL, tag) in [
      (MusicVideoColorSpace.hdrHLG, hlgURL, "hlg"),
      (MusicVideoColorSpace.hdrPQ, pqURL, "pq")
    ] {
      let id = UUID()
      let plan = CutPlan(
        cuts: [PlannedCut(videoID: id, sourceStart: 0, duration: 1.5, timelineStart: 0, intensity: .medium)],
        duration: 1.5
      )
      let composed = try await composer.makeComposition(
        plan: plan,
        sourceURLs: [id: clipURL],
        audioURL: musicURL,
        render: render
      )
      #expect(composed.sourceColorSpace == expectedColorSpace)
      #expect(composed.videoComposition.colorTransferFunction == expectedColorSpace.transferFunction)

      // 1) H.264 書き出し: composed.videoComposition を壊さずに BT.709 へ変換してトーンマップする
      let h264URL = dir.appendingPathComponent("out-\(tag)-h264.mp4")
      try await composer.export(composed, to: h264URL, quality: .high, codec: .h264)
      #expect(composed.videoComposition.colorTransferFunction == expectedColorSpace.transferFunction)

      let h264Asset = AVURLAsset(url: h264URL)
      let h264Track = try #require(try await h264Asset.loadTracks(withMediaType: .video).first)
      let h264Desc = try #require(try await h264Track.load(.formatDescriptions).first)
      #expect(CMFormatDescriptionGetMediaSubType(h264Desc) == kCMVideoCodecType_H264)
      let h264TF = CMFormatDescriptionGetExtension(h264Desc, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
      #expect(h264TF == AVVideoTransferFunction_ITU_R_709_2)

      // 輝度差が白飛びで潰れていないこと（左: SDR 白、右: HDR ハイライト）
      let generator = AVAssetImageGenerator(asset: h264Asset)
      generator.requestedTimeToleranceBefore = .zero
      generator.requestedTimeToleranceAfter = .zero
      let (cgImage, _) = try await generator.image(at: CMTime(seconds: 0.5, preferredTimescale: 600))
      let dataProvider = try #require(cgImage.dataProvider)
      let rawData = try #require(dataProvider.data) as Data
      let bytesPerPixel = cgImage.bitsPerPixel / 8
      let bytesPerRow = cgImage.bytesPerRow
      let midY = cgImage.height / 2
      let leftX = cgImage.width / 4
      let rightX = cgImage.width * 3 / 4
      let leftLuma = rawData[midY * bytesPerRow + leftX * bytesPerPixel]
      let rightLuma = rawData[midY * bytesPerRow + rightX * bytesPerPixel]
      #expect(rightLuma > leftLuma + 10, "\(tag): 白飛びせず階調差を保つ (left=\(leftLuma), right=\(rightLuma))")

      // 2) HEVC 10-bit 書き出し: HDR 色空間・特性をそのまま保持する
      let hevcURL = dir.appendingPathComponent("out-\(tag)-hevc.mp4")
      try await composer.export(composed, to: hevcURL, quality: .high, codec: .hevc10Bit)
      let hevcAsset = AVURLAsset(url: hevcURL)
      let hevcTrack = try #require(try await hevcAsset.loadTracks(withMediaType: .video).first)
      let hevcDesc = try #require(try await hevcTrack.load(.formatDescriptions).first)
      #expect(CMFormatDescriptionGetMediaSubType(hevcDesc) == kCMVideoCodecType_HEVC)
      let hevcCharacteristics = try await hevcTrack.load(.mediaCharacteristics)
      #expect(hevcCharacteristics.contains(.containsHDRVideo))
      let hevcTF = CMFormatDescriptionGetExtension(hevcDesc, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
      #expect(hevcTF == expectedColorSpace.transferFunction)
    }
  }

  // MARK: - #96: 短尺カット(60ms以下)の適応的フェードによるクリックノイズ防止

  @Test
  func sourceAudioSeamDurationsClampAdaptivelyForShortCuts() {
    let normal = MusicVideoComposer.sourceAudioSeamDurations(
      previousDuration: 1.5, currentDuration: 1.5, boundaryTime: 1.5, fade: 0, totalDuration: 3.0
    )
    #expect(abs(normal.fadeOut - 0.03) < 1e-9)
    #expect(abs(normal.fadeIn - 0.03) < 1e-9)

    let short = MusicVideoComposer.sourceAudioSeamDurations(
      previousDuration: 0.05, currentDuration: 0.04, boundaryTime: 1.0, fade: 0, totalDuration: 2.0
    )
    #expect(abs(short.fadeOut - 0.0225) < 1e-9)
    #expect(abs(short.fadeIn - 0.018) < 1e-9)
    #expect(short.fadeOut + short.fadeIn < 0.05 + 0.04)

    let inFade = MusicVideoComposer.sourceAudioSeamDurations(
      previousDuration: 0.5, currentDuration: 0.5, boundaryTime: 0.4, fade: 0.5, totalDuration: 3.0
    )
    #expect(inFade.fadeOut == 0 && inFade.fadeIn == 0)
  }

  @Test
  func shortCutUnder60msStillAppliesSeamVolumeDip() async throws {
    let dir = try makeTempDir("short-cut-seam")
    defer { try? FileManager.default.removeItem(at: dir) }

    let videoURL = dir.appendingPathComponent("tone.mov")
    let musicURL = dir.appendingPathComponent("silence.wav")
    try await makeVideoWithContinuousTone(at: videoURL, duration: 4.0)
    try writeSilenceWAV(to: musicURL, duration: 3.0)

    let videoID = UUID()
    // 中央に 50ms（0.05s）の短尺カットを挟む: [0..1.0], [1.0..1.05], [1.05..2.0]
    let plan = CutPlan(
      cuts: [
        PlannedCut(videoID: videoID, sourceStart: 0.0, duration: 1.0, timelineStart: 0.0, intensity: .medium),
        PlannedCut(videoID: videoID, sourceStart: 2.0, duration: 0.05, timelineStart: 1.0, intensity: .intense),
        PlannedCut(videoID: videoID, sourceStart: 0.5, duration: 0.95, timelineStart: 1.05, intensity: .medium)
      ],
      duration: 2.0
    )
    var look = MusicVideoLookTuning()
    look.sourceAudio = .full

    let composed = try await MusicVideoComposer().makeComposition(
      plan: plan,
      sourceURLs: [videoID: videoURL],
      audioURL: musicURL,
      render: MusicVideoRenderSettings(width: 160, height: 90, framesPerSecond: 30),
      look: look
    )

    let peaks = try readAudioPeaks(of: composed, from: 0.85, length: 0.35, block: 0.002)
    func minPeak(in range: ClosedRange<Double>) -> Float {
      peaks.filter { range.contains($0.time) }.map(\.peak).min() ?? .infinity
    }
    func maxPeak(in range: ClosedRange<Double>) -> Float {
      peaks.filter { range.contains($0.time) }.map(\.peak).max() ?? 0
    }
    #expect(maxPeak(in: 0.86...0.95) > 0.35, "短尺カット手前は元音量を保つ")
    #expect(minPeak(in: 0.99...1.01) < 0.12, "1.0s の境界で音が絞られる")
    #expect(minPeak(in: 1.04...1.06) < 0.12, "1.05s の境界で音が絞られる")
    #expect(maxPeak(in: 1.12...1.18) > 0.35, "短尺カット直後は元音量に戻る")
  }

  // MARK: - #97: SourceAudioSeparator 失敗時のエラー伝播と元音声フォールバック

  @Test
  func audioSeparationFailurePropagatesErrorAndSupportsOriginalFallback() async throws {
    let dir = try makeTempDir("separation-failure")
    defer { try? FileManager.default.removeItem(at: dir) }

    let videoURL = dir.appendingPathComponent("tone.mov")
    let musicURL = dir.appendingPathComponent("silence.wav")
    try await makeVideoWithContinuousTone(at: videoURL, duration: 3.0)
    try writeSilenceWAV(to: musicURL, duration: 2.0)

    // cacheDirectory のパスに通常ファイルを置くことで write() を確実に失敗させる
    let blockingFile = dir.appendingPathComponent("not-a-directory")
    try Data("block".utf8).write(to: blockingFile)
    let failingSeparator = SourceAudioSeparator(cacheDirectory: blockingFile)

    let videoID = UUID()
    let plan = CutPlan(
      cuts: [PlannedCut(videoID: videoID, sourceStart: 0, duration: 2.0, timelineStart: 0, intensity: .medium)],
      duration: 2.0
    )
    var look = MusicVideoLookTuning()
    look.sourceAudio = .full
    look.sourceParts = [.effects]

    let composer = MusicVideoComposer()
    do {
      _ = try await composer.makeComposition(
        plan: plan,
        sourceURLs: [videoID: videoURL],
        audioURL: musicURL,
        render: MusicVideoRenderSettings(width: 160, height: 90, framesPerSecond: 30),
        look: look,
        audioSeparator: failingSeparator,
        separationFailurePolicy: .fail
      )
      Issue.record("分離失敗時は MusicVideoComposerError.audioSeparationFailed を投げるべきです")
    } catch let error as MusicVideoComposerError {
      guard case .audioSeparationFailed(let count, let reason) = error else {
        Issue.record("想定外のエラー種別: \(error)")
        return
      }
      #expect(count == 1)
      #expect(!reason.isEmpty)
    }

    // fallbackToOriginal 指定時は失敗一覧を保持しつつ元の素材音声を残す（サイレント無音化しない）
    let fallbackComposed = try await composer.makeComposition(
      plan: plan,
      sourceURLs: [videoID: videoURL],
      audioURL: musicURL,
      render: MusicVideoRenderSettings(width: 160, height: 90, framesPerSecond: 30),
      look: look,
      audioSeparator: failingSeparator,
      separationFailurePolicy: .fallbackToOriginal
    )
    #expect(fallbackComposed.audioSeparationFailures.count == 1)
    let rms = try readAudioRMS(of: fallbackComposed, from: 0.2, length: 1.4)
    #expect(rms > 0.1, "フォールバック時は元の音声が残ること (rms=\(rms))")
  }

  // 音声デバイスのない CI(仮想環境)では，AVPlayer と AudioQueue が固まり，テスト全体が 20 分の上限で打ち切られる
  // (AudioQueue の「Error (-4) getting reporterIDs」の直後に止まる)。手元の Mac では実行する。
  @Test(.disabled(if: isRunningOnCIOrInVirtualMachine(), "音声デバイスのない仮想環境(CI)では，再生の後始末で固まることがある"))
  @MainActor
  func viewModelSurfacesPromptOnSeparationFailureAndRetriesWithFallback() async throws {
    let dir = try makeTempDir("vm-separation-failure")
    let suite = "mv-sep-vm-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer {
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: dir)
    }

    let videoURL = dir.appendingPathComponent("tone.mov")
    let musicURL = dir.appendingPathComponent("silence.wav")
    try await makeVideoWithContinuousTone(at: videoURL, duration: 4.0)
    try writeSilenceWAV(to: musicURL, duration: 3.0)

    let blockingFile = dir.appendingPathComponent("not-a-directory")
    try Data("block".utf8).write(to: blockingFile)
    let failingSeparator = SourceAudioSeparator(cacheDirectory: blockingFile)

    let library = LibraryViewModel(storageEnvironment: LibraryStorageEnvironment(
      moviesDirectory: { dir },
      downloadsDirectory: { nil },
      createDirectory: { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
    ))
    let item = VideoItem(
      id: UUID(), originalFilename: "tone.mov", internalFilename: "", duration: 4.0,
      importDate: Date(), creationDate: nil, fileHash: "", mediaType: .video, externalFilePath: videoURL.path
    )
    library.videos = [item]

    let viewModel = MusicVideoViewModel(
      preferencesStore: MusicVideoPreferencesStore(defaults: defaults),
      audioSeparator: failingSeparator
    )
    defer {
      viewModel.cancelWork()
      viewModel.stopAllPlayback()
      viewModel.player.replaceCurrentItem(with: nil)
    }

    viewModel.attach(dataManager: library)
    viewModel.selectedVideoIDs = [item.id]
    viewModel.lookTuning.sourceAudio = .full
    viewModel.lookTuning.sourceParts = [.effects]
    viewModel.chooseMusic(musicURL)

    let deadline1 = Date().addingTimeInterval(30)
    while viewModel.fullAnalysis == nil || viewModel.isWorking {
      if Date() > deadline1 { throw TestWaitTimeout() }
      try await Task.sleep(for: .milliseconds(30))
    }

    viewModel.generate(dataManager: library)
    let deadline2 = Date().addingTimeInterval(30)
    while viewModel.audioSeparationFailurePrompt == nil && viewModel.errorMessage == nil && viewModel.plan == nil {
      if Date() > deadline2 { throw TestWaitTimeout() }
      try await Task.sleep(for: .milliseconds(30))
    }
    #expect(viewModel.audioSeparationFailurePrompt != nil)
    #expect(viewModel.plan == nil)

    // 「元の音声で続行」でフォールバック合成に成功し、警告メッセージが表示される
    viewModel.retryWithOriginalAudioFallback()
    let deadline3 = Date().addingTimeInterval(30)
    while viewModel.phase != .ready {
      if Date() > deadline3 { throw TestWaitTimeout() }
      try await Task.sleep(for: .milliseconds(30))
    }
    #expect(viewModel.audioSeparationFailurePrompt == nil)
    #expect(viewModel.audioSeparationWarning != nil)
    #expect(viewModel.plan != nil)
  }

  // MARK: - #98: ExportJob.pump の単調増加・直列進捗通知

  @Test
  func exportProgressRelayNeverRegressesAndDrainsInOrder() async {
    let log = LockedProgressLog()
    let relay = MusicVideoComposer.ExportProgressRelay { value in
      // コールバック側の実行時間が揺れても直列かつ単調増加であること
      if value < 0.3 {
        try? await Task.sleep(for: .milliseconds(15))
      }
      log.append(value)
    }

    for sample in [0.15, 0.10, 0.45, 0.30, 0.80, 0.75, 0.95, 1.0] {
      relay.yield(sample)
    }
    await relay.finish()

    let recorded = log.values
    #expect(recorded == [0.15, 0.45, 0.80, 0.95, 1.0])
    for pair in zip(recorded, recorded.dropFirst()) {
      #expect(pair.1 >= pair.0)
    }
  }

  @Test
  func realExportReportsMonotonicProgressEndingAtOne() async throws {
    let dir = try makeTempDir("export-progress")
    defer { try? FileManager.default.removeItem(at: dir) }

    let videoURL = dir.appendingPathComponent("src.mp4")
    let musicURL = dir.appendingPathComponent("music.wav")
    try await makeTestVideo(at: videoURL, duration: 4.0) { frame in UInt8((frame * 7) % 240) }
    try writeSilenceWAV(to: musicURL, duration: 3.0)

    let id = UUID()
    let plan = CutPlan(
      cuts: (0..<3).map { i in
        PlannedCut(videoID: id, sourceStart: Double(i), duration: 1.0, timelineStart: Double(i), intensity: .medium)
      },
      duration: 3.0
    )
    let composer = MusicVideoComposer()
    let composed = try await composer.makeComposition(
      plan: plan,
      sourceURLs: [id: videoURL],
      audioURL: musicURL,
      render: MusicVideoRenderSettings(width: 320, height: 180, framesPerSecond: 30)
    )

    let log = LockedProgressLog()
    let outURL = dir.appendingPathComponent("out.mp4")
    try await composer.export(composed, to: outURL) { value in
      log.append(value)
    }

    let values = log.values
    #expect(!values.isEmpty)
    #expect(values.last == 1.0)
    for value in values {
      #expect(value >= 0 && value <= 1)
    }
    for pair in zip(values, values.dropFirst()) {
      #expect(pair.1 >= pair.0, "進捗が巻き戻らないこと: \(values)")
    }
  }

  // MARK: - #114: 60fps & HEVC 10-bit 書き出し対応・設定互換

  @Test
  func preferencesDecodeLegacyDataAndPersistFrameRateAndCodec() throws {
    let legacyJSON = Data(#"{"cutStyle":"energetic","renderPreset":"landscapeHD","exportQuality":"standard"}"#.utf8)
    let decodedLegacy = try JSONDecoder().decode(MusicVideoPreferences.self, from: legacyJSON)
    #expect(decodedLegacy.frameRate == .fps30)
    #expect(decodedLegacy.exportCodec == .h264)
    #expect(decodedLegacy.cutStyle == .energetic)

    var prefs = MusicVideoPreferences()
    prefs.frameRate = .fps60
    prefs.exportCodec = .hevc10Bit
    let encoded = try JSONEncoder().encode(prefs)
    let roundTripped = try JSONDecoder().decode(MusicVideoPreferences.self, from: encoded)
    #expect(roundTripped.frameRate == .fps60)
    #expect(roundTripped.exportCodec == .hevc10Bit)

    let render30 = MusicVideoRenderPreset.landscapeFullHD.settings(frameRate: .fps30)
    let render60 = MusicVideoRenderPreset.landscapeFullHD.settings(frameRate: .fps60)
    #expect(render30.framesPerSecond == 30)
    #expect(render60.framesPerSecond == 60)
    #expect(MusicVideoExportQuality.high.videoBitRate(for: render60, codec: .h264) > MusicVideoExportQuality.high.videoBitRate(for: render30, codec: .h264))
    #expect(MusicVideoExportQuality.high.videoBitRate(for: render60, codec: .hevc10Bit) < MusicVideoExportQuality.high.videoBitRate(for: render60, codec: .h264))
  }

  @Test
  func exports60fpsHEVC10BitCorrectly() async throws {
    let dir = try makeTempDir("export-60fps-hevc")
    defer { try? FileManager.default.removeItem(at: dir) }

    let videoURL = dir.appendingPathComponent("src60.mp4")
    let musicURL = dir.appendingPathComponent("music.wav")
    try await makeTestVideo(at: videoURL, duration: 3.0, framesPerSecond: 60) { frame in
      UInt8(30 + (frame * 3) % 200)
    }
    try writeSilenceWAV(to: musicURL, duration: 2.0)

    let id = UUID()
    let plan = CutPlan(
      cuts: [
        PlannedCut(videoID: id, sourceStart: 0.0, duration: 1.0, timelineStart: 0.0, intensity: .medium),
        PlannedCut(videoID: id, sourceStart: 1.0, duration: 1.0, timelineStart: 1.0, intensity: .intense)
      ],
      duration: 2.0
    )
    let composer = MusicVideoComposer()
    let render = MusicVideoRenderSettings(width: 640, height: 360, framesPerSecond: 60)
    let composed = try await composer.makeComposition(
      plan: plan,
      sourceURLs: [id: videoURL],
      audioURL: musicURL,
      render: render
    )

    let outURL = dir.appendingPathComponent("out-60-hevc10.mp4")
    try await composer.export(composed, to: outURL, quality: .high, codec: .hevc10Bit)

    let asset = AVURLAsset(url: outURL)
    let videoTrack = try #require(try await asset.loadTracks(withMediaType: .video).first)
    let audioTracks = try await asset.loadTracks(withMediaType: .audio)
    #expect(audioTracks.count == 1)

    let nominalFPS = try await videoTrack.load(.nominalFrameRate)
    #expect(abs(Double(nominalFPS) - 60.0) < 1.5, "60fps で書き出されること (actual=\(nominalFPS))")

    let desc = try #require(try await videoTrack.load(.formatDescriptions).first)
    #expect(CMFormatDescriptionGetMediaSubType(desc) == kCMVideoCodecType_HEVC)
    #expect(abs(try await asset.load(.duration).seconds - 2.0) < 0.2)
  }
}
