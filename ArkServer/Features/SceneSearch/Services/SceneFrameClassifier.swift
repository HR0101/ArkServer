// ArkServer/Features/SceneSearch/Services/SceneFrameClassifier.swift

import AVFoundation
import CoreGraphics
import Foundation
import Vision

// MARK: - 動画のフレームにラベルを付ける (#130)
//
// 一定の間隔でフレームを小さく起こし，Vision の画像分類（`VNClassifyImageRequest`）にかける．
// モデルは OS に入っているものを使うので，アプリに同梱するファイルはない．
//
// 再生やサーバーの応答を邪魔しないための工夫:
// - フレームは小さく（長辺 `frameMaximumSide`）起こし，時刻の誤差も許して近くのキーフレームで済ませる
//   （時刻ぴったりのフレームを起こすと毎回キーフレームから復号し直すことになり重い）．
// - 1枚ごとに `shouldPause` を聞き，止めてほしいあいだ（再生中など）は待つ．
// - 呼び出し側は優先度の低いタスクから呼ぶ．
nonisolated enum SceneFrameClassifier {
    /// 1本ぶんの結果．
    nonisolated struct Output: Sendable {
        let frames: [SceneFrameLabels]
        /// 起こせたフレームの枚数．0 なら動画を読み取れなかった．
        let decodedFrameCount: Int
    }

    /// フレームを起こす間隔の基本（秒）．
    static let baseInterval = 3.0
    /// 1本あたりに起こすフレームの上限．長い動画は間隔を広げてこの枚数に収める．
    static let maximumFramesPerVideo = 400
    /// 起こすフレームの長辺．画像分類には 300px 前後あれば足りる．
    static let frameMaximumSide = 360.0
    /// これ未満の確からしさのラベルは捨てる．
    static let minimumConfidence: Float = 0.1
    /// 1フレームに残すラベルの数．
    static let labelsPerFrame = 10

    /// 画像分類で付きうるラベルの一覧（検索文をラベルへ写すときの語彙）．
    static func vocabulary() -> [String] {
        (try? VNClassifyImageRequest().supportedIdentifiers()) ?? []
    }

    /// 尺に応じたフレームの時刻．先頭の黒フレームを避けるため，間隔の半分から始める．
    static func sampleTimes(duration: Double) -> [Double] {
        guard duration.isFinite, duration > 0 else { return [] }
        let interval = max(baseInterval, duration / Double(maximumFramesPerVideo))
        var times: [Double] = []
        var time = min(interval / 2, duration / 2)
        while time < duration, times.count < maximumFramesPerVideo {
            times.append(time)
            time += interval
        }
        return times
    }

    /// 動画1本のフレームにラベルを付ける．取り消されたら nil を返す（途中までの結果は残さない）．
    ///
    /// - Parameters:
    ///   - shouldPause: 1枚ごとに聞く．true のあいだは1秒ずつ待つ．
    ///   - onProgress: 0〜1 の進み具合．
    static func classifyFrames(
        url: URL,
        duration: Double,
        shouldPause: @Sendable () async -> Bool,
        onProgress: @Sendable (Double) async -> Void
    ) async -> Output? {
        let times = sampleTimes(duration: duration)
        guard !times.isEmpty else { return Output(frames: [], decodedFrameCount: 0) }

        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: frameMaximumSide, height: frameMaximumSide)
        // 間隔の半分までの誤差は許す（近くのキーフレームで済ませて復号を軽くする）．
        let tolerance = CMTime(seconds: max(0.5, (times.count > 1 ? times[1] - times[0] : baseInterval) / 2),
                               preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        var frames: [SceneFrameLabels] = []
        frames.reserveCapacity(times.count)
        var decoded = 0
        for (index, time) in times.enumerated() {
            while await shouldPause() {
                if Task.isCancelled { return nil }
                try? await Task.sleep(for: .seconds(1))
            }
            if Task.isCancelled { return nil }

            let requested = CMTime(seconds: time, preferredTimescale: 600)
            guard let result = try? await generator.image(at: requested) else { continue }
            decoded += 1
            let actual = result.actualTime.seconds.isFinite ? result.actualTime.seconds : time
            let labels = classify(result.image)
            if !labels.isEmpty {
                frames.append(SceneFrameLabels(timeSeconds: actual, labels: labels))
            }
            await onProgress(Double(index + 1) / Double(times.count))
        }
        return Output(frames: frames, decodedFrameCount: decoded)
    }

    /// 1枚の画像にラベルを付ける．
    static func classify(_ image: CGImage) -> [String: Float] {
        let request = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return [:]
        }
        let observations = (request.results ?? [])
            .filter { $0.confidence >= minimumConfidence }
            .sorted { $0.confidence > $1.confidence }
            .prefix(labelsPerFrame)
        return Dictionary(observations.map { ($0.identifier, $0.confidence) }, uniquingKeysWith: { current, _ in current })
    }
}
