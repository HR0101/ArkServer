import Foundation
import Testing
@testable import ArkServer

/// ステム・クロススプリット(#138)、Dynamic Mix / Living Pause(#144) の検証。
struct StemMixAndLivingPauseTests {
  @Test func equalPowerCrossSplitConservesEnergyAndLocksVocalsWithoutPhaseBleed() {
    for ratio in [0.0, 0.25, 0.5, 0.75, 1.0] {
      let gains = StemCrossSplitCalculator.gains(splitRatio: ratio, mode: .blend)
      let vocalPower = gains.leftVocal * gains.leftVocal + gains.rightVocal * gains.rightVocal
      let bgmPower = gains.leftAccompaniment * gains.leftAccompaniment + gains.rightAccompaniment * gains.rightAccompaniment
      #expect(abs(vocalPower - 1.0) < 0.001)
      #expect(abs(bgmPower - 1.0) < 0.001)
    }

    // 左ボーカル固定モード：右ボーカルは全スプリット位置で完全に 0（位相干渉・コムフィルタ防止）。
    let leftLock = StemCrossSplitCalculator.gains(splitRatio: 0.85, mode: .vocalLockSwapLeft)
    #expect(leftLock.leftVocal == 1.0)
    #expect(leftLock.rightVocal == 0.0)
    #expect(leftLock.rightAccompaniment > leftLock.leftAccompaniment)

    // 右ボーカル固定モード：左ボーカルは完全に 0。
    let rightLock = StemCrossSplitCalculator.gains(splitRatio: 0.15, mode: .vocalLockSwapRight)
    #expect(rightLock.leftVocal == 0.0)
    #expect(rightLock.rightVocal == 1.0)
    #expect(rightLock.leftAccompaniment > rightLock.rightAccompaniment)
  }

  @Test func dynamicMixerAppliesAutoFocusClimaxWidthAndFallbackCrossfade() {
    let levels = StemFaderLevels(voice: 1.0, bgm: 1.0, ambience: 0.6)

    // Auto-Focus オフではフェーダー値をそのまま返し空間幅は 1.0。
    let plain = StemDynamicMixer.resolve(levels: levels, autoFocusEnabled: false, speechActivity: 0.9, climaxEnergy: 0.95)
    #expect(plain.voiceGain == 1.0)
    #expect(plain.bgmGain == 1.0)
    #expect(plain.ambienceGain == 0.6)
    #expect(plain.stereoWidth == 1.0)

    // Auto-Focus オン＋高発話＋クライマックス：声を上げ BGM を下げ、ステレオ幅を広げる。
    let focused = StemDynamicMixer.resolve(levels: levels, autoFocusEnabled: true, speechActivity: 1.0, climaxEnergy: 1.0)
    #expect(abs(focused.voiceGain - 1.2) < 0.001)
    #expect(abs(focused.bgmGain - 0.65) < 0.001)
    #expect(abs(focused.stereoWidth - 1.35) < 0.001)

    // キャッシュ外シークのクロスフェード（0 -> 原音100%, 1 -> ステム100%）。
    let unready = StemDynamicMixer.fallbackCrossfadeGains(stemReadyProgress: 0.0)
    #expect(abs(unready.originalGain - 1.0) < 0.001)
    #expect(abs(unready.stemGain - 0.0) < 0.001)

    let ready = StemDynamicMixer.fallbackCrossfadeGains(stemReadyProgress: 1.0)
    #expect(abs(ready.originalGain - 0.0) < 0.001)
    #expect(abs(ready.stemGain - 1.0) < 0.001)
  }

  @Test @MainActor
  func livingPauseRespectsReduceMotionAndResetsOnResume() {
    let controller = LivingPauseController(isEnabled: true)
    #expect(!controller.isActive)
    #expect(controller.ambientLoopGain == 0)
    #expect(controller.microZoomScale == 1.0)

    controller.enterPause(reduceMotion: false)
    #expect(controller.isActive)
    #expect(controller.ambientLoopGain == LivingPauseController.activeAmbientGain)
    #expect(controller.microZoomScale == LivingPauseController.activeMicroZoomScale)

    controller.exitPause()
    #expect(!controller.isActive)
    #expect(controller.ambientLoopGain == 0)
    #expect(controller.microZoomScale == 1.0)

    // reduceMotion 有効時は微ズームを 1.0 に抑制し、環境音余韻のみ残す。
    controller.enterPause(reduceMotion: true)
    #expect(controller.isActive)
    #expect(controller.ambientLoopGain == LivingPauseController.activeAmbientGain)
    #expect(controller.microZoomScale == 1.0)
  }

  // MARK: - 再生画面へのつなぎ込み（#138 / #144）

  @Test func chunkPlanCoversWholeDurationAndFoldsShortTail() {
    let plan = StemChunkPlan(duration: 61, chunkLength: 20)
    // 61 秒 = 20 + 20 + 21（最後の 1 秒は短すぎるので 3 つ目へ含める）。
    #expect(plan.count == 3)
    #expect(plan.range(at: 0).start == 0)
    #expect(plan.range(at: 0).end == 20)
    #expect(plan.range(at: 2).start == 40)
    #expect(plan.range(at: 2).end == 61)
    #expect(plan.index(containing: 60.5) == 2)
    #expect(plan.index(containing: 61.5) == nil)

    let longTail = StemChunkPlan(duration: 65, chunkLength: 20)
    #expect(longTail.count == 4)
    #expect(longTail.range(at: 3).start == 60)
    #expect(longTail.range(at: 3).end == 65)

    #expect(StemChunkPlan(duration: 0).count == 0)
    #expect(StemChunkPlan(duration: 5, chunkLength: 20).count == 1)
  }

  @Test func chunkPlanSeparatesFromPlayheadThenWrapsAround() {
    let plan = StemChunkPlan(duration: 100, chunkLength: 20)
    #expect(plan.nextIndex(excluding: [], priorityTime: 45) == 2)
    #expect(plan.nextIndex(excluding: [2], priorityTime: 45) == 3)
    #expect(plan.nextIndex(excluding: [2, 3, 4], priorityTime: 45) == 0)
    #expect(plan.nextIndex(excluding: [0, 1, 2, 3, 4], priorityTime: 45) == nil)
    // 範囲外の位置は端へ寄せる。
    #expect(plan.nextIndex(excluding: [], priorityTime: 500) == 4)
    #expect(plan.nextIndex(excluding: [], priorityTime: -3) == 0)
  }

  @Test func crossSplitTargetsFollowHandleAndAvoidHalfLockedVocals() {
    // 境界が真ん中なら左右同じ割合（等パワー）。
    let center = StemCrossSplitTargets.targets(
      leftVisibleFraction: 0.5, mode: .blend, stemsEnabled: true, bothStemsReady: true
    )
    #expect(abs(center.left.original - center.right.original) < 0.001)
    #expect(center.left.useStems && center.right.useStems)

    // 左が全部見えていれば左の音だけ。
    let leftOnly = StemCrossSplitTargets.targets(
      leftVisibleFraction: 1, mode: .blend, stemsEnabled: false, bothStemsReady: false
    )
    #expect(abs(leftOnly.left.original - 1) < 0.001)
    #expect(abs(leftOnly.right.original) < 0.001)
    #expect(!leftOnly.left.useStems)

    // 左ボーカル固定：左の声は常に 1、右の声は 0。伴奏は境界に従う。
    let locked = StemCrossSplitTargets.targets(
      leftVisibleFraction: 0.2, mode: .vocalLockSwapLeft, stemsEnabled: true, bothStemsReady: true
    )
    #expect(locked.left.voice == 1)
    #expect(locked.right.voice == 0)
    #expect(locked.right.music > locked.left.music)
    #expect(locked.left.useStems && locked.right.useStems)

    // 片方の分離が済んでいないうちは、ボーカル固定を効かせず、両方とも元の音を配合する。
    let notReady = StemCrossSplitTargets.targets(
      leftVisibleFraction: 0.2, mode: .vocalLockSwapLeft, stemsEnabled: true, bothStemsReady: false
    )
    #expect(!notReady.left.useStems && !notReady.right.useStems)
    #expect(abs(notReady.left.original - center.left.original) > 0.01)
  }

  @Test func activityTimelineMeasuresSpeechShareAndClimax() {
    let rate = 100.0
    // 0.5 秒（50 サンプル）ごとに、声だけ → 音楽だけ（大きい）。
    let voice = [Float](repeating: 0.5, count: 50) + [Float](repeating: 0, count: 50)
    let music = [Float](repeating: 0, count: 50) + [Float](repeating: 1, count: 50)
    let effects = [Float](repeating: 0, count: 100)
    let levels = StemActivityTimeline.levels(voice: voice, music: music, effects: effects, sampleRate: rate)
    #expect(levels.count == 2)

    var timeline = StemActivityTimeline()
    timeline.record(startTime: 10, levels: levels)
    let speaking = timeline.sample(at: 10.2)
    #expect(abs(speaking.speech - 1) < 0.001)
    let loud = timeline.sample(at: 10.7)
    #expect(loud.speech < 0.001)
    #expect(loud.climax > speaking.climax)
    // 測っていない位置は中立。
    #expect(timeline.sample(at: 3) == .neutral)
  }

  @Test func livingPauseLoopUsesAudioJustBeforeThePause() {
    // 区間 20〜40 秒の 30 秒で止めた → 22〜30 秒（区間の先頭から 2 秒目から 8 秒）。
    let window = StemLivingPauseLoop.window(pauseTime: 30, chunkStart: 20, chunkEnd: 40)
    #expect(window?.start == 2)
    #expect(window?.duration == 8)

    // 区間の頭で止めた（直前が短い）ときは、区間の先頭から取る。
    let atHead = StemLivingPauseLoop.window(pauseTime: 20.5, chunkStart: 20, chunkEnd: 40)
    #expect(atHead?.start == 0)
    #expect(atHead?.duration == 8)

    #expect(StemLivingPauseLoop.window(pauseTime: 1, chunkStart: 0, chunkEnd: 1)?.duration == nil)
  }

  @Test func sourceLevelLowersOnlyTheOriginalTrack() {
    let settings = AudioTapSettings()
    settings.update(volume: 0.8, isMuted: false, pan: 0)
    settings.setSourceLevel(0.25)
    #expect(abs(settings.gains.left - 0.2) < 0.001)
    #expect(abs(settings.channelGains.left - 0.8) < 0.001)
    settings.setSourceLevel(.nan)
    #expect(abs(settings.gains.left - 0.8) < 0.001)
  }
}
