import AVFoundation
import CoreVideo
import Foundation
import Testing
@testable import ArkServer

@Suite(.serialized)
struct VideoThumbnailExtractionPolicyTests {
    // MARK: - Unit tests

    @Test
    func listThumbnailUsesTwoSecondKeyframeToleranceOnStandardVideos() {
        let tolerances = VideoThumbnailExtractionPolicy.tolerances(
            for: .listThumbnail,
            duration: 60.0
        )
        #expect(tolerances.before.seconds == 2.0)
        #expect(tolerances.after.seconds == 2.0)
    }

    @Test
    func timedPreviewUsesHalfSecondToleranceOnStandardVideos() {
        let tolerances = VideoThumbnailExtractionPolicy.tolerances(
            for: .timedPreview,
            duration: 60.0
        )
        #expect(tolerances.before.seconds == 0.5)
        #expect(tolerances.after.seconds == 0.5)
    }

    @Test
    func exactFrameUsesZeroTolerance() {
        let tolerances = VideoThumbnailExtractionPolicy.tolerances(
            for: .exactFrame,
            duration: 60.0
        )
        #expect(tolerances.before == .zero)
        #expect(tolerances.after == .zero)
    }

    @Test
    func shortVideosClampToleranceToQuarterDuration() {
        let listShort = VideoThumbnailExtractionPolicy.tolerances(
            for: .listThumbnail,
            duration: 1.0
        )
        #expect(abs(listShort.before.seconds - 0.25) < 0.005)
        #expect(abs(listShort.after.seconds - 0.25) < 0.005)

        let previewShort = VideoThumbnailExtractionPolicy.tolerances(
            for: .timedPreview,
            duration: 1.0
        )
        #expect(abs(previewShort.before.seconds - 0.25) < 0.005)

        let invalidDuration = VideoThumbnailExtractionPolicy.tolerances(
            for: .listThumbnail,
            duration: .nan
        )
        #expect(invalidDuration.before.seconds == 2.0)
        #expect(invalidDuration.after.seconds == 2.0)

        let zeroDuration = VideoThumbnailExtractionPolicy.tolerances(
            for: .timedPreview,
            duration: 0.0
        )
        #expect(zeroDuration.before.seconds == 0.5)
        #expect(zeroDuration.after.seconds == 0.5)
    }

    @Test
    func maximumSizePreservesCropHeadroomForSquareThumbnails() {
        let original = VideoThumbnailExtractionPolicy.maximumSize(
            for: CGSize(width: 400, height: 400),
            isOriginal: true
        )
        #expect(original == CGSize(width: 400, height: 400))

        let cropped = VideoThumbnailExtractionPolicy.maximumSize(
            for: CGSize(width: 400, height: 400),
            isOriginal: false
        )
        #expect(cropped == CGSize(width: 800, height: 800))

        let zero = VideoThumbnailExtractionPolicy.maximumSize(
            for: .zero,
            isOriginal: false
        )
        #expect(zero == .zero)
    }

    // MARK: - HEVC integration test

    @Test @MainActor
    func hevcVideoThumbnailExtractionRespectsMaximumSizeAndProducesValidImage() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VideoThumbPolicy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("sample-hevc.mp4")
        try await Self.makeHEVCTestVideo(at: url, width: 1280, height: 720, durationSeconds: 3.0)

        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        VideoThumbnailExtractionPolicy.configure(
            generator,
            purpose: .listThumbnail,
            duration: 3.0,
            targetSize: CGSize(width: 400, height: 400),
            isOriginal: false
        )
        #expect(generator.requestedTimeToleranceBefore > .zero)
        #expect(generator.requestedTimeToleranceAfter > .zero)
        #expect(generator.maximumSize == CGSize(width: 800, height: 800))

        let listImage = try await generator.image(at: CMTime(seconds: 1.0, preferredTimescale: 600)).image
        #expect(listImage.width <= 800)
        #expect(listImage.height <= 800)

        let liveImage = try #require(
            await PlayerThumbnailGenerator.generateLiveThumbnail(
                for: asset,
                at: CMTime(seconds: 1.0, preferredTimescale: 600)
            )
        )
        #expect(max(liveImage.width, liveImage.height) <= 640)
    }

    private static func makeHEVCTestVideo(
        at url: URL,
        width: Int,
        height: Int,
        durationSeconds: Double
    ) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false

        let pixelAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: pixelAttributes
        )
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        let fps: Int32 = 10
        let frameCount = max(2, Int((durationSeconds * Double(fps)).rounded()))
        for frame in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            var maybeBuffer: CVPixelBuffer?
            CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_32BGRA,
                pixelAttributes as CFDictionary,
                &maybeBuffer
            )
            guard let buffer = maybeBuffer else { continue }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                let byteCount = CVPixelBufferGetBytesPerRow(buffer) * height
                memset(base, 140, byteCount)
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: fps))
        }
        input.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error {
            throw error
        }
    }
}
