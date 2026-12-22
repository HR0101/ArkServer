import Foundation

/// `TempoAnalysisSummary` を動画ごとの JSON（`<保存先>/TempoAnalysis/<動画ID>.json`）に保存する（#149）。
///
/// 解析は動画の全フレームを読むので時間がかかる。一度解析した動画は，次からこの保存を使う。
nonisolated struct TempoAnalysisCache: Sendable {
  let directoryURL: URL

  init(directoryURL: URL) {
    self.directoryURL = directoryURL
  }

  /// 保存があれば返す。形式が古い，または尺が変わっている（ファイルを差し替えた）ものは使わない。
  func load(videoID: UUID, durationSeconds: Double) -> TempoAnalysisSummary? {
    guard let data = try? Data(contentsOf: fileURL(for: videoID)),
          let summary = try? JSONDecoder().decode(TempoAnalysisSummary.self, from: data),
          summary.version == TempoAnalysisSummary.currentVersion,
          summary.videoID == videoID else {
      return nil
    }
    if durationSeconds.isFinite, durationSeconds > 0,
       abs(summary.durationSeconds - durationSeconds) > max(2, summary.binDurationSeconds) {
      return nil
    }
    return summary
  }

  func save(_ summary: TempoAnalysisSummary) {
    guard let data = try? JSONEncoder().encode(summary) else { return }
    try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    try? data.write(to: fileURL(for: summary.videoID), options: .atomic)
  }

  private func fileURL(for videoID: UUID) -> URL {
    directoryURL.appendingPathComponent("\(videoID.uuidString).json")
  }
}
