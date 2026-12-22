import Foundation
import Testing
@testable import ArkServer

/// 再生画面の自動テンポ（オートグライド #143 ／ 時間の予算 #149）の計画づくりと速度の追従の検証。
struct AdaptiveTempoPlaybackTests {
  private let videoID = UUID()

  private func profile(boosted: ClosedRange<Double>? = nil, replayed: ClosedRange<Double>? = nil) -> VideoHeatmapProfile {
    var profile = VideoHeatmapProfile(videoID: videoID, durationSeconds: 60)
    if let boosted {
      profile.addSignal(in: boosted, signal: .holdBoostFastForward)
      profile.addSignal(in: boosted, signal: .holdBoostFastForward)
    }
    if let replayed {
      profile.addSignal(in: replayed, signal: .replayLoop)
    }
    return profile
  }

  @Test func autoGlideKeepsUnrecordedVideoAtNormalSpeed() {
    let plan = TempoSegmentBuilder.autoGlidePlan(durationSeconds: 60, profile: nil, analysis: nil)
    #expect(!plan.points.isEmpty)
    for point in plan.points {
      #expect(abs(point.rate - 1.0) < 0.001)
    }
    #expect(abs(plan.estimatedPlaybackDurationSeconds - 60) < 0.01)
  }

  @Test func autoGlideSpeedsUpOnlyBoostedSectionsAndCapsAtTwo() {
    let plan = TempoSegmentBuilder.autoGlidePlan(
      durationSeconds: 60,
      profile: profile(boosted: 20...39.9, replayed: 50...55),
      analysis: nil
    )
    let boosted = AdaptiveTempoEngine.playbackRate(atSeconds: 30, in: plan)
    let untouched = AdaptiveTempoEngine.playbackRate(atSeconds: 5, in: plan)
    let replayed = AdaptiveTempoEngine.playbackRate(atSeconds: 52, in: plan)
    #expect(boosted > 1.5)
    #expect(boosted <= 2.0 + 0.001)
    #expect(abs(untouched - 1.0) < 0.001)
    #expect(abs(replayed - 1.0) < 0.001)
  }

  @Test func autoGlideRespectsSpeechFromAnalysis() {
    let analysis = TempoAnalysisSummary(
      version: TempoAnalysisSummary.currentVersion,
      videoID: videoID,
      durationSeconds: 60,
      binDurationSeconds: 2,
      climaxScores: [Double](repeating: 0.5, count: 30),
      speechFlags: (0..<30).map { $0 >= 10 && $0 < 20 }
    )
    let plan = TempoSegmentBuilder.autoGlidePlan(
      durationSeconds: 60,
      profile: profile(boosted: 0...59),
      analysis: analysis
    )
    #expect(AdaptiveTempoEngine.playbackRate(atSeconds: 30, in: plan) <= AdaptiveTempoEngine.speechMaxRate + 0.001)
    #expect(AdaptiveTempoEngine.playbackRate(atSeconds: 50, in: plan) > 1.5)
  }

  @Test func budgetPlanApproachesTargetWithinRateLimits() {
    // 前半は盛り上がりが低く会話なし，後半は盛り上がりが高い。
    let analysis = TempoAnalysisSummary(
      version: TempoAnalysisSummary.currentVersion,
      videoID: videoID,
      durationSeconds: 60,
      binDurationSeconds: 2,
      climaxScores: (0..<30).map { $0 < 20 ? 0.05 : 0.95 },
      speechFlags: [Bool](repeating: false, count: 30)
    )
    let plan = TempoSegmentBuilder.budgetPlan(durationSeconds: 60, fraction: 0.5, profile: nil, analysis: analysis)
    #expect(abs(plan.estimatedPlaybackDurationSeconds - 30) < 2)
    for point in plan.points {
      #expect(point.rate >= AdaptiveTempoEngine.defaultMinRate - 0.001)
      #expect(point.rate <= AdaptiveTempoEngine.defaultMaxRate + 0.001)
    }
    #expect(AdaptiveTempoEngine.playbackRate(atSeconds: 10, in: plan)
      > AdaptiveTempoEngine.playbackRate(atSeconds: 55, in: plan))
  }

  @Test func summaryRanksClimaxAndDetectsModulatedVoice() {
    // 0〜10 秒: 静か（無音）。10〜20 秒: 声の帯域が揺れながら鳴る。20〜30 秒: 一定に鳴り続ける。
    var audio: [AudioFeaturePoint] = []
    var previous = 0.0
    for step in 0..<300 {
      let time = Double(step) * 0.1
      let energy: Double
      let rms: Double
      switch time {
      case ..<10:
        energy = 0.001
        rms = 0.001
      case ..<20:
        energy = step.isMultiple(of: 2) ? 0.9 : 0.3
        rms = 0.2
      default:
        energy = 0.6
        rms = 0.2
      }
      audio.append(AudioFeaturePoint(
        time: time,
        rms: rms,
        bandEnergy100To1500: energy,
        delta: energy - previous,
        decay: max(0, previous - energy),
        zScore: (energy - 0.2) / 0.3
      ))
      previous = energy
    }
    let features = (0..<30).map { second in
      FeatureVector(
        time: Double(second),
        audioBandEnergy: 0, audioRise: 0, audioDecay: 0,
        visualMotion: 0, visualSpike: 0, visualDrop: 0,
        freezeScore: 0, dissolveScore: 0, fadeScore: 0, editScore: 0,
        combinedScore: Double(second) / 30
      )
    }
    let summary = TempoAnalysisSummary.make(
      videoID: videoID,
      durationSeconds: 30,
      binDurationSeconds: 2,
      mergedFeatures: features,
      audioFeatures: audio
    )
    #expect(summary.climaxScores.count == 15)
    #expect(summary.climaxScores.first == 0)
    #expect(summary.climaxScores.last == 1)
    #expect(summary.hasSpeech(atSeconds: 5) == false)
    #expect(summary.hasSpeech(atSeconds: 15) == true)
    #expect(summary.hasSpeech(atSeconds: 25) == false)
  }

  @Test func rankNormalizationHandlesTiesAndFlatInput() {
    #expect(TempoAnalysisSummary.rankNormalized([0.2, 0.2, 0.2]) == [0.5, 0.5, 0.5])
    #expect(TempoAnalysisSummary.rankNormalized([0.1, 0.5, 0.5, 0.9]) == [0, 0.5, 0.5, 1])
  }

  @Test func followerRampsGraduallyAndLandsBeforeSlowSection() {
    // 0〜20 秒は 2.0x，20〜40 秒は 1.0x。
    let plan = TempoPlan(
      points: [
        TempoCurvePoint(startSeconds: 0, endSeconds: 20, rate: 2.0),
        TempoCurvePoint(startSeconds: 20, endSeconds: 40, rate: 1.0)
      ],
      sourceDurationSeconds: 40,
      estimatedPlaybackDurationSeconds: 30
    )
    var follower = TempoRateFollower(landingLookaheadSeconds: 2, maxStepPerUpdate: 0.25)
    // 1.0x から始めても一気に 2.0x へは跳ばない。
    let first = follower.nextRate(atSeconds: 1, in: plan, startingRate: 1.0)
    #expect(first == 1.25)
    // 遅い区間の 2 秒手前では，もう 1.0x を目指している。
    #expect(TempoRateFollower.targetRate(atSeconds: 18.5, in: plan, lookahead: 2) == 1.0)
    // 計画が空なら速度を決めない。
    let empty = TempoPlan(points: [], sourceDurationSeconds: 0, estimatedPlaybackDurationSeconds: 0)
    #expect(follower.nextRate(atSeconds: 1, in: empty, startingRate: 1.0) == nil)
  }

  @Test func analysisCacheRoundTripsAndRejectsChangedDuration() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("TempoAnalysisCacheTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let cache = TempoAnalysisCache(directoryURL: root)
    let summary = TempoAnalysisSummary(
      version: TempoAnalysisSummary.currentVersion,
      videoID: videoID,
      durationSeconds: 60,
      binDurationSeconds: 2,
      climaxScores: [0.1, 0.9],
      speechFlags: [true, false]
    )
    cache.save(summary)
    #expect(cache.load(videoID: videoID, durationSeconds: 60) == summary)
    #expect(cache.load(videoID: videoID, durationSeconds: 120) == nil)
    #expect(cache.load(videoID: UUID(), durationSeconds: 60) == nil)
  }

  @Test func menuTitlesShowBudgetTime() {
    #expect(AdaptiveTempoMode.budget(fraction: 1.0 / 3.0).title(durationSeconds: 2700) == "時間の予算 33%（15:00で観る）")
    #expect(AdaptiveTempoMode.clockText(3725) == "1:02:05")
  }
}
