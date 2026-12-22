// ArkServerTests/OnDemandHLSManagerTests.swift

import AVFoundation
import CoreGraphics
import Foundation
import Testing
@testable import ArkServer

struct OnDemandHLSManagerTests {
    // MARK: プレイリスト

    @Test func masterPlaylistListsOnlyRenditionsNotLargerThanTheSourceWithRelativeURIs() {
        let source = HLSSourceInfo(durationSeconds: 10, displaySize: CGSize(width: 1280, height: 720), hasAudio: true)
        let renditions = HLSRendition.ladder(for: source)
        #expect(renditions.map(\.variant.label) == ["720p", "480p"])

        let master = HLSPlaylist.master(renditions: renditions, hasAudio: true)
        #expect(master.hasPrefix("#EXTM3U\n#EXT-X-VERSION:7\n"))
        #expect(master.contains("RESOLUTION=1280x720,CODECS=\"avc1.4d401f,mp4a.40.2\""))
        #expect(master.contains("BANDWIDTH=\(2_600_000 + 128_000)"))
        #expect(master.contains("RESOLUTION=854x480"))
        #expect(master.contains("\n720p/playlist.m3u8\n"))
        #expect(master.contains("\n480p/playlist.m3u8\n"))
        #expect(!master.contains("1080p"))
        // 絶対パスや PIN を URL に載せない
        #expect(!master.contains("/hls/"))
        #expect(!master.contains("pin"))
    }

    @Test func masterPlaylistOmitsTheAudioCodecWhenTheSourceHasNoAudio() {
        let source = HLSSourceInfo(durationSeconds: 10, displaySize: CGSize(width: 1920, height: 1080), hasAudio: false)
        let master = HLSPlaylist.master(renditions: HLSRendition.ladder(for: source), hasAudio: false)
        #expect(master.contains("CODECS=\"avc1.640028\""))
        #expect(!master.contains("mp4a"))
        #expect(master.contains("BANDWIDTH=5800000,"))
    }

    @Test func mediaPlaylistHasOneEntryPerSegmentAndAShorterLastSegment() {
        let media = HLSPlaylist.media(durationSeconds: 10, segmentDuration: 4)
        #expect(media.contains("#EXT-X-PLAYLIST-TYPE:VOD"))
        #expect(media.contains("#EXT-X-TARGETDURATION:4"))
        #expect(media.contains("#EXT-X-MAP:URI=\"init.mp4\""))
        #expect(media.contains("#EXTINF:4.000,\nseg_0.m4s\n#EXTINF:4.000,\nseg_1.m4s\n#EXTINF:2.000,\nseg_2.m4s\n#EXT-X-ENDLIST\n"))
        #expect(!media.contains("seg_3.m4s"))

        #expect(HLSPlaylist.segmentCount(durationSeconds: 8, segmentDuration: 4) == 2)
        #expect(HLSPlaylist.segmentCount(durationSeconds: 8.001, segmentDuration: 4) == 3)
        #expect(HLSPlaylist.segmentCount(durationSeconds: 0, segmentDuration: 4) == 0)
        #expect(HLSPlaylist.segmentCount(durationSeconds: .nan, segmentDuration: 4) == 0)
    }

    @Test func renditionsKeepTheAspectRatioAndNeverUpscale() {
        // 縦長は短い辺（幅）を段の高さにそろえる
        let portrait = HLSRendition.make(variant: HLSVariantProfile.defaultLadder[1], displaySize: CGSize(width: 1080, height: 1920))
        #expect(portrait?.width == 720)
        #expect(portrait?.height == 1280)
        // 480p より小さい動画は，最も小さい段を元の大きさのまま出す
        let tiny = HLSRendition.ladder(for: HLSSourceInfo(durationSeconds: 5, displaySize: CGSize(width: 320, height: 240), hasAudio: false))
        #expect(tiny.count == 1)
        #expect(tiny.first?.variant.label == "480p")
        #expect(tiny.first?.width == 320)
        #expect(tiny.first?.height == 240)
        // 1088 のような端数も 1080p とみなす
        let labels = HLSRendition.ladder(for: HLSSourceInfo(durationSeconds: 5, displaySize: CGSize(width: 1920, height: 1088), hasAudio: true))
            .map(\.variant.label)
        #expect(labels == ["1080p", "720p", "480p"])
    }

    @Test func fileNamesAcceptOnlyTheNamesThePlaylistsUse() {
        #expect(HLSFileName("playlist.m3u8") == .mediaPlaylist)
        #expect(HLSFileName("init.mp4") == .initialization)
        #expect(HLSFileName("seg_0.m4s") == .segment(0))
        #expect(HLSFileName("seg_12.m4s") == .segment(12))
        #expect(HLSFileName("seg_012.m4s") == nil)
        #expect(HLSFileName("seg_-1.m4s") == nil)
        #expect(HLSFileName("seg_+1.m4s") == nil)
        #expect(HLSFileName("seg_.m4s") == nil)
        #expect(HLSFileName("seg_99999999.m4s") == nil)
        #expect(HLSFileName("../library.json") == nil)
        #expect(HLSFileName.segment(7).fileName == "seg_7.m4s")
    }

    // MARK: キャッシュの上限

    @Test func ledgerEvictsTheLeastRecentlyUsedSegmentsOverTheLimit() {
        var ledger = HLSSegmentCacheLedger(maxBytes: 100)
        #expect(ledger.record("a", bytes: 40).isEmpty)
        #expect(ledger.record("b", bytes: 40).isEmpty)
        ledger.touch("a")
        // c を足すと 120 > 100．最後に使ってから長い b を消す
        #expect(ledger.record("c", bytes: 40) == ["b"])
        #expect(ledger.totalBytes == 80)
        #expect(ledger.contains("a"))
        #expect(!ledger.contains("b"))
        // 上限より大きい 1 本は，ほかを全部消しても残す（いま書いたものは消さない）
        #expect(Set(ledger.record("huge", bytes: 500)) == ["a", "c"])
        #expect(ledger.contains("huge"))
        ledger.remove("huge")
        #expect(ledger.totalBytes == 0)
        #expect(ledger.count == 0)
    }

    // MARK: 変換を待つか，始めるか

    @Test func plannerWaitsForANearbySessionAndStartsANewOneOnSeek() {
        let a = UUID(), b = UUID()
        let sessions = [
            HLSSessionPlanner.LiveSession(id: a, nextIndex: 5),
            HLSSessionPlanner.LiveSession(id: b, nextIndex: 40)
        ]
        #expect(HLSSessionPlanner.plan(index: 5, sessions: sessions, reuseWindow: 3) == .wait(sessionID: a))
        #expect(HLSSessionPlanner.plan(index: 8, sessions: sessions, reuseWindow: 3) == .wait(sessionID: a))
        #expect(HLSSessionPlanner.plan(index: 9, sessions: sessions, reuseWindow: 3) == .start(at: 9))
        // 後ろへ戻ったら，そこから始める
        #expect(HLSSessionPlanner.plan(index: 2, sessions: sessions, reuseWindow: 3) == .start(at: 2))
        #expect(HLSSessionPlanner.plan(index: 41, sessions: sessions, reuseWindow: 3) == .wait(sessionID: b))
        #expect(HLSSessionPlanner.plan(index: 0, sessions: [], reuseWindow: 3) == .start(at: 0))
    }

    // MARK: 変換の計算

    @Test func renderTransformRotatesPortraitVideoIntoTheRenderRect() {
        // 縦に撮った動画（1920×1080 を 90° 回して表示）
        let rotate = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)
        let transform = HLSTranscoder.renderTransform(
            naturalSize: CGSize(width: 1920, height: 1080),
            preferredTransform: rotate,
            renderSize: CGSize(width: 720, height: 1280)
        )
        let rect = CGRect(x: 0, y: 0, width: 1920, height: 1080).applying(transform)
        #expect(abs(rect.minX) < 0.001)
        #expect(abs(rect.minY) < 0.001)
        #expect(abs(rect.width - 720) < 0.001)
        #expect(abs(rect.height - 1280) < 0.001)
    }

    @Test func outputFrameRateIsCappedAndDefaultsTo30() {
        #expect(HLSTranscoder.outputFrameRate(nominal: 0) == 30)
        #expect(HLSTranscoder.outputFrameRate(nominal: .nan) == 30)
        #expect(HLSTranscoder.outputFrameRate(nominal: 23.976) == 24)
        #expect(HLSTranscoder.outputFrameRate(nominal: 59.94) == 30)
    }

    // MARK: 実際に変換する

    /// 10 秒の動画を 4 秒ずつのセグメントにする．途中から求めたときも，頭から順に求めたときも，
    /// セグメントの開始時刻（tfdt）がプレイリストの位置と一致する．
    @Test func transcodesFMP4SegmentsOnDemandFromAnyPosition() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hls-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceURL = directory.appendingPathComponent("source.mp4")
        try await Self.writeSmallVideo(to: sourceURL, seconds: 10)
        let mediaID = UUID()

        // 途中（seg_2）から求める
        let seekManager = OnDemandHLSManager(rootURL: directory.appendingPathComponent("cache-seek"), waitTimeout: .seconds(60))
        defer { seekManager.cancelAll() }
        let lastURL = try #require(fileURL(await seekManager.file(mediaID: mediaID, variant: "480p", name: .segment(2), sourceURL: sourceURL)))
        let initAfterSeek = try #require(fileURL(await seekManager.file(mediaID: mediaID, variant: "480p", name: .initialization, sourceURL: sourceURL)))
        let seekTimescale = try #require(Self.firstMediaTimescale(in: Data(contentsOf: initAfterSeek)))
        let lastStart = try #require(Self.baseMediaDecodeTime(in: Data(contentsOf: lastURL)))
        #expect(abs(Double(lastStart) / Double(seekTimescale) - 8.0) < 0.15)

        // 頭から順に求める
        let manager = OnDemandHLSManager(rootURL: directory.appendingPathComponent("cache"), waitTimeout: .seconds(60))
        defer { manager.cancelAll() }
        let master = try #require(await manager.masterPlaylist(mediaID: mediaID, sourceURL: sourceURL))
        #expect(master.contains("480p/playlist.m3u8"))
        #expect(master.contains("RESOLUTION=320x180"))
        let media = try #require(await manager.mediaPlaylist(mediaID: mediaID, variant: "480p", sourceURL: sourceURL))
        #expect(media.contains("seg_2.m4s"))
        #expect(await manager.mediaPlaylist(mediaID: mediaID, variant: "1080p", sourceURL: sourceURL) == nil)

        let initURL = try #require(fileURL(await manager.file(mediaID: mediaID, variant: "480p", name: .initialization, sourceURL: sourceURL)))
        let initData = try Data(contentsOf: initURL)
        #expect(Self.contains(initData, box: "ftyp"))
        #expect(Self.contains(initData, box: "moov"))
        let timescale = try #require(Self.firstMediaTimescale(in: initData))

        for index in 0..<3 {
            let url = try #require(fileURL(await manager.file(mediaID: mediaID, variant: "480p", name: .segment(index), sourceURL: sourceURL)))
            let data = try Data(contentsOf: url)
            #expect(Self.contains(data, box: "moof"))
            #expect(Self.contains(data, box: "mdat"))
            let start = try #require(Self.baseMediaDecodeTime(in: data))
            #expect(abs(Double(start) / Double(timescale) - Double(index) * 4) < 0.15)
        }
        #expect(await manager.file(mediaID: mediaID, variant: "480p", name: .segment(3), sourceURL: sourceURL) == .notFound)
        #expect(await manager.file(mediaID: mediaID, variant: "1080p", name: .segment(0), sourceURL: sourceURL) == .notFound)
        #expect(manager.cachedBytes > 0)
    }

    // MARK: 補助

    private func fileURL(_ result: OnDemandHLSManager.FileResult) -> URL? {
        if case .file(let url) = result { return url }
        return nil
    }

    private static func range(of box: String, in data: Data) -> Range<Data.Index>? {
        data.range(of: Data(box.utf8))
    }

    private static func contains(_ data: Data, box: String) -> Bool {
        range(of: box, in: data) != nil
    }

    private static func bigEndian(_ data: Data, at offset: Int, count: Int) -> UInt64? {
        guard offset >= data.startIndex, offset + count <= data.endIndex else { return nil }
        return data[offset..<(offset + count)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }

    /// 最初の `mdhd` の timescale（初期化セグメントの最初のトラック = 映像）．
    private static func firstMediaTimescale(in data: Data) -> UInt64? {
        guard let box = range(of: "mdhd", in: data), box.upperBound < data.endIndex else { return nil }
        let version = data[box.upperBound]
        return bigEndian(data, at: box.upperBound + 4 + (version == 1 ? 16 : 8), count: 4)
    }

    /// 最初の `tfdt` の baseMediaDecodeTime．
    private static func baseMediaDecodeTime(in data: Data) -> UInt64? {
        guard let box = range(of: "tfdt", in: data), box.upperBound < data.endIndex else { return nil }
        let version = data[box.upperBound]
        return bigEndian(data, at: box.upperBound + 4, count: version == 1 ? 8 : 4)
    }

    /// 小さな H.264 の動画を書き出す（1 秒 10 コマ，320×180）．HTTP のテストからも使う．
    static func writeSmallVideo(to url: URL, seconds: Int) async throws {
        struct WriteFailed: Error {}
        let width = 320, height = 180, framesPerSecond: Int32 = 10
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? WriteFailed() }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<(seconds * Int(framesPerSecond)) {
            let deadline = Date().addingTimeInterval(30)
            while !input.isReadyForMoreMediaData {
                if writer.status == .failed || Date() > deadline { throw writer.error ?? WriteFailed() }
                try await Task.sleep(for: .milliseconds(2))
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
            guard let pixelBuffer = buffer else { throw WriteFailed() }
            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            guard let rawBase = CVPixelBufferGetBaseAddress(pixelBuffer) else {
                CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
                throw WriteFailed()
            }
            let base = rawBase.assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRow(pixelBuffer)
            for y in 0..<height {
                for x in 0..<width {
                    let value = UInt8(truncatingIfNeeded: x + y + frame * 7)
                    let pixel = base + y * stride + x * 4
                    pixel[0] = value; pixel[1] = value; pixel[2] = value; pixel[3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            guard adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: framesPerSecond)) else {
                throw writer.error ?? WriteFailed()
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? WriteFailed() }
    }
}
