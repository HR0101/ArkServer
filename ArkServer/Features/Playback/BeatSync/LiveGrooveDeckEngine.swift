// ArkServer/Features/Playback/BeatSync/LiveGrooveDeckEngine.swift

import Foundation

/// Live Groove Deck のリアルタイムパフォーマンスキュー内のクリップ定義 (#148)。
nonisolated struct GrooveDeckClip: Equatable, Identifiable, Sendable {
    let id: UUID
    let title: String
    let dropTimestampSeconds: Double
    let beatDurationSeconds: Double
}

/// ライブ再生中の遷移履歴イベント（EDL 書き出し元データ）。
nonisolated struct GrooveTransitionEvent: Equatable, Sendable {
    let eventNumber: Int
    let clipID: UUID
    let clipTitle: String
    let sourceInSeconds: Double
    let sourceOutSeconds: Double
    let timelineStartSeconds: Double
}

/// 書き出し待ちゼロのリアルタイムビート同期 VJ リミックス＆EDL 連携エンジン (#148)。
nonisolated struct LiveGrooveDeckEngine: Equatable, Sendable {
    let clips: [GrooveDeckClip]
    private(set) var currentClipIndex: Int = 0
    private(set) var activeFourBarLoopRange: ClosedRange<Double>?
    private(set) var recordedEvents: [GrooveTransitionEvent] = []
    private(set) var cumulativeTimelineSeconds: Double = 0

    init(clips: [GrooveDeckClip]) {
        self.clips = clips
    }

    var currentClip: GrooveDeckClip? {
        guard clips.indices.contains(currentClipIndex) else { return nil }
        return clips[currentClipIndex]
    }

    /// 次拍境界で即時 Drop 位置へジャンプしてパフォーマンスログへ記録する。
    @discardableResult
    mutating func jumpToDrop(ofClipAt index: Int, segmentDurationSeconds: Double = 8.0) -> Double? {
        guard clips.indices.contains(index) else { return nil }
        currentClipIndex = index
        let clip = clips[index]
        let duration = max(1.0, segmentDurationSeconds)
        let event = GrooveTransitionEvent(
            eventNumber: recordedEvents.count + 1,
            clipID: clip.id,
            clipTitle: clip.title,
            sourceInSeconds: clip.dropTimestampSeconds,
            sourceOutSeconds: clip.dropTimestampSeconds + duration,
            timelineStartSeconds: cumulativeTimelineSeconds
        )
        recordedEvents.append(event)
        cumulativeTimelineSeconds += duration
        return clip.dropTimestampSeconds
    }

    /// 現在位置を基準に 4 小節ループ（16 拍）をトグルする。
    mutating func toggleFourBarLoop(at currentSeconds: Double) -> ClosedRange<Double>? {
        if activeFourBarLoopRange != nil {
            activeFourBarLoopRange = nil
            return nil
        }
        let beat = max(currentClip?.beatDurationSeconds ?? 0.5, 0.2)
        let length = beat * 16.0
        let start = max(0, currentSeconds)
        let range = start...(start + length)
        activeFourBarLoopRange = range
        return range
    }

    /// ライブ VJ 遷移履歴を CMX 3600 形式 EDL テキストへ書き出す。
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
        return lines.joined(separator: "\n")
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
