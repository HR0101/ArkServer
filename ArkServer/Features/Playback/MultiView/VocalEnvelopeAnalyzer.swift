// ArkServer/Features/Playback/MultiView/VocalEnvelopeAnalyzer.swift

import AVFoundation
import Foundation
import VoiceSeparation
import VoiceSeparationSoundAnalysis

/// 1 本の動画の「人の声の大きさ」を 10Hz で並べたもの（#151）。値は dB（`-80...0`）。
///
/// 解析は先頭から少しずつ進むので，まだ解析していない時刻は nil を返す。
nonisolated struct VocalEnvelope: Equatable, Sendable {
    static let framesPerSecond: Double = 10
    static let floorDecibels: Float = -80

    private(set) var decibels: [Float] = []

    /// 解析が済んだ長さ（秒）。
    var analyzedDuration: Double { Double(decibels.count) / Self.framesPerSecond }

    /// 動画の `time` 秒の声の大きさ。まだ解析していなければ nil。
    func decibels(at time: Double) -> Float? {
        guard time.isFinite, time >= 0 else { return nil }
        let index = Int(time * Self.framesPerSecond)
        return decibels.indices.contains(index) ? decibels[index] : nil
    }

    /// 動画の `start`〜`end` 秒のうち，いちばん大きな声。範囲のどこもまだ解析していなければ nil。
    func peakDecibels(from start: Double, to end: Double) -> Float? {
        guard start.isFinite, end.isFinite, !decibels.isEmpty else { return nil }
        let first = max(0, Int(start * Self.framesPerSecond))
        let last = min(decibels.count - 1, max(first, Int((end * Self.framesPerSecond).rounded(.up)) - 1))
        guard first <= last else { return nil }
        return decibels[first...last].max()
    }

    /// `startFrame` 番目から `values` を書き込む（解析の 1 区切りぶん）。間が空けば無音で埋める。
    mutating func write(_ values: [Float], startingAt startFrame: Int) {
        guard startFrame >= 0, !values.isEmpty else { return }
        let end = startFrame + values.count
        if decibels.count < end {
            decibels.append(contentsOf: repeatElement(Self.floorDecibels, count: end - decibels.count))
        }
        decibels.replaceSubrange(startFrame..<end, with: values)
    }
}

/// 動画の音から，BGM や効果音ではなく人の声の大きさだけを 10Hz で取り出す（#151）。
///
/// 音量（RMS）を，`VoiceSeparationKit` の `SpeechActivityDetector`（Apple の音分類）が出す
/// 「人の声である確からしさ」で割り引く。音楽が鳴っているだけの区間は確からしさが低いので小さな値になり，
/// オートディレクターが BGM の大きい動画へ切り替わってしまうのを防ぐ。
nonisolated enum VocalEnvelopeAnalyzer {
    /// 解析に使う標本化周波数。声の判定と音量にはこれで足りる。
    static let sampleRate = 16_000.0
    /// 一度に読む長さ（秒）。読み終えるたびに結果を返すので，長い動画でもレーンが先頭から埋まっていく。
    static let chunkSeconds = 60.0
    /// 声の確からしさの下限（これより低いと，割り引きが -60dB で止まる）。
    static let minimumVoiceProbability: Float = 0.001

    /// サンプル列を 10Hz の声の大きさ（dB）にする。`voiceProbability` は `samples` の先頭を 0 秒とした時刻の
    /// 「人の声である確からしさ」（`0...1`）。無い（声の判定ができなかった）ときや nil を返す時刻は，音量をそのまま使う。
    static func envelope(
        samples: [Float],
        sampleRate: Double,
        voiceProbability: ((Double) -> Float?)?
    ) -> [Float] {
        guard sampleRate > 0, !samples.isEmpty else { return [] }
        let hop = max(1, Int((sampleRate / VocalEnvelope.framesPerSecond).rounded()))
        var result: [Float] = []
        result.reserveCapacity(samples.count / hop + 1)
        var start = 0
        while start < samples.count {
            let end = min(start + hop, samples.count)
            var sum: Float = 0
            for index in start..<end {
                sum += samples[index] * samples[index]
            }
            let rms = (sum / Float(end - start)).squareRoot()
            var level = 20 * log10(max(rms, 1e-5))
            let centerTime = (Double(start) + Double(end - start) / 2) / sampleRate
            if let probability = voiceProbability?(centerTime) {
                level += 20 * log10(max(probability, minimumVoiceProbability))
            }
            result.append(min(max(level, VocalEnvelope.floorDecibels), 0))
            start = end
        }
        return result
    }

    /// `url` の動画を先頭から `chunkSeconds` ずつ解析し，区切りごとに `onChunk`（書き込む先頭のフレーム番号と値）を呼ぶ。
    /// 音声トラックが無い・読めないときは何も呼ばずに終わる。
    static func analyze(
        url: URL,
        onChunk: @Sendable (_ startFrame: Int, _ decibels: [Float]) async -> Void
    ) async {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration).seconds,
              duration.isFinite, duration > 0 else { return }

        var start = 0.0
        while start < duration, !Task.isCancelled {
            let length = min(chunkSeconds, duration - start)
            let range = CMTimeRange(
                start: CMTime(seconds: start, preferredTimescale: 600),
                duration: CMTime(seconds: length, preferredTimescale: 600)
            )
            guard let pcm = await AudioPCMExtractor.loadMonoPCM(from: url, timeRange: range, sampleRate: sampleRate) else {
                return
            }
            let signal = AudioSignal(sampleRate: pcm.sampleRate, channels: [pcm.samples])
            let activity = (try? SpeechActivityDetector().detect(signal)).flatMap { $0.values.isEmpty ? nil : $0 }
            var voiceProbability: ((Double) -> Float?)?
            if let activity {
                voiceProbability = { time in activity.value(at: time) }
            }
            let values = envelope(samples: pcm.samples, sampleRate: pcm.sampleRate, voiceProbability: voiceProbability)
            guard !Task.isCancelled else { return }
            await onChunk(Int((start * VocalEnvelope.framesPerSecond).rounded()), values)
            start += chunkSeconds
        }
    }
}
