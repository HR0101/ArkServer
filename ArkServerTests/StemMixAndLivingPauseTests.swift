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
}
