// ArkServer/Features/MusicVideo/ViewModels/LiveGrooveDeckViewModel.swift

import AVFoundation
import Foundation
import Observation

// MARK: - Live Groove Deck (#148)
//
// 「映像を作る」は素材の動きを解析してから合成するので，初回はしばらく待たされる。
// こちらは解析を待たず，選んだ曲と素材だけでその場で再生を始める。
//
// 曲の `AVPlayer` を親時計にし，素材用の `AVPlayer` を 2 台（A/B デッキ）用意する。
// 表に出ているデッキが区間を映している間に，裏のデッキへ次の区間の素材を読み込んで頭出ししておき，
// 曲が次の小節頭へ来た瞬間に表裏を入れ替える。素材の音は鳴らさない（聞こえるのは曲だけ）。
// 表のデッキが曲から遅れたり進んだりしたら，小節ごとに位置を直す。
@MainActor
@Observable
final class LiveGrooveDeckViewModel: Identifiable {
    struct Source: Sendable {
        let id: UUID
        let title: String
        let url: URL
        let duration: Double
    }

    let id = UUID()
    let musicTitle: String
    let bpm: Double
    let musicDuration: Double
    let sourceCount: Int

    let musicPlayer: AVPlayer
    let deckPlayers: [AVPlayer]

    /// いま表に出ているデッキ（0 か 1）。
    private(set) var visibleDeck = 0
    private(set) var isPlaying = false
    private(set) var hasReachedEnd = false
    private(set) var musicTime: Double = 0
    private(set) var currentClipTitle = ""
    private(set) var loopRange: ClosedRange<Double>?
    private(set) var recordedEventCount = 0
    /// Drop が見つからない曲では「Drop へ」を押せない。
    let hasDrop: Bool

    var barsPerSegment: Int {
        didSet {
            engine.barsPerSegment = barsPerSegment
            replanUpcomingSegment()
        }
    }

    var isHighEnergyShuffle = false {
        didSet {
            engine.isHighEnergyShuffle = isHighEnergyShuffle
            replanUpcomingSegment()
        }
    }

    @ObservationIgnored private var engine: LiveGrooveDeckEngine
    private let sources: [Source]
    @ObservationIgnored private var currentSegment: GrooveDeckSegment?
    @ObservationIgnored private var upcomingSegment: GrooveDeckSegment?
    /// 非同期の頭出しが古い指示のまま終わったときに捨てるための番号。
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var clockTask: Task<Void, Never>?
    @ObservationIgnored private var lastDriftCheckBar: Int?
    @ObservationIgnored private var isSeekingMusic = false
    @ObservationIgnored private var musicSeekToken = 0

    /// 曲の位置を見る間隔。小節頭での入れ替えの遅れをこの程度に抑える。
    private static let clockSeconds: Double = 0.01
    /// 表のデッキと曲のずれがこれを超えたら位置を直す。
    private static let driftToleranceSeconds: Double = 0.08

    init(musicURL: URL, musicTitle: String, analysis: MusicAnalysis, sources: [Source], seed: UInt64 = UInt64.random(in: 0...UInt64.max)) {
        self.musicTitle = musicTitle
        self.bpm = analysis.tempo
        self.musicDuration = analysis.duration
        self.sources = sources
        self.sourceCount = sources.count
        let grid = GrooveDeckMusicGrid(analysis: analysis)
        self.hasDrop = !grid.dropTimes.isEmpty
        var engine = LiveGrooveDeckEngine(
            clips: sources.map { GrooveDeckClip(id: $0.id, title: $0.title, duration: $0.duration) },
            grid: grid,
            seed: seed
        )
        let bars = 2
        engine.barsPerSegment = bars
        self.engine = engine
        self.barsPerSegment = bars
        self.musicPlayer = AVPlayer(url: musicURL)
        self.deckPlayers = [AVPlayer(), AVPlayer()]
        for deck in deckPlayers {
            deck.isMuted = true
            // ローカルのファイルなので，貯めるのを待たずにすぐ動かす（入れ替えの遅れを減らす）。
            deck.automaticallyWaitsToMinimizeStalling = false
        }
        musicPlayer.automaticallyWaitsToMinimizeStalling = false
    }

    // MARK: - 再生

    /// 画面が出たときに呼ぶ。曲の頭から始める。
    func start() {
        guard clockTask == nil else { return }
        startSegment(at: 0, musicSeekTo: nil)
        musicPlayer.play()
        isPlaying = true
        startClock()
    }

    func togglePlayPause() {
        if isPlaying {
            musicPlayer.pause()
            deckPlayers[visibleDeck].pause()
            isPlaying = false
            return
        }
        if hasReachedEnd {
            hasReachedEnd = false
            engine.clearLoop()
            loopRange = nil
            startSegment(at: 0, musicSeekTo: 0)
        } else {
            deckPlayers[visibleDeck].play()
        }
        musicPlayer.play()
        isPlaying = true
        startClock()
    }

    /// 曲を次の Drop へ飛ばし，そこから新しい区間で映し直す。ループ中なら解く。
    func jumpToDrop() {
        guard let drop = engine.dropTime(after: currentMusicTime()) else { return }
        engine.clearLoop()
        loopRange = nil
        recordCurrentSegment(upTo: currentMusicTime())
        startSegment(at: drop, musicSeekTo: drop)
    }

    /// 4 小節ループを入れ切りする。ループ中は曲がループの終わりへ来るたびに頭へ戻し，映像は次の素材でつなぐ。
    func toggleFourBarLoop() {
        loopRange = engine.toggleFourBarLoop(at: currentMusicTime())
        replanUpcomingSegment()
    }

    /// 映した区間を CMX 3600 形式の EDL にする。
    func exportEDL() -> String {
        // まだ映している途中の区間も，いま見えているところまでは残す。
        var snapshot = engine
        if let currentSegment {
            snapshot.recordPlayed(currentSegment, playedSeconds: currentMusicTime() - currentSegment.musicStart)
        }
        let title = musicTitle.isEmpty ? "LIVE_GROOVE_SET" : musicTitle
        return snapshot.exportCMX3600EDL(title: title)
    }

    var suggestedEDLFileName: String {
        "\(musicTitle.isEmpty ? "LiveGrooveDeck" : musicTitle)_live.edl"
    }

    func cleanup() {
        clockTask?.cancel()
        clockTask = nil
        generation += 1
        musicPlayer.pause()
        musicPlayer.replaceCurrentItem(with: nil)
        for deck in deckPlayers {
            deck.pause()
            deck.replaceCurrentItem(with: nil)
        }
    }

    // MARK: - デッキの入れ替え

    /// 曲の終わり。解析した長さと実際のファイルの長さが少し違うことがあるので，短いほうを使う。
    private var endTime: Double {
        let itemDuration = musicPlayer.currentItem?.duration.seconds ?? .infinity
        return min(musicDuration, itemDuration.isFinite ? itemDuration : .infinity)
    }

    /// 曲を飛ばす。飛び終わるまでは古い位置が読めてしまうので，その間は時計を止めておく
    /// （ループの終わりを二重に拾わないため）。
    private func seekMusic(to seconds: Double) {
        musicSeekToken += 1
        let token = musicSeekToken
        isSeekingMusic = true
        let target = CMTime(seconds: seconds, preferredTimescale: 600)
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.musicPlayer.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            if self.musicSeekToken == token { self.isSeekingMusic = false }
        }
    }

    private func currentMusicTime() -> Double {
        let seconds = musicPlayer.currentTime().seconds
        return seconds.isFinite ? seconds : 0
    }

    /// `musicStart` から新しい区間を裏のデッキで頭出しし，用意ができたら表へ出す。
    /// `musicSeekTo` を渡すと曲もその位置へ飛ばす（Drop・ループの頭・最初からやり直し）。
    private func startSegment(at musicStart: Double, musicSeekTo: Double?) {
        generation += 1
        let token = generation
        upcomingSegment = nil
        guard let segment = engine.nextSegment(startingAt: musicStart) else {
            currentSegment = nil
            return
        }
        if let musicSeekTo { seekMusic(to: musicSeekTo) }
        let deckIndex = 1 - visibleDeck
        load(segment, on: deckIndex) { [weak self] in
            guard let self, self.generation == token else { return }
            self.show(segment, deckIndex: deckIndex)
            self.prepareUpcomingSegment()
        }
    }

    /// 区間を表に出す。予定した位置で頭出しされているはずだが，読み込みが遅れた分は曲に合わせて取り戻す。
    private func show(_ segment: GrooveDeckSegment, deckIndex: Int) {
        let previous = visibleDeck
        currentSegment = segment
        visibleDeck = deckIndex
        currentClipTitle = sources.indices.contains(segment.clipIndex) ? sources[segment.clipIndex].title : ""
        if isPlaying { deckPlayers[deckIndex].play() }
        if previous != deckIndex { deckPlayers[previous].pause() }
        lastDriftCheckBar = nil
        correctDrift(force: true)
    }

    /// 次の区間を裏のデッキへ読み込んで頭出ししておく。
    private func prepareUpcomingSegment() {
        guard let currentSegment else { return }
        let nextStart = nextStartTime(after: currentSegment)
        guard let segment = engine.nextSegment(startingAt: nextStart) else {
            upcomingSegment = nil
            return
        }
        upcomingSegment = segment
        load(segment, on: 1 - visibleDeck, completion: nil)
    }

    /// 区間の終わりの次はどこから映すか。ループの終わりなら，ループの頭へ戻る。
    private func nextStartTime(after segment: GrooveDeckSegment) -> Double {
        if let loop = engine.activeFourBarLoopRange, segment.musicEnd >= loop.upperBound - 0.001 {
            return loop.lowerBound
        }
        return segment.musicEnd
    }

    /// 小節数やシャッフルを変えたとき，裏で用意していた次の区間を新しい決まりで作り直す。
    private func replanUpcomingSegment() {
        guard currentSegment != nil else { return }
        prepareUpcomingSegment()
    }

    private func load(_ segment: GrooveDeckSegment, on deckIndex: Int, completion: (() -> Void)?) {
        guard sources.indices.contains(segment.clipIndex) else { return }
        let source = sources[segment.clipIndex]
        let deck = deckPlayers[deckIndex]
        if (deck.currentItem?.asset as? AVURLAsset)?.url != source.url {
            deck.replaceCurrentItem(with: AVPlayerItem(url: source.url))
        }
        deck.pause()
        let target = CMTime(seconds: segment.sourceStart, preferredTimescale: 600)
        Task { @MainActor in
            // 次の頭出しに追い越されて false が返っても，呼び出し側が番号で古い指示を捨てるので気にしない。
            _ = await deck.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            completion?()
        }
    }

    private func recordCurrentSegment(upTo musicTime: Double) {
        guard let currentSegment else { return }
        engine.recordPlayed(currentSegment, playedSeconds: musicTime - currentSegment.musicStart)
        recordedEventCount = engine.recordedEvents.count
        self.currentSegment = nil
    }

    // MARK: - 親時計（曲）

    private func startClock() {
        clockTask?.cancel()
        clockTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(LiveGrooveDeckViewModel.clockSeconds * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        guard isPlaying, !isSeekingMusic else { return }
        let now = currentMusicTime()
        musicTime = now

        if now >= endTime - 0.05 {
            finish(at: now)
            return
        }

        guard let segment = currentSegment else { return }

        // ループの終わりへ来たら，曲をループの頭へ戻し，映像は新しい区間で続ける。
        if let loop = engine.activeFourBarLoopRange, now >= loop.upperBound - 0.005 {
            recordCurrentSegment(upTo: loop.upperBound)
            if let upcoming = upcomingSegment, abs(upcoming.musicStart - loop.lowerBound) < 0.01 {
                seekMusic(to: loop.lowerBound)
                upcomingSegment = nil
                show(upcoming, deckIndex: 1 - visibleDeck)
                prepareUpcomingSegment()
            } else {
                startSegment(at: loop.lowerBound, musicSeekTo: loop.lowerBound)
            }
            return
        }

        if now >= segment.musicEnd - 0.005 {
            recordCurrentSegment(upTo: segment.musicEnd)
            if let upcoming = upcomingSegment, abs(upcoming.musicStart - segment.musicEnd) < 0.01 {
                upcomingSegment = nil
                show(upcoming, deckIndex: 1 - visibleDeck)
                prepareUpcomingSegment()
            } else {
                // 裏の用意が間に合っていない（または古い）ときは，その場で用意して出す。
                startSegment(at: segment.musicEnd, musicSeekTo: nil)
            }
            return
        }

        correctDrift(force: false)
    }

    /// 表のデッキの位置を，曲の位置から逆算した位置と比べ，ずれていたら直す。
    /// 直すたびに一瞬引っかかるので，通常は小節が変わったときだけ確かめる。
    private func correctDrift(force: Bool) {
        guard let segment = currentSegment, !isSeekingMusic else { return }
        let now = currentMusicTime()
        let bar = engine.grid.barIndex(containing: now)
        if !force, bar == lastDriftCheckBar { return }
        lastDriftCheckBar = bar
        let expected = segment.sourceStart + max(0, now - segment.musicStart)
        let deck = deckPlayers[visibleDeck]
        let actual = deck.currentTime().seconds
        guard actual.isFinite, abs(actual - expected) > Self.driftToleranceSeconds else { return }
        deck.seek(
            to: CMTime(seconds: expected, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
    }

    private func finish(at musicTime: Double) {
        recordCurrentSegment(upTo: musicTime)
        musicPlayer.pause()
        for deck in deckPlayers { deck.pause() }
        isPlaying = false
        hasReachedEnd = true
        clockTask?.cancel()
        clockTask = nil
    }
}
