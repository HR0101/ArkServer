import AVKit
import Foundation
import Observation

@MainActor
@Observable
final class SlideshowPlayerViewModel {
    /// 画面に出すプレイヤー。作った時点では動画を持たず，`start()` で動画を渡して再生を始める。
    /// （`@State` は画面を作り直すたびに ViewModel を作るので，init で再生を始めてはいけない。
    /// 同じ `AVPlayerItem` は 1 つの `AVPlayer` にしか付けられない．）
    @ObservationIgnored let player = AVPlayer()
    var chapters: [SlideshowChapter] = []
    var currentChapterID: UUID?

    // 画面に出さない内部の状態は，変更を追跡しない（#109）．
    @ObservationIgnored private let playerItem: AVPlayerItem
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var hasStarted = false

    init(playerItem: AVPlayerItem, videos: [VideoItem], clipDurations: [TimeInterval], dataManager: LibraryViewModel) {
        self.playerItem = playerItem

        var accumulatedTime: TimeInterval = 0
        self.chapters = zip(videos, clipDurations).map { (video, duration) in
            let chapter = SlideshowChapter(
                id: video.id,
                title: (video.originalFilename as NSString).deletingPathExtension,
                startTime: accumulatedTime,
                sourceURL: dataManager.fileURL(for: video)
            )
            accumulatedTime += duration
            return chapter
        }
    }

    /// 動画をプレイヤーに渡して，再生を始める。画面が出たときに 1 回だけ呼ぶ（2 回目以降は何もしない）。
    func start() {
        guard !hasStarted else { return }
        hasStarted = true

        player.replaceCurrentItem(with: playerItem)
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            Task { @MainActor [weak self] in
                self?.updateCurrentChapter(at: time.seconds)
            }
        }
        player.play()
    }

    func seek(to chapter: SlideshowChapter) {
        player.seek(to: CMTime(seconds: chapter.startTime, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func updateCurrentChapter(at currentTime: TimeInterval) {
        if let current = chapters.last(where: { $0.startTime <= currentTime }), current.id != currentChapterID {
            currentChapterID = current.id
        }
    }

    func playPause() {
        if player.rate == 0 { player.play() } else { player.pause() }
    }

    func seek(by seconds: Double) {
        guard let currentTime = player.currentItem?.currentTime() else { return }
        let newTime = CMTimeGetSeconds(currentTime) + seconds
        player.seek(to: CMTime(seconds: newTime, preferredTimescale: .max), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func seek(toPercentage percentage: Double) {
        guard let duration = player.currentItem?.duration, duration.seconds > 0 else { return }
        player.seek(to: CMTime(seconds: duration.seconds * percentage, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func seekToRandomTime() {
        guard let duration = player.currentItem?.duration, duration.seconds > 0 else { return }
        player.seek(to: CMTime(seconds: Double.random(in: 0..<duration.seconds), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func cleanup() {
        if let observer = timeObserver {
            player.removeTimeObserver(observer)
            timeObserver = nil
        }
        player.pause()
    }
}
