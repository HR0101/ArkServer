import Foundation
import Testing
@testable import ArkServer

/// スペースキー長押しの判定（状態機械）の単体テスト．時間も AppKit も使わない．
struct HoldBoostStateMachineTests {
    private let boostRate = 2.0
    private let playing = HoldBoostPlaybackSnapshot(isReady: true, isPlaying: true, baseRate: 1.25)
    private let paused = HoldBoostPlaybackSnapshot(isReady: true, isPlaying: false, baseRate: 1.0)

    @Test func tapTogglesPlayPauseOnKeyUp() {
        var machine = HoldBoostStateMachine()
        #expect(machine.keyDown(isRepeat: false) == [.startTimer])
        #expect(machine.state == .pending)
        #expect(machine.keyUp() == [.cancelTimer, .togglePlayPause])
        #expect(machine.state == .idle)
    }

    @Test func longPressWhilePlayingBoostsAndRestoresRate() {
        var machine = HoldBoostStateMachine()
        _ = machine.keyDown(isRepeat: false)
        #expect(machine.thresholdElapsed(snapshot: playing, boostRate: boostRate) == [.beginBoost(rate: 2.0)])
        #expect(machine.state == .boosting(wasPlaying: true))
        // 長押しと判定した後の keyUp では，再生/一時停止を切り替えない．
        #expect(machine.keyUp() == [.endBoost(restoresPause: false)])
        #expect(machine.state == .idle)
    }

    @Test func longPressWhilePausedPlaysOnlyWhileHeld() {
        var machine = HoldBoostStateMachine()
        _ = machine.keyDown(isRepeat: false)
        #expect(machine.thresholdElapsed(snapshot: paused, boostRate: boostRate) == [.beginBoost(rate: 2.0)])
        #expect(machine.state == .boosting(wasPlaying: false))
        #expect(machine.keyUp() == [.endBoost(restoresPause: true)])
    }

    @Test func keyRepeatIsIgnored() {
        var machine = HoldBoostStateMachine()
        _ = machine.keyDown(isRepeat: false)
        #expect(machine.keyDown(isRepeat: true).isEmpty)
        #expect(machine.keyDown(isRepeat: true).isEmpty)
        #expect(machine.state == .pending)

        _ = machine.thresholdElapsed(snapshot: playing, boostRate: boostRate)
        #expect(machine.keyDown(isRepeat: true).isEmpty)
        #expect(machine.state == .boosting(wasPlaying: true))
    }

    @Test func notReadyIgnoresLongPressAndTreatsReleaseAsTap() {
        var machine = HoldBoostStateMachine()
        _ = machine.keyDown(isRepeat: false)
        let loading = HoldBoostPlaybackSnapshot(isReady: false, isPlaying: false, baseRate: 1.0)
        #expect(machine.thresholdElapsed(snapshot: loading, boostRate: boostRate).isEmpty)
        #expect(machine.state == .pending)
        #expect(machine.keyUp() == [.cancelTimer, .togglePlayPause])
    }

    @Test func baseRateAtOrAboveBoostKeepsSpeedAndSuppressesTap() {
        var machine = HoldBoostStateMachine()
        _ = machine.keyDown(isRepeat: false)
        let fast = HoldBoostPlaybackSnapshot(isReady: true, isPlaying: true, baseRate: 2.0)
        #expect(machine.thresholdElapsed(snapshot: fast, boostRate: boostRate).isEmpty)
        #expect(machine.state == .consumed)
        #expect(machine.keyUp().isEmpty)
        #expect(machine.state == .idle)
    }

    @Test func focusLostDuringBoostRestoresStateAndIgnoresLateKeyUp() {
        var machine = HoldBoostStateMachine()
        _ = machine.keyDown(isRepeat: false)
        _ = machine.thresholdElapsed(snapshot: paused, boostRate: boostRate)
        // アプリが非アクティブになった．長押し前は一時停止していたので一時停止へ戻す．
        #expect(machine.interrupt(.focusLost) == [.endBoost(restoresPause: true)])
        #expect(machine.state == .idle)
        #expect(machine.keyUp().isEmpty)
    }

    @Test func focusLostDuringPendingCancelsTimerWithoutToggling() {
        var machine = HoldBoostStateMachine()
        _ = machine.keyDown(isRepeat: false)
        #expect(machine.interrupt(.focusLost) == [.cancelTimer])
        #expect(machine.state == .idle)
        #expect(machine.keyUp().isEmpty)
    }

    @Test func externalPauseDuringBoostKeepsPausedAndSwallowsKeyUp() {
        var machine = HoldBoostStateMachine()
        _ = machine.keyDown(isRepeat: false)
        _ = machine.thresholdElapsed(snapshot: playing, boostRate: boostRate)
        #expect(machine.interrupt(.playbackPausedExternally) == [.endBoost(restoresPause: false)])
        #expect(machine.state == .consumed)
        #expect(machine.keyUp().isEmpty)
        #expect(machine.state == .idle)
    }

    @Test func mediaChangeDuringBoostEndsBoostWithoutTouchingPlayback() {
        var machine = HoldBoostStateMachine()
        _ = machine.keyDown(isRepeat: false)
        _ = machine.thresholdElapsed(snapshot: paused, boostRate: boostRate)
        #expect(machine.interrupt(.mediaChanged) == [.endBoost(restoresPause: false)])
        #expect(machine.keyUp().isEmpty)
    }

    @Test func mediaChangeDuringPendingKeepsWaiting() {
        var machine = HoldBoostStateMachine()
        _ = machine.keyDown(isRepeat: false)
        #expect(machine.interrupt(.mediaChanged).isEmpty)
        #expect(machine.interrupt(.playbackPausedExternally).isEmpty)
        #expect(machine.state == .pending)
    }

    @Test func pressingAgainWithoutKeyUpRestartsTimer() {
        var machine = HoldBoostStateMachine()
        _ = machine.keyDown(isRepeat: false)
        #expect(machine.keyDown(isRepeat: false) == [.cancelTimer, .startTimer])
        #expect(machine.state == .pending)
    }

    @Test func strayEventsInIdleDoNothing() {
        var machine = HoldBoostStateMachine()
        #expect(machine.keyUp().isEmpty)
        #expect(machine.thresholdElapsed(snapshot: playing, boostRate: boostRate).isEmpty)
        #expect(machine.interrupt(.focusLost).isEmpty)
        #expect(machine.state == .idle)
    }
}

/// スペースキーのイベントを長押し判定へ回すかどうかの単体テスト．
struct HoldBoostKeyFilterTests {
    private func input(
        phase: HoldBoostKeyFilter.Phase = .keyDown,
        keyCode: UInt16 = HoldBoostKeyFilter.spaceKeyCode,
        modifiers: Bool = false,
        isRepeat: Bool = false,
        textInput: Bool = false,
        markedText: Bool = false,
        available: Bool = true,
        tracking: Bool = false
    ) -> HoldBoostKeyFilter.Input {
        HoldBoostKeyFilter.Input(
            phase: phase,
            keyCode: keyCode,
            hasCommandControlOrOption: modifiers,
            isRepeat: isRepeat,
            isTextInputActive: textInput,
            hasMarkedText: markedText,
            isFeatureAvailable: available,
            isTrackingPress: tracking
        )
    }

    @Test func plainSpaceIsHandled() {
        #expect(HoldBoostKeyFilter.decide(input()) == .handle)
        #expect(HoldBoostKeyFilter.decide(input(phase: .keyUp, tracking: true)) == .handle)
    }

    @Test func otherKeysPassThrough() {
        let kKeyCode: UInt16 = 40
        #expect(HoldBoostKeyFilter.decide(input(keyCode: kKeyCode)) == .passThrough)
    }

    @Test func spaceWithModifiersPassesThrough() {
        // ⌥Space（閉じる）などは既存のショートカットへ任せる．
        #expect(HoldBoostKeyFilter.decide(input(modifiers: true)) == .passThrough)
    }

    @Test func keyRepeatIsSwallowedOnlyWhileTracking() {
        #expect(HoldBoostKeyFilter.decide(input(isRepeat: true, tracking: true)) == .swallow)
        #expect(HoldBoostKeyFilter.decide(input(isRepeat: true, tracking: false)) == .passThrough)
    }

    @Test func textInputPassesThrough() {
        #expect(HoldBoostKeyFilter.decide(input(textInput: true)) == .passThrough)
    }

    @Test func japaneseMarkedTextPassesThrough() {
        #expect(HoldBoostKeyFilter.decide(input(markedText: true)) == .passThrough)
    }

    @Test func unavailableFeaturePassesThrough() {
        #expect(HoldBoostKeyFilter.decide(input(available: false)) == .passThrough)
    }

    @Test func trackedKeyUpIsAlwaysHandled() {
        // 押している途中で修飾キーを押したり，フォーカスがテキスト欄へ移ったりしても，離したことは必ず受け取る．
        let keyUp = input(phase: .keyUp, modifiers: true, textInput: true, markedText: true, available: false, tracking: true)
        #expect(HoldBoostKeyFilter.decide(keyUp) == .handle)
        #expect(HoldBoostKeyFilter.decide(input(phase: .keyUp, tracking: false)) == .passThrough)
    }
}

/// 設定値の読み書きと丸めの単体テスト．
struct HoldBoostSettingsTests {
    private func makeSettings() throws -> (HoldBoostSettings, UserDefaults, String) {
        let suite = "HoldBoostSettingsTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (HoldBoostSettings(defaults: defaults), defaults, suite)
    }

    @Test func defaultsAreUsedWhenNothingIsStored() throws {
        let (settings, defaults, suite) = try makeSettings()
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(settings.isEnabled)
        #expect(settings.thresholdMilliseconds == 300)
        #expect(settings.threshold == .milliseconds(300))
        #expect(HoldBoostSettings.boostRate == 2.0)
    }

    @Test func outOfRangeValuesAreClamped() throws {
        let (settings, defaults, suite) = try makeSettings()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(100, forKey: HoldBoostSettings.Keys.thresholdMilliseconds)
        #expect(settings.thresholdMilliseconds == 200)
        #expect(HoldBoostSettings.clampedThreshold(10_000) == 800)
    }

    @Test func writesAreStoredClamped() throws {
        let (settings, defaults, suite) = try makeSettings()
        defer { defaults.removePersistentDomain(forName: suite) }
        settings.isEnabled = false
        settings.thresholdMilliseconds = 333
        #expect(!settings.isEnabled)
        #expect(defaults.integer(forKey: HoldBoostSettings.Keys.thresholdMilliseconds) == 350)
    }

    @Test func rateTextDropsTrailingZeros() {
        #expect(HoldBoostSettings.rateText(2.0) == "2")
        #expect(HoldBoostSettings.rateText(1.5) == "1.5")
        #expect(HoldBoostSettings.rateText(2.25) == "2.25")
    }
}
