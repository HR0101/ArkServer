// ArkServerTests/BeatSyncAndLiveGrooveTests.swift

import Foundation
import Testing
@testable import ArkServer

struct BeatSyncAndLiveGrooveTests {
    // MARK: - 手動切り替えの拍そろえ (#140)

    /// 0.5 秒ごとの拍，4 拍子（先頭が小節の1拍目）。
    private let grid = VariantBeatGrid(
        beatTimes: stride(from: 1.0, through: 6.0, by: 0.5).map { $0 },
        bpm: 120,
        confidence: 0.9,
        beatsPerBar: 4
    )

    @Test func boundaryTimeFindsNextBeatAndNextDownbeat() {
        let beats = grid.beatTimes
        #expect(BeatQuantizedVariantSwitcher.boundaryTime(
            after: 1.1, beatTimes: beats, beatsPerBar: 4, granularity: .nextBeat) == 1.5)
        // 小節頭は 1.0, 3.0, 5.0。
        #expect(BeatQuantizedVariantSwitcher.boundaryTime(
            after: 1.1, beatTimes: beats, beatsPerBar: 4, granularity: .nextDownbeat) == 3.0)
        // 境界の直前（取りこぼす近さ）は飛ばして，その次を選ぶ。
        #expect(BeatQuantizedVariantSwitcher.boundaryTime(
            after: 1.49, beatTimes: beats, beatsPerBar: 4, granularity: .nextBeat) == 2.0)
        // 最後の小節頭より後は，次の拍で妥協する。
        #expect(BeatQuantizedVariantSwitcher.boundaryTime(
            after: 5.2, beatTimes: beats, beatsPerBar: 4, granularity: .nextDownbeat) == 5.5)
        // 最後の拍より後は境界が無い。
        #expect(BeatQuantizedVariantSwitcher.boundaryTime(
            after: 6.5, beatTimes: beats, beatsPerBar: 4, granularity: .nextBeat) == nil)
    }

    @Test func requestSwitchWaitsForBoundaryAndCommitsThere() {
        var switcher = BeatQuantizedVariantSwitcher()
        let scheduled = switcher.requestSwitch(
            to: 2, activeIndex: 0, at: 1.1, beatGrid: grid, granularity: .nextDownbeat)
        #expect(scheduled == ScheduledVariantSwitch(targetVariantIndex: 2, scheduledAtSeconds: 3.0))

        #expect(switcher.advance(to: 2.9) == nil)
        #expect(switcher.pendingSwitch != nil)
        #expect(switcher.advance(to: 3.0) == 2)
        #expect(switcher.pendingSwitch == nil)
        // 確定したあとは何も返さない。
        #expect(switcher.advance(to: 3.5) == nil)
    }

    @Test func requestSwitchReplacesTargetAndCancelsWhenReselectingActive() {
        var switcher = BeatQuantizedVariantSwitcher()
        switcher.requestSwitch(to: 1, activeIndex: 0, at: 1.1, beatGrid: grid, granularity: .nextBeat)
        // 待っている間に別の差分を選んだら，同じ境界で行き先だけ変わる。
        let replaced = switcher.requestSwitch(
            to: 3, activeIndex: 0, at: 1.2, beatGrid: grid, granularity: .nextBeat)
        #expect(replaced == ScheduledVariantSwitch(targetVariantIndex: 3, scheduledAtSeconds: 1.5))
        // 表示中のものを選び直したら取り消し（呼び出し側はそのまま何も変えない）。
        #expect(switcher.requestSwitch(
            to: 0, activeIndex: 0, at: 1.3, beatGrid: grid, granularity: .nextBeat) == nil)
        #expect(switcher.pendingSwitch == nil)
    }

    @Test func requestSwitchWithoutBeatsDoesNotSchedule() {
        var switcher = BeatQuantizedVariantSwitcher()
        // 拍が分からないときは予約しない（呼び出し側がすぐ切り替える）。
        #expect(switcher.requestSwitch(
            to: 1, activeIndex: 0, at: 1.0, beatGrid: nil, granularity: .nextBeat) == nil)
        #expect(switcher.requestSwitch(
            to: 1, activeIndex: 0, at: 10.0, beatGrid: grid, granularity: .nextBeat) == nil)
        #expect(switcher.pendingSwitch == nil)
    }

    @Test func vocalLockKeepsReferenceAudioWhileItExists() {
        #expect(VariantVocalLock.audibleIndex(activeIndex: 2, lockedReferenceIndex: nil, variantCount: 3) == 2)
        #expect(VariantVocalLock.audibleIndex(activeIndex: 2, lockedReferenceIndex: 0, variantCount: 3) == 0)
        // 基準が範囲外（消えた）なら表示中の音に戻す。
        #expect(VariantVocalLock.audibleIndex(activeIndex: 1, lockedReferenceIndex: 5, variantCount: 3) == 1)
    }

    // MARK: - Live Groove Deck (#148)

    /// 120 BPM・4 拍子，拍は 0.5 秒から 0.5 秒ごと，小節の1拍目は 2 拍目（添字 1）から。
    /// 前半 16 秒は静かで，16 秒の構造の切れ目から盛り上がる。
    private func analysis(duration: Double = 40) -> MusicAnalysis {
        let beats = stride(from: 0.5, to: duration - 0.1, by: 0.5).map { $0 }
        let frames = Int(duration * 10)
        var analysis = MusicAnalysis(
            duration: duration, tempo: 120, beats: beats,
            energy: (0..<frames).map { Double($0) * 0.1 < 16 ? 0.2 : 0.9 },
            intensity: [MusicIntensity](repeating: .medium, count: frames),
            energyHop: 0.1
        )
        analysis.downbeatPhase = 1
        // 8 秒の切れ目は盛り上がらない（前後とも静か）ので Drop にしない。16.1 秒は近い小節頭へ寄せる。
        analysis.sectionBoundaries = [8.0, 16.1]
        return analysis
    }

    @Test func musicGridUsesDownbeatsAndRisingSectionsAsDrops() {
        let grid = GrooveDeckMusicGrid(analysis: analysis())
        // 添字 1, 5, 9, … の拍が小節頭 → 1.0, 3.0, 5.0, …
        #expect(Array(grid.barStarts.prefix(3)) == [1.0, 3.0, 5.0])
        #expect(grid.dropTimes == [17.0])
        #expect(grid.barIndex(containing: 3.4) == 1)
        #expect(grid.barIndex(containing: 0.6) == nil)
    }

    private func clips() -> [GrooveDeckClip] {
        [
            GrooveDeckClip(id: UUID(), title: "A.mp4", duration: 30),
            GrooveDeckClip(id: UUID(), title: "B.mp4", duration: 3),
            GrooveDeckClip(id: UUID(), title: "C.mp4", duration: 60),
        ]
    }

    @Test func nextSegmentSpansBarsAndNeverRepeatsClip() {
        var engine = LiveGrooveDeckEngine(clips: clips(), grid: GrooveDeckMusicGrid(analysis: analysis()), seed: 42)
        engine.barsPerSegment = 2

        // 弱起（最初の小節頭より前）は最初の小節頭まで。
        let pickup = engine.nextSegment(startingAt: 0)
        #expect(pickup?.musicStart == 0)
        #expect(pickup?.musicEnd == 1.0)

        var start = 1.0
        var previousClip = pickup?.clipIndex
        // 1〜33 秒の 8 区間（最後の 37 秒からは曲の終わりで短くなるので見ない）。
        for _ in 0..<8 {
            guard let segment = engine.nextSegment(startingAt: start) else {
                Issue.record("区間が作れなかった")
                return
            }
            // 2 小節 = 4 秒。
            #expect(abs(segment.length - 4.0) < 0.0001)
            #expect(segment.clipIndex != previousClip)
            let clip = engine.clips[segment.clipIndex]
            #expect(segment.sourceStart >= 0)
            // 素材が区間より長ければ，素材の終わりをはみ出さない。
            if clip.duration >= segment.length {
                #expect(segment.sourceStart + segment.length <= clip.duration + 0.0001)
            }
            previousClip = segment.clipIndex
            start = segment.musicEnd
        }

        engine.isHighEnergyShuffle = true
        let quick = engine.nextSegment(startingAt: 21.0)
        #expect(quick.map { abs($0.length - 2.0) < 0.0001 } == true)
        // 曲の終わりでは区間を作らない。
        #expect(engine.nextSegment(startingAt: 39.99) == nil)
    }

    @Test func fourBarLoopStartsAtCurrentBarAndClampsSegments() {
        var engine = LiveGrooveDeckEngine(clips: clips(), grid: GrooveDeckMusicGrid(analysis: analysis()), seed: 7)
        engine.barsPerSegment = 4
        // 6.2 秒は 5.0 秒からの小節の中 → 5.0〜13.0。
        #expect(engine.toggleFourBarLoop(at: 6.2) == 5.0...13.0)
        // ループの後半から始まる区間は，ループの終わりで打ち切る。
        #expect(engine.nextSegment(startingAt: 9.0)?.musicEnd == 13.0)
        #expect(engine.toggleFourBarLoop(at: 7.0) == nil)
        #expect(engine.nextSegment(startingAt: 9.0)?.musicEnd == 17.0)
    }

    @Test func dropTimeWrapsToFirstDrop() {
        let engine = LiveGrooveDeckEngine(clips: clips(), grid: GrooveDeckMusicGrid(analysis: analysis()), seed: 1)
        #expect(engine.dropTime(after: 2.0) == 17.0)
        #expect(engine.dropTime(after: 30.0) == 17.0)
    }

    @Test func recordedSegmentsExportAsCMX3600() {
        var engine = LiveGrooveDeckEngine(clips: clips(), grid: GrooveDeckMusicGrid(analysis: analysis()), seed: 3)
        guard let first = engine.nextSegment(startingAt: 1.0),
              let second = engine.nextSegment(startingAt: first.musicEnd) else {
            Issue.record("区間が作れなかった")
            return
        }
        engine.recordPlayed(first, playedSeconds: first.length)
        // 途中で打ち切った区間は，映した長さだけ残す。
        engine.recordPlayed(second, playedSeconds: 1.0)
        // 1 フレームに満たない切れ端は残さない。
        engine.recordPlayed(second, playedSeconds: 0.01)

        #expect(engine.recordedEvents.count == 2)
        #expect(engine.recordedEvents[1].timelineStartSeconds == first.length)
        #expect(abs(engine.recordedEvents[1].sourceOutSeconds - engine.recordedEvents[1].sourceInSeconds - 1.0) < 0.0001)

        let edl = engine.exportCMX3600EDL(title: "SET")
        #expect(edl.hasPrefix("TITLE: SET\nFCM: NON-DROP FRAME\n"))
        #expect(edl.contains("001  AX       V     C"))
        #expect(edl.contains("002  AX       V     C"))
        // 2 本目の記録側の入り点は 4 秒（= 00:00:04:00）。
        #expect(edl.contains("00:00:04:00 00:00:05:00"))
        #expect(edl.contains("* FROM CLIP NAME: \(engine.clips[second.clipIndex].title)"))
    }
}
