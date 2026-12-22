// ArkServer/Features/Server/HLS/HLSTranscoder.swift

import AVFoundation
import CoreMedia
import Foundation
import UniformTypeIdentifiers
import VideoToolbox

nonisolated enum HLSTranscodeError: LocalizedError {
    case missingVideoTrack
    case invalidVideoSize
    case cannotAddReaderOutput
    case cannotStartReader(String)
    case readerFailed(String)
    case cannotCreateEncoder(OSStatus)
    case encodeFailed(OSStatus)
    case cannotAddWriterInput
    case cannotStartWriter(String)
    case appendFailed(String)
    case writerFailed(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .missingVideoTrack: return "動画トラックがありません．"
        case .invalidVideoSize: return "動画の解像度が不正です．"
        case .cannotAddReaderOutput: return "動画の読み取りを準備できませんでした．"
        case .cannotStartReader(let reason): return "動画の読み取りを開始できませんでした．\(reason)"
        case .readerFailed(let reason): return "動画の読み取りに失敗しました．\(reason)"
        case .cannotCreateEncoder(let status): return "H.264 エンコーダーを作れませんでした（\(status)）．"
        case .encodeFailed(let status): return "映像のエンコードに失敗しました（\(status)）．"
        case .cannotAddWriterInput: return "セグメントの書き出しを準備できませんでした．"
        case .cannotStartWriter(let reason): return "セグメントの書き出しを開始できませんでした．\(reason)"
        case .appendFailed(let reason): return "セグメントへ書き込めませんでした．\(reason)"
        case .writerFailed(let reason): return "セグメントの書き出しに失敗しました．\(reason)"
        case .cancelled: return "変換を中止しました．"
        }
    }
}

/// 元動画を開いて読んだもの．プレイリストの作成と変換の両方に使う．
nonisolated struct HLSPreparedSource: @unchecked Sendable {
    let asset: AVURLAsset
    let videoTrack: AVAssetTrack
    let audioTrack: AVAssetTrack?
    let naturalSize: CGSize
    let preferredTransform: CGAffineTransform
    let nominalFrameRate: Float
    let duration: CMTime
    let info: HLSSourceInfo

    static func load(url: URL) async throws -> HLSPreparedSource {
        let asset = AVURLAsset(url: url)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw HLSTranscodeError.missingVideoTrack
        }
        let audioTrack = try await asset.loadTracks(withMediaType: .audio).first
        let (naturalSize, transform, frameRate) = try await videoTrack.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let duration = try await asset.load(.duration)
        let displayRect = CGRect(origin: .zero, size: naturalSize).applying(transform)
        guard displayRect.width >= 2, displayRect.height >= 2 else { throw HLSTranscodeError.invalidVideoSize }
        let seconds = duration.seconds
        return HLSPreparedSource(
            asset: asset,
            videoTrack: videoTrack,
            audioTrack: audioTrack,
            naturalSize: naturalSize,
            preferredTransform: transform,
            nominalFrameRate: frameRate,
            duration: duration,
            info: HLSSourceInfo(
                durationSeconds: seconds.isFinite ? max(0, seconds) : 0,
                displaySize: displayRect.size,
                hasAudio: audioTrack != nil
            )
        )
    }
}

/// 変換の続行・一時停止・中止を，配信側から伝える．
nonisolated final class HLSTranscodeControl: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var demandedIndex: Int
    private var lastDemand = Date()

    init(startIndex: Int) {
        demandedIndex = startIndex
    }

    /// プレイヤーがこのセグメントを求めた．変換はここから先読みの分だけ進む．
    func demand(_ index: Int) {
        lock.withLock {
            demandedIndex = max(demandedIndex, index)
            lastDemand = Date()
        }
    }

    func cancel() {
        lock.withLock { cancelled = true }
    }

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    var latestDemand: (index: Int, at: Date) {
        lock.withLock { (demandedIndex, lastDemand) }
    }
}

/// 変換の結果を受け取る先．どれも変換用のスレッドから呼ばれる．
nonisolated struct HLSTranscodeEvents: Sendable {
    var initialization: @Sendable (Data) -> Void
    var segment: @Sendable (_ index: Int, _ data: Data) -> Void
    /// 終わった．最後まで変換できたときは最後のセグメント番号を，中止・失敗のときは nil とエラーを渡す．
    var finished: @Sendable (_ lastIndex: Int?, _ error: Error?) -> Void
}

/// 1 本の動画の 1 つの段を，指定したセグメントから順に fMP4 の HLS セグメントへ変換する（#131）．
///
/// - 映像は VideoToolbox で H.264 にし，各セグメントの先頭のフレームを必ずキーフレームにする．
///   そのうえで，セグメントの境目（`index × segmentDuration` 秒）で `AVAssetWriter.flushSegment()` を呼ぶ．
///   こうするとセグメントの長さがプレイリストの `#EXTINF` と一致し，途中から始めた変換のセグメントも同じ番号に並ぶ．
/// - 音声は AVAssetWriter が AAC にする（途中で切らないので，セグメントの境目で音が途切れない）．
/// - プレイヤーが求めた位置より `aheadLimit` 本先まで作ったら止まって待つ．求められないまま `idleTimeout` 秒たったら終わる．
nonisolated final class HLSTranscoder: @unchecked Sendable {
    let source: HLSPreparedSource
    let rendition: HLSRendition
    let startIndex: Int
    let segmentDuration: Double
    let control: HLSTranscodeControl
    let events: HLSTranscodeEvents
    let aheadLimit: Int
    let idleTimeout: TimeInterval

    /// 出力のフレームレートの上限（H.264 のレベルに収め，CPU も抑える）．
    static let maxFrameRate: Int32 = 30
    private static let timescale: CMTimeScale = 90_000

    init(
        source: HLSPreparedSource,
        rendition: HLSRendition,
        startIndex: Int,
        segmentDuration: Double,
        control: HLSTranscodeControl,
        events: HLSTranscodeEvents,
        aheadLimit: Int = 4,
        idleTimeout: TimeInterval = 30
    ) {
        self.source = source
        self.rendition = rendition
        self.startIndex = max(0, startIndex)
        self.segmentDuration = segmentDuration
        self.control = control
        self.events = events
        self.aheadLimit = max(1, aheadLimit)
        self.idleTimeout = idleTimeout
    }

    /// 専用のスレッドで変換を始める（読み書きを待つあいだスレッドを塞ぐので，Swift Concurrency のスレッドは使わない）．
    func start() {
        let thread = Thread { [self] in
            do {
                let last = try self.transcode()
                self.events.finished(last, nil)
            } catch {
                self.events.finished(nil, error)
            }
        }
        thread.name = "HLS transcode \(rendition.variant.label)"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    // MARK: 変換

    private func time(ofSegment index: Int) -> CMTime {
        CMTime(seconds: Double(index) * segmentDuration, preferredTimescale: Self.timescale)
    }

    private func transcode() throws -> Int? {
        let start = time(ofSegment: startIndex)
        let renderSize = CGSize(width: rendition.width, height: rendition.height)

        // 読み取り
        let reader = try AVAssetReader(asset: source.asset)
        reader.timeRange = CMTimeRange(start: start, duration: .positiveInfinity)

        let frameRate = Self.outputFrameRate(nominal: source.nominalFrameRate)
        let composition = AVMutableVideoComposition()
        composition.renderSize = renderSize
        composition.frameDuration = CMTime(value: 1, timescale: frameRate)
        let instruction = AVMutableVideoCompositionInstruction()
        // 合成の指示は動画の全体をちょうど覆う（はみ出すと読み取りを始められない）．
        instruction.timeRange = CMTimeRange(start: .zero, duration: source.duration)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: source.videoTrack)
        layer.setTransform(
            Self.renderTransform(naturalSize: source.naturalSize, preferredTransform: source.preferredTransform, renderSize: renderSize),
            at: .zero
        )
        instruction.layerInstructions = [layer]
        composition.instructions = [instruction]

        let videoOutput = AVAssetReaderVideoCompositionOutput(
            videoTracks: [source.videoTrack],
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        )
        videoOutput.videoComposition = composition
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else { throw HLSTranscodeError.cannotAddReaderOutput }
        reader.add(videoOutput)

        var audioOutput: AVAssetReaderAudioMixOutput?
        if let audioTrack = source.audioTrack {
            let output = AVAssetReaderAudioMixOutput(audioTracks: [audioTrack], audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ])
            output.alwaysCopiesSampleData = false
            if reader.canAdd(output) {
                reader.add(output)
                audioOutput = output
            }
        }

        guard reader.startReading() else {
            throw HLSTranscodeError.cannotStartReader(reader.error?.localizedDescription ?? "原因不明です．")
        }

        let encoder = try H264Encoder(rendition: rendition, frameRate: frameRate, segmentDuration: segmentDuration)
        let delegate = SegmentDelegate(events: events)
        var writer: AVAssetWriter?
        var videoInput: AVAssetWriterInput?
        var audioPump: AudioPump?

        defer {
            encoder.invalidate()
            if reader.status == .reading { reader.cancelReading() }
            if let openWriter = writer, openWriter.status == .writing { openWriter.cancelWriting() }
        }

        var segmentIndex = startIndex
        var boundary = time(ofSegment: segmentIndex + 1)
        var forceKeyFrame = true

        while true {
            if control.isCancelled { throw HLSTranscodeError.cancelled }
            guard let frame = videoOutput.copyNextSampleBuffer() else {
                if reader.status == .failed {
                    throw HLSTranscodeError.readerFailed(reader.error?.localizedDescription ?? "原因不明です．")
                }
                break
            }
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(frame) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(frame)
            // 読み取りの範囲より前のフレームは捨てる（範囲の頭で少し前から出てくることがある）．
            if pts < start { continue }

            if pts >= boundary, let activeWriter = writer {
                // 境目を越えた．ここまでの音声を入れてからセグメントを閉じる．
                try audioPump?.append(until: boundary, blocking: true)
                delegate.expectSegment(segmentIndex)
                activeWriter.flushSegment()
                // 映像の切れ目で複数の境目を一度に越えたときも，閉じるのは 1 回だけにする（空のセグメントを作らない）．
                segmentIndex = max(segmentIndex + 1, Int((pts.seconds / segmentDuration).rounded(.down)))
                boundary = time(ofSegment: segmentIndex + 1)
                forceKeyFrame = true
                try waitForDemand(segment: segmentIndex)
            }

            let encoded = try encoder.encode(pixelBuffer, pts: pts, duration: CMSampleBufferGetDuration(frame), forceKeyFrame: forceKeyFrame)
            forceKeyFrame = false

            for sample in encoded {
                if writer == nil {
                    // パススルーの入力には形式の手がかりが要るので，最初のフレームをエンコードしてから書き出しを始める．
                    guard let format = CMSampleBufferGetFormatDescription(sample) else { continue }
                    let created = try makeWriter(format: format, start: start, delegate: delegate, hasAudio: audioOutput != nil)
                    writer = created.writer
                    videoInput = created.video
                    if let audioOutput, let audioInput = created.audio {
                        audioPump = AudioPump(output: audioOutput, input: audioInput, writer: created.writer, start: start, control: control)
                    }
                }
                guard let activeWriter = writer, let activeVideoInput = videoInput else { continue }
                let samplePTS = CMSampleBufferGetPresentationTimeStamp(sample)
                while !activeVideoInput.isReadyForMoreMediaData {
                    if activeWriter.status == .failed { throw HLSTranscodeError.writerFailed(activeWriter.error?.localizedDescription ?? "") }
                    if control.isCancelled { throw HLSTranscodeError.cancelled }
                    // 書き出し側が音声を待っているときに止まらないよう，少し先までの音声を入れておく．
                    try audioPump?.append(until: samplePTS + CMTime(seconds: 1, preferredTimescale: Self.timescale), blocking: false)
                    usleep(2_000)
                }
                guard activeVideoInput.append(sample) else {
                    throw HLSTranscodeError.appendFailed(activeWriter.error?.localizedDescription ?? "映像")
                }
            }
            // 音声を映像の位置まで進めておく（交互に並べる）．
            try audioPump?.append(until: pts, blocking: true)
        }

        guard let finalWriter = writer, let finalVideoInput = videoInput else {
            // 開始位置より後ろにフレームが無い．
            return nil
        }
        try audioPump?.append(until: .positiveInfinity, blocking: true)
        audioPump?.finish()
        finalVideoInput.markAsFinished()
        delegate.expectSegment(segmentIndex)
        let done = DispatchSemaphore(value: 0)
        finalWriter.finishWriting { done.signal() }
        done.wait()
        if finalWriter.status == .failed {
            throw HLSTranscodeError.writerFailed(finalWriter.error?.localizedDescription ?? "原因不明です．")
        }
        return segmentIndex
    }

    private func makeWriter(
        format: CMFormatDescription,
        start: CMTime,
        delegate: SegmentDelegate,
        hasAudio: Bool
    ) throws -> (writer: AVAssetWriter, video: AVAssetWriterInput, audio: AVAssetWriterInput?) {
        let writer = AVAssetWriter(contentType: UTType(AVFileType.mp4.rawValue) ?? .mpeg4Movie)
        writer.outputFileTypeProfile = .mpeg4AppleHLS
        // 境目はこちらで flushSegment() して決める．
        writer.preferredOutputSegmentInterval = .indefinite
        writer.initialSegmentStartTime = start
        writer.delegate = delegate

        let video = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
        video.expectsMediaDataInRealTime = false
        guard writer.canAdd(video) else { throw HLSTranscodeError.cannotAddWriterInput }
        writer.add(video)

        var audio: AVAssetWriterInput?
        if hasAudio {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: HLSVariantProfile.audioBitsPerSecond
            ])
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) {
                writer.add(input)
                audio = input
            }
        }

        guard writer.startWriting() else {
            throw HLSTranscodeError.cannotStartWriter(writer.error?.localizedDescription ?? "原因不明です．")
        }
        writer.startSession(atSourceTime: start)
        return (writer, video, audio)
    }

    /// 先読みしすぎないよう，プレイヤーが近くまで求めてくるのを待つ．
    private func waitForDemand(segment index: Int) throws {
        while true {
            if control.isCancelled { throw HLSTranscodeError.cancelled }
            let demand = control.latestDemand
            if index <= demand.index + aheadLimit { return }
            if Date().timeIntervalSince(demand.at) > idleTimeout {
                control.cancel()
                throw HLSTranscodeError.cancelled
            }
            usleep(100_000)
        }
    }

    // MARK: 純粋な計算（テスト用に公開）

    /// 出力のフレームレート．元が分からなければ 30，上限は `maxFrameRate`．
    static func outputFrameRate(nominal: Float) -> Int32 {
        guard nominal.isFinite, nominal >= 1 else { return maxFrameRate }
        return min(maxFrameRate, Int32(nominal.rounded()))
    }

    /// 回転（`preferredTransform`）を反映し，`renderSize` に収める変換．
    static func renderTransform(naturalSize: CGSize, preferredTransform: CGAffineTransform, renderSize: CGSize) -> CGAffineTransform {
        let rect = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        guard rect.width > 0, rect.height > 0 else { return preferredTransform }
        return preferredTransform
            .concatenating(CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
            .concatenating(CGAffineTransform(scaleX: renderSize.width / rect.width, y: renderSize.height / rect.height))
    }
}

// MARK: - H.264 エンコーダー

/// VideoToolbox の H.264 エンコーダー．1 フレームずつ同期でエンコードし，キーフレームを指定できる．
private nonisolated final class H264Encoder: @unchecked Sendable {
    private let session: VTCompressionSession
    private let lock = NSLock()
    private var output: [CMSampleBuffer] = []
    private var failure: OSStatus = noErr

    init(rendition: HLSRendition, frameRate: Int32, segmentDuration: Double) throws {
        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(rendition.width),
            height: Int32(rendition.height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &created
        )
        guard status == noErr, let created else { throw HLSTranscodeError.cannotCreateEncoder(status) }
        session = created

        let profileLevel: CFString
        switch rendition.variant.profile {
        case .baseline30: profileLevel = kVTProfileLevel_H264_Baseline_AutoLevel
        case .main31: profileLevel = kVTProfileLevel_H264_Main_AutoLevel
        case .high40: profileLevel = kVTProfileLevel_H264_High_AutoLevel
        }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: profileLevel)
        // B フレームを使わない（出てくる順 = 表示順にして，境目の扱いを単純にする）．
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: rendition.variant.videoBitsPerSecond))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: frameRate))
        // キーフレームはセグメントの頭で必ず入れる．間隔の上限はセグメントの長さにしておく．
        VTSessionSetProperty(
            session,
            key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration,
            value: NSNumber(value: segmentDuration)
        )
        VTCompressionSessionPrepareToEncodeFrames(session)
    }

    func encode(_ pixelBuffer: CVPixelBuffer, pts: CMTime, duration: CMTime, forceKeyFrame: Bool) throws -> [CMSampleBuffer] {
        let properties: CFDictionary? = forceKeyFrame
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame as String: true] as CFDictionary
            : nil
        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: pts,
            duration: duration,
            frameProperties: properties,
            infoFlagsOut: nil
        ) { [self] status, _, sampleBuffer in
            lock.withLock {
                if status != noErr {
                    failure = status
                } else if let sampleBuffer {
                    output.append(sampleBuffer)
                }
            }
        }
        guard status == noErr else { throw HLSTranscodeError.encodeFailed(status) }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: pts)
        return try lock.withLock {
            if failure != noErr { throw HLSTranscodeError.encodeFailed(failure) }
            let samples = output
            output.removeAll()
            return samples
        }
    }

    func invalidate() {
        VTCompressionSessionInvalidate(session)
    }
}

// MARK: - 音声

/// 読み取った音声（PCM）を，映像の位置に合わせて書き出し側へ入れる．
private nonisolated final class AudioPump {
    private let output: AVAssetReaderOutput
    private let input: AVAssetWriterInput
    private let writer: AVAssetWriter
    private let start: CMTime
    private let control: HLSTranscodeControl
    private var pending: CMSampleBuffer?
    private var finished = false

    init(output: AVAssetReaderOutput, input: AVAssetWriterInput, writer: AVAssetWriter, start: CMTime, control: HLSTranscodeControl) {
        self.output = output
        self.input = input
        self.writer = writer
        self.start = start
        self.control = control
    }

    /// `limit` より前に始まる音声を入れる．`blocking` が false なら，書き出し側が受け取れないときはすぐ戻る．
    func append(until limit: CMTime, blocking: Bool) throws {
        while !finished {
            if pending == nil {
                guard let next = output.copyNextSampleBuffer() else {
                    finish()
                    return
                }
                pending = next
            }
            guard let sample = pending else { return }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            let end = pts + CMSampleBufferGetDuration(sample)
            if end <= start {
                pending = nil
                continue
            }
            if pts >= limit { return }
            while !input.isReadyForMoreMediaData {
                if !blocking { return }
                if writer.status == .failed { throw HLSTranscodeError.writerFailed(writer.error?.localizedDescription ?? "") }
                if control.isCancelled { throw HLSTranscodeError.cancelled }
                usleep(2_000)
            }
            guard input.append(sample) else {
                throw HLSTranscodeError.appendFailed(writer.error?.localizedDescription ?? "音声")
            }
            pending = nil
        }
    }

    func finish() {
        guard !finished else { return }
        finished = true
        pending = nil
        input.markAsFinished()
    }
}

// MARK: - セグメントの受け取り

/// AVAssetWriter が出したセグメントを，番号を付けて渡す．
/// 番号は，閉じた順（`expectSegment` を呼んだ順）に付ける．AVAssetWriter はセグメントを閉じた順に出す．
private nonisolated final class SegmentDelegate: NSObject, AVAssetWriterDelegate, @unchecked Sendable {
    private let events: HLSTranscodeEvents
    private let lock = NSLock()
    private var expected: [Int] = []

    init(events: HLSTranscodeEvents) {
        self.events = events
    }

    func expectSegment(_ index: Int) {
        lock.withLock { expected.append(index) }
    }

    func assetWriter(
        _ writer: AVAssetWriter,
        didOutputSegmentData segmentData: Data,
        segmentType: AVAssetSegmentType,
        segmentReport: AVAssetSegmentReport?
    ) {
        switch segmentType {
        case .initialization:
            events.initialization(segmentData)
        case .separable:
            let index: Int? = lock.withLock { expected.isEmpty ? nil : expected.removeFirst() }
            if let index { events.segment(index, segmentData) }
        @unknown default:
            break
        }
    }
}
