import AVFoundation
import CoreVideo
import Foundation
import Testing
@testable import ArkServer

@Suite(.serialized)
@MainActor
struct SynchronizedPlayerGroupTests {
    // MARK: - Helpers

    private static func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SynchronizedPlayerGroupTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// テスト用の軽量 MP4 ファイルを指定尺で生成する。
    private static func makeTestVideo(at url: URL, durationSeconds: Double) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let width = 64
        let height = 64
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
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
                memset(base, frame % 2 == 0 ? 180 : 60, byteCount)
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            let pts = CMTime(value: CMTimeValue(frame), timescale: fps)
            adaptor.append(buffer, withPresentationTime: pts)
        }
        input.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error {
            throw error
        }
    }

    private static func waitUntil(
        timeoutSeconds: Double = 3.0,
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return condition()
    }

    // MARK: - #87: Fail-fast on failed item & async lead player election

    @Test func selectLeadPlayerIndexPicksLongestNonFailedDuration() {
        let idx = SynchronizedPlayerGroup.selectLeadPlayerIndex(
            durations: [1.0, 4.5, 2.0],
            failedIndices: []
        )
        #expect(idx == 1)
    }

    @Test func selectLeadPlayerIndexSkipsFailedLongestAndIgnoresNaN() {
        let idx = SynchronizedPlayerGroup.selectLeadPlayerIndex(
            durations: [.nan, 10.0, 3.0, nil],
            failedIndices: [1]
        )
        #expect(idx == 2)
    }

    @Test func selectLeadPlayerIndexFallsBackOrReturnsNilWhenAllFailed() {
        let unknownDurations = SynchronizedPlayerGroup.selectLeadPlayerIndex(
            durations: [.nan, nil, .infinity],
            failedIndices: [0]
        )
        #expect(unknownDurations == 1)

        let allFailed = SynchronizedPlayerGroup.selectLeadPlayerIndex(
            durations: [1.0, 2.0],
            failedIndices: [0, 1]
        )
        #expect(allFailed == nil)
    }

    @Test func failedPlayerExcludesItselfImmediatelyWithoutFiveSecondStall() async throws {
        let dir = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let validURL = dir.appendingPathComponent("valid.mp4")
        let missingURL = dir.appendingPathComponent("does-not-exist.mp4")
        try await Self.makeTestVideo(at: validURL, durationSeconds: 1.5)

        let group = SynchronizedPlayerGroup(urls: [validURL, missingURL])
        defer { group.cleanup() }

        var failedCallbacks: [Int] = []
        group.onPlayerFailed = { index, _ in
            failedCallbacks.append(index)
        }

        var started = false
        let startTime = Date()
        group.startInSync(atTimelineTime: 0) {
            started = true
        }

        let didStart = await Self.waitUntil(timeoutSeconds: 2.5) { started }
        let elapsed = Date().timeIntervalSince(startTime)

        #expect(didStart)
        // 旧実装では .failed を 5 秒待っていたため 5s 以上かかっていた。2.5s 未満で抜けることを確認する。
        #expect(elapsed < 2.5)
        #expect(group.failedPlayerIndices.contains(1))
        #expect(failedCallbacks.contains(1))
    }

    @Test func leadPlayerSwitchesToLongestValidVideoAfterMetadataLoads() async throws {
        let dir = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let shortURL = dir.appendingPathComponent("short.mp4")
        let longURL = dir.appendingPathComponent("long.mp4")
        try await Self.makeTestVideo(at: shortURL, durationSeconds: 1.0)
        try await Self.makeTestVideo(at: longURL, durationSeconds: 2.5)

        let group = SynchronizedPlayerGroup(urls: [shortURL, longURL])
        defer { group.cleanup() }

        var latestDuration: Double = 0
        group.onDurationUpdate = { duration in
            latestDuration = duration
        }

        let elected = await Self.waitUntil(timeoutSeconds: 3.0) {
            group.currentLeadPlayerIndex == 1 && latestDuration >= 2.0
        }
        #expect(elected)
        #expect(group.currentLeadPlayerIndex == 1)
    }

    // MARK: - #111: Parallel preroll & sync start

    @Test func startInSyncPrerollsAndStartsMultiplePlayersTogether() async throws {
        let dir = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        var urls: [URL] = []
        for i in 0..<3 {
            let url = dir.appendingPathComponent("clip-\(i).mp4")
            try await Self.makeTestVideo(at: url, durationSeconds: 2.0)
            urls.append(url)
        }

        let group = SynchronizedPlayerGroup(urls: urls)
        defer { group.cleanup() }

        var started = false
        group.startInSync(atTimelineTime: 0) {
            started = true
        }

        let didStart = await Self.waitUntil(timeoutSeconds: 3.0) { started }
        #expect(didStart)
        #expect(group.isPlaying)
        #expect(group.drift < 0.25)
    }

    // MARK: - #112: Variable rate, HoldBoost temporary rate, pitch preservation & drift correction

    @Test func evaluateDriftProducesMicroRatesAndHardResyncThresholds() {
        // 1. 閾値未満は補正なし
        let smallDrift = SynchronizedPlayerGroup.evaluateDrift(
            referenceTimelineTime: 5.0,
            playerTimelineTimes: [0: 5.0, 1: 5.015, 2: 4.985],
            playerDurations: [0: 10.0, 1: 10.0, 2: 10.0],
            baseRate: 1.0
        )
        #expect(smallDrift == .none)

        // 2. 微小ずれ（0.03〜0.15s）は進んでいる側をわずかに遅く、遅れている側を速くする
        let mediumDrift = SynchronizedPlayerGroup.evaluateDrift(
            referenceTimelineTime: 5.0,
            playerTimelineTimes: [0: 5.0, 1: 5.08, 2: 4.92],
            playerDurations: [0: 20.0, 1: 20.0, 2: 20.0],
            baseRate: 1.5
        )
        guard case .microAdjustRates(let rates) = mediumDrift else {
            Issue.record("Expected microAdjustRates for 0.08s drift, got \(mediumDrift)")
            return
        }
        #expect(rates[0] == Float(1.5))
        #expect((rates[1] ?? 1.5) < Float(1.5))
        #expect((rates[2] ?? 1.5) > Float(1.5))

        // 3. 大きなずれ（>= 0.15s）は再同期
        let largeDrift = SynchronizedPlayerGroup.evaluateDrift(
            referenceTimelineTime: 5.0,
            playerTimelineTimes: [0: 5.0, 1: 5.20],
            playerDurations: [0: 20.0, 1: 20.0],
            baseRate: 1.0
        )
        #expect(largeDrift == .hardResync)

        // 4. 既に終了した短い動画は無視される
        let finishedShortVideo = SynchronizedPlayerGroup.evaluateDrift(
            referenceTimelineTime: 5.0,
            playerTimelineTimes: [0: 5.0, 1: 2.0],
            playerDurations: [0: 20.0, 1: 2.0],
            baseRate: 1.0
        )
        #expect(finishedShortVideo == .none)
    }

    @Test func variableRateTemporaryBoostAndSpectralPitchAlgorithm() async throws {
        let dir = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let urlA = dir.appendingPathComponent("a.mp4")
        let urlB = dir.appendingPathComponent("b.mp4")
        try await Self.makeTestVideo(at: urlA, durationSeconds: 2.0)
        try await Self.makeTestVideo(at: urlB, durationSeconds: 2.0)

        let group = SynchronizedPlayerGroup(urls: [urlA, urlB])
        defer { group.cleanup() }

        for player in group.players {
            #expect(player.currentItem?.audioTimePitchAlgorithm == .spectral)
        }

        group.setPlaybackRate(1.5)
        #expect(group.playbackRate == 1.5)
        #expect(group.effectiveRate == 1.5)
        for player in group.players {
            #expect(player.defaultRate == Float(1.5))
        }

        var started = false
        group.startInSync(atTimelineTime: 0) {
            started = true
        }
        #expect(await Self.waitUntil(timeoutSeconds: 3.0) { started })

        // 一時的な2倍速ブースト
        group.beginTemporaryRate(2.0)
        #expect(group.effectiveRate == 2.0)
        for player in group.players {
            #expect(player.defaultRate == Float(2.0))
        }

        // ブースト解除（再生継続）
        group.endTemporaryRate(restoresPause: false)
        #expect(group.effectiveRate == 1.5)
        #expect(group.isPlaying)
        for player in group.players {
            #expect(player.defaultRate == Float(1.5))
        }

        // 停止状態へ戻すブースト解除
        group.beginTemporaryRate(2.0)
        #expect(group.effectiveRate == 2.0)
        group.endTemporaryRate(restoresPause: true)
        #expect(group.effectiveRate == 1.5)
        #expect(!group.isPlaying)
        for player in group.players {
            #expect(player.defaultRate == Float(1.5))
            #expect(player.rate == 0)
        }
    }
}
