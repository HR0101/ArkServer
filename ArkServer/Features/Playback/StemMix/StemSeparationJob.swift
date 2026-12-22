import AVFoundation
import Foundation
import Observation

/// 1 本の動画の音を、区間ごとに声・音楽・効果音へ分けていく作業（#138 / #144）。
///
/// 分ける処理（`SourceAudioSeparator` → `VoiceSeparationKit`）は重いので、再生しながら裏で少しずつ進める。
/// 済んだ区間はファイルに保存され、次に同じ動画を開いたときはすぐ使える。
/// いま観ている位置（`priorityTime`）の区間を先に分ける。
@MainActor
@Observable
final class StemSeparationJob {
  let sourceURL: URL
  let plan: StemChunkPlan
  /// 分け終わった区間。
  private(set) var completedChunks: [Int: SourceAudioComponentFiles] = [:]
  /// 分けられなかった区間（音の無い末尾など）。もう一度は試さない。
  private(set) var skippedChunks: Set<Int> = []
  /// 続けられない失敗（音声トラックが無いなど）。
  private(set) var failureMessage: String?
  private(set) var isFinished = false
  /// Auto-Focus 用の、声・音楽・効果音の強さの時系列。
  private(set) var timeline = StemActivityTimeline()

  /// 次に分ける区間を選ぶときの基準の再生位置。シークしたら書き換える。
  @ObservationIgnored var priorityTime: Double = 0
  /// 区間が 1 つ分け終わるたびに呼ぶ。
  @ObservationIgnored var onChunkReady: (() -> Void)?

  @ObservationIgnored private let separator: SourceAudioSeparator
  @ObservationIgnored private var task: Task<Void, Never>?

  /// 再生中のステムは、音楽動画づくりのファイルとは別の場所へ保存する（あちらの整理で、再生中のファイルを消されないように）。
  nonisolated static var standardSeparator: SourceAudioSeparator {
    let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return SourceAudioSeparator(cacheDirectory: base.appendingPathComponent("ArkServer/PlaybackStems", isDirectory: true))
  }

  /// 保存しておくステムの合計の上限。3 成分で 1 分あたりおよそ 30MB なので、2 時間ぶん弱。
  static let cacheLimitBytes = 4_000_000_000

  init(sourceURL: URL, duration: Double, separator: SourceAudioSeparator = StemSeparationJob.standardSeparator) {
    self.sourceURL = sourceURL
    self.plan = StemChunkPlan(duration: duration)
    self.separator = separator
  }

  /// 済んだ区間の割合（0〜1）。
  var progress: Double {
    let total = plan.count
    guard total > 0 else { return 0 }
    return Double(completedChunks.count + skippedChunks.count) / Double(total)
  }

  /// `time` の区間が分け終わっているか。
  func isReady(at time: Double) -> Bool {
    guard let index = plan.index(containing: time) else { return false }
    return completedChunks[index] != nil
  }

  func start() {
    guard task == nil, !isFinished else { return }
    let separator = self.separator
    let url = self.sourceURL
    let cacheLimit = Self.cacheLimitBytes
    task = Task { [weak self] in
      // 古いファイルを整理してから始める（いま使っている最近のファイルは消さない）。
      await Task.detached(priority: .utility) {
        separator.trimCache(limitBytes: cacheLimit)
      }.value
      while !Task.isCancelled {
        guard let self else { return }
        let done = Set(self.completedChunks.keys).union(self.skippedChunks)
        guard let index = self.plan.nextIndex(excluding: done, priorityTime: self.priorityTime) else {
          self.finish()
          return
        }
        let range = self.plan.range(at: index)
        do {
          // 重い処理はメインスレッドの外で行う（呼び出し元のアクターを引き継がないよう detached にする）。
          let result = try await Task.detached(priority: .utility) {
            let files = try await separator.components(
              source: url, start: range.start, duration: range.end - range.start
            )
            let levels = (try? StemAudioFileReader.activityLevels(of: files)) ?? []
            return (files, levels)
          }.value
          guard !Task.isCancelled else { return }
          self.completedChunks[index] = result.0
          self.timeline.record(startTime: range.start, levels: result.1)
          self.onChunkReady?()
        } catch SourceAudioSeparatorError.noAudioTrack {
          self.failureMessage = SourceAudioSeparatorError.noAudioTrack.errorDescription
          self.finish()
          return
        } catch {
          guard !Task.isCancelled else { return }
          self.skippedChunks.insert(index)
        }
      }
    }
  }

  func cancel() {
    task?.cancel()
    task = nil
  }

  private func finish() {
    isFinished = true
    task = nil
    if completedChunks.isEmpty, failureMessage == nil {
      failureMessage = "この動画の音を分けられませんでした．"
    }
  }
}
