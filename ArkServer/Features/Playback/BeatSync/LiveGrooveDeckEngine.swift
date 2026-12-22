// ArkServer/Features/Playback/BeatSync/LiveGrooveDeckEngine.swift

import Foundation

/// Live Groove Deck でつなぐ素材動画 (#148)。
nonisolated struct GrooveDeckClip: Equatable, Identifiable, Sendable {
    let id: UUID
    let title: String
    /// 素材動画の長さ（秒）。
    let duration: Double
}

/// 曲の小節の区切りと「ドロップ」候補。`MusicAnalysis` から作る (#148)。
nonisolated struct GrooveDeckMusicGrid: Equatable, Sendable {
    /// 曲の長さ（秒）。
    let duration: Double
    /// 小節頭の時刻（秒，昇順）。
    let barStarts: [Double]
    /// 曲の構造が変わり，そこから盛り上がる小節頭（秒，昇順）。「Drop へ」の行き先。
    let dropTimes: [Double]

    init(duration: Double, barStarts: [Double], dropTimes: [Double]) {
        self.duration = max(0, duration)
        self.barStarts = barStarts.filter { $0.isFinite && $0 >= 0 && $0 < duration }.sorted()
        self.dropTimes = dropTimes.filter { $0.isFinite && $0 >= 0 && $0 < duration }.sorted()
    }

    /// 曲の解析結果から作る。小節頭が分からない曲は，拍の先頭から `beatsPerBar` 拍ごとを小節頭とみなす。
    init(analysis: MusicAnalysis) {
        let beatsPerBar = max(1, analysis.beatsPerBar)
        let bars = analysis.beats.enumerated().compactMap { index, time -> Double? in
            let isDownbeat = analysis.isDownbeat(beatIndex: index) ?? (index % beatsPerBar == 0)
            return isDownbeat ? time : nil
        }
        let drops = Self.dropCandidates(analysis: analysis, barStarts: bars)
        self.init(duration: analysis.duration, barStarts: bars, dropTimes: drops)
    }

    /// 構造の切れ目のうち，切れ目の後の盛り上がりが前より大きいものを，近い小節頭へ寄せて返す。
    /// 切れ目が見つからない曲は，最も盛り上がっている位置の小節頭を 1 つだけ返す。
    private static func dropCandidates(analysis: MusicAnalysis, barStarts: [Double]) -> [Double] {
        guard !barStarts.isEmpty else { return [] }
        let window = 8.0
        let rising = analysis.sectionBoundaries.filter { boundary in
            meanEnergy(analysis, from: boundary, to: boundary + window)
                > meanEnergy(analysis, from: boundary - window, to: boundary)
        }
        let snapped = rising.compactMap { boundary in
            barStarts.min { abs($0 - boundary) < abs($1 - boundary) }
        }
        if !snapped.isEmpty { return Array(Set(snapped)).sorted() }

        guard analysis.energyHop > 0,
              let peak = analysis.energy.indices.max(by: { analysis.energy[$0] < analysis.energy[$1] }) else {
            return []
        }
        let peakTime = Double(peak) * analysis.energyHop
        // 盛り上がりの頂点そのものより，その手前の小節頭から入るほうがドロップらしく聞こえる。
        return [barStarts.last { $0 <= peakTime } ?? barStarts[0]]
    }

    private static func meanEnergy(_ analysis: MusicAnalysis, from start: Double, to end: Double) -> Double {
        guard analysis.energyHop > 0, !analysis.energy.isEmpty else { return 0 }
        let lower = max(0, Int(start / analysis.energyHop))
        let upper = min(analysis.energy.count, Int(end / analysis.energyHop))
        guard upper > lower else { return 0 }
        let slice = analysis.energy[lower..<upper]
        return slice.reduce(0, +) / Double(slice.count)
    }

    /// `time` を含む小節の頭の添字。最初の小節頭より前なら nil。
    func barIndex(containing time: Double) -> Int? {
        barStarts.lastIndex { $0 <= time + 0.001 }
    }
}

/// 曲のどこからどこまで，どの素材のどこを映すか。
nonisolated struct GrooveDeckSegment: Equatable, Sendable {
    let clipIndex: Int
    /// 素材動画の再生開始位置（秒）。
    let sourceStart: Double
    /// 曲の上での開始・終了時刻（秒）。開始は小節頭（曲の頭より前の弱起だけは曲の頭）。
    let musicStart: Double
    let musicEnd: Double

    var length: Double { musicEnd - musicStart }
}

/// 実際に映した区間の記録（EDL の元）。
nonisolated struct GrooveTransitionEvent: Equatable, Sendable {
    let eventNumber: Int
    let clipID: UUID
    let clipTitle: String
    let sourceInSeconds: Double
    let sourceOutSeconds: Double
    let timelineStartSeconds: Double
}

/// 書き出しを待たずに，曲の小節に合わせて素材動画をつないでいく段取り役 (#148)。
///
/// 再生そのもの（曲を親時計にした A/B デッキの切り替え）は `LiveGrooveDeckViewModel` が受け持ち，
/// ここは「次の区間をどの素材のどこにするか」「4 小節ループの範囲」「Drop の行き先」と，
/// 実際に映した区間の記録だけを持つ。乱数は種で決まるので，同じ種なら同じつなぎ方になる。
nonisolated struct LiveGrooveDeckEngine: Sendable {
    static let supportedBarsPerSegment = [1, 2, 4]

    let clips: [GrooveDeckClip]
    let grid: GrooveDeckMusicGrid
    /// 1 区間を何小節にするか。
    var barsPerSegment: Int = 2 {
        didSet { barsPerSegment = max(1, barsPerSegment) }
    }
    /// 高エネルギーシャッフル。入れると 1 小節ごとに素材を入れ替え，同じ素材が続かないようにする。
    var isHighEnergyShuffle = false
    private(set) var activeFourBarLoopRange: ClosedRange<Double>?
    private(set) var recordedEvents: [GrooveTransitionEvent] = []
    private(set) var cumulativeTimelineSeconds: Double = 0
    private var lastClipIndex: Int?
    private var generator: SeededGenerator

    init(clips: [GrooveDeckClip], grid: GrooveDeckMusicGrid, seed: UInt64 = UInt64.random(in: 0...UInt64.max)) {
        self.clips = clips.filter { $0.duration > 0 }
        self.grid = grid
        self.generator = SeededGenerator(seed: seed)
    }

    /// 実際に使う 1 区間の小節数。
    var effectiveBarsPerSegment: Int {
        isHighEnergyShuffle ? 1 : barsPerSegment
    }

    /// `musicTime` から始まる次の区間を決める。`musicTime` は小節頭（または Drop・ループの頭）を想定し，
    /// 区間の終わりは `effectiveBarsPerSegment` 小節先の小節頭（ループ中はループの終わりで打ち切る）。
    mutating func nextSegment(startingAt musicTime: Double) -> GrooveDeckSegment? {
        guard !clips.isEmpty, musicTime < grid.duration - 0.05 else { return nil }
        let start = max(0, musicTime)
        var end: Double
        if let barIndex = grid.barIndex(containing: start) {
            let endIndex = barIndex + effectiveBarsPerSegment
            end = endIndex < grid.barStarts.count ? grid.barStarts[endIndex] : grid.duration
        } else {
            // 最初の小節頭より前（弱起）は，最初の小節頭までを 1 区間にする。
            end = grid.barStarts.first ?? grid.duration
        }
        if let loop = activeFourBarLoopRange, start < loop.upperBound {
            end = min(end, loop.upperBound)
        }
        // 小節頭が拾えない曲では，ここで最低限の長さを確保する。
        if end - start < 0.25 { end = min(grid.duration, start + 2) }

        let clipIndex = pickClipIndex()
        let clip = clips[clipIndex]
        let length = end - start
        let latestStart = max(0, clip.duration - length)
        let sourceStart = latestStart > 0 ? Double.random(in: 0...latestStart, using: &generator) : 0
        lastClipIndex = clipIndex
        return GrooveDeckSegment(clipIndex: clipIndex, sourceStart: sourceStart, musicStart: start, musicEnd: end)
    }

    private mutating func pickClipIndex() -> Int {
        guard clips.count > 1 else { return 0 }
        let candidates = clips.indices.filter { $0 != lastClipIndex }
        return candidates.randomElement(using: &generator) ?? 0
    }

    /// `musicTime` より後の最初の Drop。先に無ければ最初の Drop へ戻る。Drop が無い曲は nil。
    func dropTime(after musicTime: Double) -> Double? {
        grid.dropTimes.first { $0 > musicTime + 0.5 } ?? grid.dropTimes.first
    }

    /// 4 小節ループを入れ切りする。入れるときは `currentSeconds` を含む小節の頭から 4 小節。
    @discardableResult
    mutating func toggleFourBarLoop(at currentSeconds: Double) -> ClosedRange<Double>? {
        if activeFourBarLoopRange != nil {
            activeFourBarLoopRange = nil
            return nil
        }
        guard let barIndex = grid.barIndex(containing: currentSeconds) else { return nil }
        let start = grid.barStarts[barIndex]
        let endIndex = barIndex + 4
        let end = endIndex < grid.barStarts.count ? grid.barStarts[endIndex] : grid.duration
        guard end - start > 0.5 else { return nil }
        activeFourBarLoopRange = start...end
        return activeFourBarLoopRange
    }

    mutating func clearLoop() {
        activeFourBarLoopRange = nil
    }

    /// 実際に映した長さを記録する。Drop へ飛んだときなど，区間の途中で打ち切った分もそのまま残す。
    mutating func recordPlayed(_ segment: GrooveDeckSegment, playedSeconds: Double) {
        guard clips.indices.contains(segment.clipIndex) else { return }
        let duration = min(max(0, playedSeconds), segment.length)
        // 1 フレームに満たない切れ端は EDL に載せても意味がない。
        guard duration >= 1.0 / 30.0 else { return }
        let clip = clips[segment.clipIndex]
        recordedEvents.append(
            GrooveTransitionEvent(
                eventNumber: recordedEvents.count + 1,
                clipID: clip.id,
                clipTitle: clip.title,
                sourceInSeconds: segment.sourceStart,
                sourceOutSeconds: segment.sourceStart + duration,
                timelineStartSeconds: cumulativeTimelineSeconds
            )
        )
        cumulativeTimelineSeconds += duration
    }

    /// 映した区間の記録を CMX 3600 形式の EDL テキストにする。
    func exportCMX3600EDL(title: String = "LIVE_GROOVE_SET", fps: Double = 30.0) -> String {
        var lines: [String] = [
            "TITLE: \(title)",
            "FCM: NON-DROP FRAME",
            ""
        ]
        let safeFPS = max(fps, 1.0)
        for event in recordedEvents {
            let num = String(format: "%03d", event.eventNumber)
            let srcIn = formatTimecode(event.sourceInSeconds, fps: safeFPS)
            let srcOut = formatTimecode(event.sourceOutSeconds, fps: safeFPS)
            let recIn = formatTimecode(event.timelineStartSeconds, fps: safeFPS)
            let recOut = formatTimecode(
                event.timelineStartSeconds + (event.sourceOutSeconds - event.sourceInSeconds),
                fps: safeFPS
            )
            lines.append("\(num)  AX       V     C        \(srcIn) \(srcOut) \(recIn) \(recOut)")
            lines.append("* FROM CLIP NAME: \(event.clipTitle)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func formatTimecode(_ seconds: Double, fps: Double) -> String {
        let totalFrames = max(0, Int((seconds * fps).rounded()))
        let intFPS = max(1, Int(fps.rounded()))
        let ff = totalFrames % intFPS
        let totalSec = totalFrames / intFPS
        let ss = totalSec % 60
        let mm = (totalSec / 60) % 60
        let hh = totalSec / 3600
        return String(format: "%02d:%02d:%02d:%02d", hh, mm, ss, ff)
    }
}
