import Foundation
import Observation

/// 通常再生の自動テンポ（オートグライド #143 ／ 時間の予算 #149）を受け持つ。
///
/// `VideoPlayerViewModel` が持ち，再生位置の通知（0.25 秒ごと）のたびに `nextRate(atSeconds:currentRate:)` で
/// 当てる速度を受け取る。速度を実際に変えるのは ViewModel 側（長押し早送り中は長押しを優先する）。
///
/// 表示が追跡するのはモード・解析の進み具合・見込み時間だけ。毎回の速度は `@ObservationIgnored` にして，
/// 再生中に画面が 0.25 秒ごとに描き直されないようにしている。
@MainActor
@Observable
final class AdaptiveTempoController {
  private(set) var mode: AdaptiveTempoMode = .off
  /// 時間の予算のための解析の進み具合（0〜1）。解析していなければ nil。
  private(set) var analysisProgress: Double?
  /// メニューに出す状態の説明（見込み時間・解析の失敗など）。
  private(set) var statusText: String?
  /// いま使える計画があるか。
  private(set) var hasPlan = false

  @ObservationIgnored private let heatmapStore: HoldBoostHeatmapStore
  @ObservationIgnored private let cache: TempoAnalysisCache
  @ObservationIgnored private var plan: TempoPlan?
  @ObservationIgnored private var follower = TempoRateFollower()
  @ObservationIgnored private var analysis: TempoAnalysisSummary?
  @ObservationIgnored private var analysisTask: Task<Void, Never>?
  @ObservationIgnored private var videoID: UUID?
  @ObservationIgnored private var durationSeconds: Double = 0
  @ObservationIgnored private var fileURL: URL?

  /// 解析の細かさ。シーン抽出の既定（8fps）より粗くして，長い動画でも待ち時間を抑える。
  static let analysisFramesPerSecond = 2.0

  init(heatmapStore: HoldBoostHeatmapStore, cache: TempoAnalysisCache) {
    self.heatmapStore = heatmapStore
    self.cache = cache
  }

  var isActive: Bool { mode != .off }

  // MARK: - 動画とモード

  /// 動画を流し始めたときに呼ぶ。モードはそのまま引き継ぎ，その動画の計画を作り直す。
  func prepare(videoID: UUID, durationSeconds: Double, fileURL: URL?) {
    if self.videoID != videoID {
      cancelAnalysis()
      analysis = nil
    }
    self.videoID = videoID
    self.durationSeconds = durationSeconds
    self.fileURL = fileURL
    if analysis == nil {
      analysis = cache.load(videoID: videoID, durationSeconds: durationSeconds)
    }
    rebuildPlan()
  }

  /// 実ファイルから読めた尺が取り込み時の値と違うとき用。
  func updateDuration(_ seconds: Double) {
    guard seconds.isFinite, seconds > 0, abs(seconds - durationSeconds) > 1 else { return }
    durationSeconds = seconds
    rebuildPlan()
  }

  func setMode(_ newMode: AdaptiveTempoMode) {
    guard newMode != mode else { return }
    mode = newMode
    if case .budget = newMode {} else { cancelAnalysis() }
    rebuildPlan()
  }

  /// プレイヤーを閉じるとき。解析は止める（保存済みの結果は残る）。
  func reset() {
    cancelAnalysis()
    plan = nil
    hasPlan = false
    follower.reset()
  }

  /// シークのあとなど，いまの速度から追従し直したいときに呼ぶ。
  func resetFollower() {
    follower.reset()
  }

  // MARK: - 速度

  /// いま当てる速度。自動テンポがオフ，または計画が無ければ nil。
  func nextRate(atSeconds time: Double, currentRate: Double) -> Double? {
    guard isActive, let plan else { return nil }
    return follower.nextRate(atSeconds: time, in: plan, startingRate: currentRate)
  }

  // MARK: - 計画

  private func rebuildPlan() {
    follower.reset()
    guard let videoID, durationSeconds > 0 else {
      plan = nil
      hasPlan = false
      statusText = nil
      return
    }
    let profile = heatmapStore.profile(for: videoID)
    switch mode {
    case .off:
      plan = nil
      statusText = nil
    case .autoGlide:
      let newPlan = TempoSegmentBuilder.autoGlidePlan(
        durationSeconds: durationSeconds,
        profile: profile,
        analysis: analysis
      )
      plan = newPlan
      statusText = profile == nil
        ? "この動画にはまだ視聴の記録がありません．長押し早送りや見返しをすると，次から緩急がつきます．"
        : "見込み \(AdaptiveTempoMode.clockText(newPlan.estimatedPlaybackDurationSeconds))（元 \(AdaptiveTempoMode.clockText(newPlan.sourceDurationSeconds))）"
    case .budget(let fraction):
      guard let analysis else {
        plan = nil
        startAnalysisIfNeeded()
        hasPlan = false
        return
      }
      let newPlan = TempoSegmentBuilder.budgetPlan(
        durationSeconds: durationSeconds,
        fraction: fraction,
        profile: profile,
        analysis: analysis
      )
      plan = newPlan
      let target = durationSeconds * fraction
      var text = "見込み \(AdaptiveTempoMode.clockText(newPlan.estimatedPlaybackDurationSeconds))（元 \(AdaptiveTempoMode.clockText(newPlan.sourceDurationSeconds))）"
      if newPlan.estimatedPlaybackDurationSeconds > target + max(30, target * 0.05) {
        text += "．会話の区間は速くしないため，予算どおりには縮まりません．"
      }
      statusText = text
    }
    hasPlan = plan?.points.isEmpty == false
  }

  // MARK: - 解析（時間の予算）

  private func startAnalysisIfNeeded() {
    guard analysisTask == nil, let videoID else { return }
    guard let fileURL else {
      statusText = "動画の実ファイルが見つからないため解析できません．"
      return
    }
    analysisProgress = 0
    statusText = "盛り上がりと会話の区間を解析しています．終わるまでは通常の速度で再生します．"
    let duration = durationSeconds
    let cache = self.cache
    let framesPerSecond = Self.analysisFramesPerSecond
    analysisTask = Task { @MainActor [weak self] in
      do {
        let document = try await VideoDocumentLoader().load(from: fileURL)
        var settings = AnalysisSettings()
        settings.analysisFramesPerSecond = framesPerSecond
        let result = try await VideoAnalysisPipeline().analyze(
          document: document,
          settings: settings
        ) { [weak self] progress in
          await self?.updateAnalysisProgress(progress.fractionCompleted, videoID: videoID)
        }
        try Task.checkCancellation()
        let summary = await Task.detached(priority: .utility) {
          TempoAnalysisSummary.make(
            videoID: videoID,
            durationSeconds: duration,
            binDurationSeconds: TempoSegmentBuilder.binDurationSeconds,
            mergedFeatures: result.mergedFeatures,
            audioFeatures: result.audioFeatures
          )
        }.value
        cache.save(summary)
        guard let self, self.videoID == videoID, !Task.isCancelled else { return }
        self.analysisTask = nil
        self.analysisProgress = nil
        self.analysis = summary
        self.rebuildPlan()
      } catch is CancellationError {
        // 動画を切り替えた・モードを変えた・閉じた。
      } catch {
        guard let self, self.videoID == videoID else { return }
        self.analysisTask = nil
        self.analysisProgress = nil
        self.statusText = "解析に失敗したため通常の速度で再生します．\(error.localizedDescription)"
      }
    }
  }

  private func updateAnalysisProgress(_ fraction: Double, videoID: UUID) {
    guard self.videoID == videoID, analysisTask != nil else { return }
    analysisProgress = min(max(fraction, 0), 1)
  }

  private func cancelAnalysis() {
    analysisTask?.cancel()
    analysisTask = nil
    analysisProgress = nil
  }
}
