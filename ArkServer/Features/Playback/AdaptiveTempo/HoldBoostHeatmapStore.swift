import Combine
import Foundation
import Observation

/// 再生行動（長押し早送り・通常再生・リピート）の種類（#143）。
nonisolated enum EngagementSignal: String, Codable, Sendable {
  case holdBoostFastForward
  case normalPlayback
  case replayLoop
  case favoriteMark
}

/// 動画ごとの視聴関心度ヒートマップ。区間ビンごとに早送り回数とリピート回数を蓄積する。
nonisolated struct VideoHeatmapProfile: Codable, Equatable, Sendable {
  let videoID: UUID
  let durationSeconds: Double
  let binDurationSeconds: Double
  var boostCounts: [Double]
  var replayCounts: [Double]

  init(
    videoID: UUID,
    durationSeconds: Double,
    binDurationSeconds: Double = 2.0
  ) {
    self.videoID = videoID
    let safeDur = max(1.0, durationSeconds.isFinite ? durationSeconds : 1.0)
    let safeBin = max(0.5, binDurationSeconds.isFinite ? binDurationSeconds : 2.0)
    self.durationSeconds = safeDur
    self.binDurationSeconds = safeBin
    let count = max(1, Int(ceil(safeDur / safeBin)))
    self.boostCounts = [Double](repeating: 0, count: count)
    self.replayCounts = [Double](repeating: 0, count: count)
  }

  /// 指定時刻の関心度（0〜1）。早送りされた箇所は 0 寄り、リピート・見返し箇所は 1 寄り、未計測は 0.5。
  func interestScore(atSeconds time: Double) -> Double {
    guard !boostCounts.isEmpty, time.isFinite else { return 0.5 }
    let idx = min(max(0, Int(max(0, time) / binDurationSeconds)), boostCounts.count - 1)
    let boosts = boostCounts[idx]
    let replays = replayCounts.indices.contains(idx) ? replayCounts[idx] : 0
    let delta = replays - boosts
    if delta == 0 { return 0.5 }
    // tanh で穏やかに [0, 1] へ写像する（1〜2 回の操作で十分差が出る傾き）。
    return min(max(0.5 + 0.45 * tanh(delta * 0.7), 0.05), 0.98)
  }

  mutating func addSignal(in range: ClosedRange<Double>, signal: EngagementSignal) {
    guard !boostCounts.isEmpty else { return }
    let startIdx = min(max(0, Int(max(0, range.lowerBound) / binDurationSeconds)), boostCounts.count - 1)
    let endIdx = min(max(startIdx, Int(max(0, range.upperBound) / binDurationSeconds)), boostCounts.count - 1)
    for idx in startIdx...endIdx {
      switch signal {
      case .holdBoostFastForward:
        boostCounts[idx] += 1.0
      case .replayLoop, .favoriteMark:
        replayCounts[idx] += 1.0
      case .normalPlayback:
        break
      }
    }
  }
}

/// HoldBoost 履歴ヒートマップの集計・永続化ストア（#143）。
@MainActor
@Observable
final class HoldBoostHeatmapStore {
  private(set) var profiles: [UUID: VideoHeatmapProfile] = [:]

  @ObservationIgnored private let fileURL: URL
  @ObservationIgnored private let persistenceEnabled: Bool

  init(rootURL: URL, persistenceEnabled: Bool = true) {
    self.fileURL = rootURL.appendingPathComponent("holdboost_heatmaps.json")
    self.persistenceEnabled = persistenceEnabled
    if persistenceEnabled {
      loadFromDisk()
    }
  }

  func record(
    videoID: UUID,
    duration: Double,
    range: ClosedRange<Double>,
    signal: EngagementSignal
  ) {
    var profile = profiles[videoID] ?? VideoHeatmapProfile(videoID: videoID, durationSeconds: duration)
    profile.addSignal(in: range, signal: signal)
    profiles[videoID] = profile
    persist()
  }

  func profile(for videoID: UUID) -> VideoHeatmapProfile? {
    profiles[videoID]
  }

  private func persist() {
    guard persistenceEnabled else { return }
    let list = Array(profiles.values)
    guard let data = try? JSONEncoder().encode(list) else { return }
    try? FileManager.default.createDirectory(
      at: fileURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try? data.write(to: fileURL, options: .atomic)
  }

  private func loadFromDisk() {
    guard let data = try? Data(contentsOf: fileURL),
          let list = try? JSONDecoder().decode([VideoHeatmapProfile].self, from: data) else {
      return
    }
    var loaded: [UUID: VideoHeatmapProfile] = [:]
    for item in list { loaded[item.videoID] = item }
    profiles = loaded
  }
}
