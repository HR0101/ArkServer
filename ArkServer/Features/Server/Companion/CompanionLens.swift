// ArkServer/Features/Server/Companion/CompanionLens.swift

import Foundation
import MediaServerKit

/// 手元の端末に出す字幕 1 行（対訳があれば 2 言語）(#147)。
/// `loopStart` / `loopEnd` は，タップしたときに Mac 側で A-B ループする区間（前後に少し余白を足したもの）。
nonisolated struct CompanionLensCue: Codable, Equatable, Sendable {
    let index: Int
    let start: Double
    let end: Double
    let primary: String
    /// 同じ時間に出ている，もう一方の言語の字幕。無ければキーごと省く。
    let secondary: String?
    let loopStart: Double
    let loopEnd: Double
}

/// `GET /remote/companion/subtitles` の応答 (#147)。
nonisolated struct CompanionLensSubtitles: Codable, Equatable, Sendable {
    /// Mac で再生中の動画。再生していなければキーごと省く。
    let videoID: String?
    /// 字幕ファイルの名前（主・対訳）。無ければ省く。
    let primaryName: String?
    let secondaryName: String?
    let cues: [CompanionLensCue]

    static let empty = CompanionLensSubtitles(videoID: nil, primaryName: nil, secondaryName: nil, cues: [])
}

/// Companion Lens（手元に対訳の字幕を出し，タップで Mac 側をその区間で A-B ループする）の純粋な計算 (#147)。
nonisolated enum CompanionLens {
    /// セリフをタップしたときに，区間の前後へ足す余白（秒）。
    static let loopPaddingSeconds = 0.25
    /// A-B ループの最短の長さ（秒）。短すぎると，シークしたとたんに折り返してしまう。
    static let minimumLoopSeconds = 0.5

    /// 字幕 1 つ分の区間を，A-B ループの区間にする（前後に余白を足し，動画の長さに収める）。
    /// - Parameter duration: 動画の長さ。分からなければ 0 以下を渡す（上限で切らない）。
    static func loopRange(
        start: Double,
        end: Double,
        duration: Double,
        padding: Double = loopPaddingSeconds
    ) -> ClosedRange<Double> {
        var lower = max(0, start - padding)
        var upper = max(lower + minimumLoopSeconds, end + padding)
        if duration > 0 {
            upper = min(upper, duration)
            lower = min(lower, max(0, upper - minimumLoopSeconds))
        }
        return lower...max(lower, upper)
    }

    /// 主の字幕それぞれに，時間が重なる対訳の字幕を添える。
    /// どちらも開始の昇順を前提にする（`SubtitleParser.parse` は開始の昇順で返す）。
    static func bilingualCues(
        primary: [SubtitleCue],
        secondary: [SubtitleCue],
        duration: Double
    ) -> [CompanionLensCue] {
        var result: [CompanionLensCue] = []
        result.reserveCapacity(primary.count)
        // 主の字幕は開始が遅くなる一方なので，すでに終わった対訳はもう重ならない。先頭から捨てていく。
        // 終わっていない対訳に当たったら，そこで止める（その先の対訳は，あとの主の字幕と重なりうる）。
        var lowerIndex = 0
        for (index, cue) in primary.enumerated() {
            while lowerIndex < secondary.count, secondary[lowerIndex].end <= cue.start {
                lowerIndex += 1
            }
            var overlapping: [String] = []
            var cursor = lowerIndex
            while cursor < secondary.count, secondary[cursor].start < cue.end {
                if secondary[cursor].end > cue.start { overlapping.append(secondary[cursor].text) }
                cursor += 1
            }
            let range = loopRange(start: cue.start, end: cue.end, duration: duration)
            result.append(CompanionLensCue(
                index: index,
                start: cue.start,
                end: cue.end,
                primary: cue.text,
                secondary: overlapping.isEmpty ? nil : overlapping.joined(separator: "\n"),
                loopStart: range.lowerBound,
                loopEnd: range.upperBound
            ))
        }
        return result
    }

    /// 字幕ファイル名の言語の部分（`動画.ja.srt` の `ja`）。言語の無い名前（`動画.srt`）は空文字。
    static func languageTag(ofSubtitleFileName name: String) -> String {
        let stem = (name as NSString).deletingPathExtension
        let tag = (stem as NSString).pathExtension.lowercased()
        // `SubtitleLocator` と同じく，英字とハイフン・下線だけの 20 文字までを言語として扱う。
        guard !tag.isEmpty, tag.count <= 20,
              tag.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "-" || $0 == "_") }) else { return "" }
        return tag
    }

    /// 対訳に使う字幕ファイル。表示中のものと言語が違う，最初の候補（候補は `SubtitleLocator` の優先順）。
    static func secondaryFile(among files: [URL], selected: URL) -> URL? {
        let selectedLanguage = languageTag(ofSubtitleFileName: selected.lastPathComponent)
        return files.first { file in
            file != selected && languageTag(ofSubtitleFileName: file.lastPathComponent) != selectedLanguage
        }
    }
}
