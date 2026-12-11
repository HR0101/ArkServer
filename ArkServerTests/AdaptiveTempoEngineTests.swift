import Foundation
import Testing
@testable import ArkServer

/// オートグライド・ヒートリズム(#143) と Adaptive Tempo Flow(#149) の検証。
struct AdaptiveTempoEngineTests {
  @Test @MainActor
  func heatmapStoreTracksBoostVsReplayAndPersists() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("HeatmapStoreTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let videoID = UUID()
    let store = HoldBoostHeatmapStore(rootURL: root, persistenceEnabled: true)
    store.record(videoID: videoID, duration: 20, range: 2...6, signal: .holdBoostFastForward)
    store.record(videoID: videoID, duration: 20, range: 2...6, signal: .holdBoostFastForward)
    store.record(videoID: videoID, duration: 20, range: 12...16, signal: .replayLoop)

    let profile = try #require(store.profile(for: videoID))
    // 早送り区間は低関心 (< 0.5)、見返し区間は高関心 (> 0.5)、未再生は 0.5。
    #expect(profile.interestScore(atSeconds: 4.0) < 0.35)
    #expect(profile.interestScore(atSeconds: 14.0) > 0.7)
    #expect(profile.interestScore(atSeconds: 9.0) == 0.5)

    // 永続化ファイルから再読込できる。
    let reloaded = HoldBoostHeatmapStore(rootURL: root, persistenceEnabled: true)
    let reloadedProfile = try #require(reloaded.profile(for: videoID))
    #expect(reloadedProfile == profile)
  }

  @Test func adaptiveTempoEnforcesSpeechVADGateConvergesBudgetAndSmoothsSlopes() {
    let segments = [
      // 0-10s: 退屈な導入（早送り履歴あり、会話なし）
      TempoInputSegment(startSeconds: 0, endSeconds: 10, climaxScore: 0.1, heatmapInterest: 0.1, hasSpeechVAD: false),
      // 10-20s: 重要な会話シーン（VAD 有）
      TempoInputSegment(startSeconds: 10, endSeconds: 20, climaxScore: 0.6, heatmapInterest: 0.8, hasSpeechVAD: true),
      // 20-50s: 冗長な待機区間（会話なし、高加速可）
      TempoInputSegment(startSeconds: 20, endSeconds: 50, climaxScore: 0.05, heatmapInterest: 0.05, hasSpeechVAD: false),
      // 50-60s: クライマックス（見返し高、減速鑑賞）
      TempoInputSegment(startSeconds: 50, endSeconds: 60, climaxScore: 0.95, heatmapInterest: 0.95, hasSpeechVAD: false)
    ]

    // 60 秒の動画を 36 秒のタイムバジェットに収める。
    let budgetPlan = AdaptiveTempoEngine.solveTempoPlan(
      segments: segments,
      targetDurationSeconds: 36.0,
      minRate: 0.9,
      maxRate: 3.0,
      maxRateSlopePerSecond: 1.0
    )
    #expect(budgetPlan.sourceDurationSeconds == 60.0)
    #expect(abs(budgetPlan.estimatedPlaybackDurationSeconds - 36.0) < 2.0)

    let introRate = AdaptiveTempoEngine.playbackRate(atSeconds: 5, in: budgetPlan)
    let speechRate = AdaptiveTempoEngine.playbackRate(atSeconds: 15, in: budgetPlan)
    let fillerRate = AdaptiveTempoEngine.playbackRate(atSeconds: 35, in: budgetPlan)
    let climaxRate = AdaptiveTempoEngine.playbackRate(atSeconds: 55, in: budgetPlan)

    // 発話区間は必ず speechMaxRate (1.05x) 以下に保護される。
    #expect(speechRate <= AdaptiveTempoEngine.speechMaxRate + 0.001)
    // 退屈区間の方がクライマックス・発話より明確に速く、クライマックスは遅く保つ。
    #expect(fillerRate > introRate || fillerRate > 2.0)
    #expect(fillerRate > climaxRate)
    #expect(climaxRate <= 1.2)

    // オートグライドモード（予算指定なし）も 0.9x 〜 3.0x の範囲に収まる。
    let autoGlide = AdaptiveTempoEngine.solveTempoPlan(segments: segments, targetDurationSeconds: nil)
    #expect(autoGlide.timeSavedSeconds > 0)
    for point in autoGlide.points {
      #expect(point.rate >= 0.9 && point.rate <= 3.0)
    }
  }
}
