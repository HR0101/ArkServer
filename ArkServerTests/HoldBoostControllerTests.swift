import Foundation
import Observation
import Testing
@testable import ArkServer

/// 時間を手で進められる時計．長押しの閾値をテストで確実に越えさせるために使う．
final class TestClock: Clock, @unchecked Sendable {
    struct Instant: InstantProtocol {
        var offset: Duration

        func advanced(by duration: Duration) -> Instant {
            Instant(offset: offset + duration)
        }

        func duration(to other: Instant) -> Duration {
            other.offset - offset
        }

        static func < (lhs: Instant, rhs: Instant) -> Bool {
            lhs.offset < rhs.offset
        }
    }

    private struct Sleeper {
        let id: UUID
        let deadline: Instant
        let continuation: CheckedContinuation<Void, Error>
    }

    private enum Registration {
        case resumeNow
        case cancelled
        case waiting
    }

    private let lock = NSLock()
    private var current = Instant(offset: .zero)
    private var sleepers: [Sleeper] = []

    var now: Instant { lock.withLock { current } }
    var minimumResolution: Duration { .zero }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let registration: Registration = lock.withLock {
                    if Task.isCancelled { return .cancelled }
                    if deadline <= current { return .resumeNow }
                    sleepers.append(Sleeper(id: id, deadline: deadline, continuation: continuation))
                    return .waiting
                }
                switch registration {
                case .resumeNow:
                    continuation.resume()
                case .cancelled:
                    continuation.resume(throwing: CancellationError())
                case .waiting:
                    break
                }
            }
        } onCancel: {
            let cancelled: CheckedContinuation<Void, Error>? = lock.withLock {
                guard let index = sleepers.firstIndex(where: { $0.id == id }) else { return nil }
                return sleepers.remove(at: index).continuation
            }
            cancelled?.resume(throwing: CancellationError())
        }
    }

    /// 時間を進め，期限を迎えた sleep を起こす．
    func advance(by duration: Duration) {
        let due: [CheckedContinuation<Void, Error>] = lock.withLock {
            current = current.advanced(by: duration)
            let now = current
            let ready = sleepers.filter { $0.deadline <= now }
            sleepers.removeAll { $0.deadline <= now }
            return ready.map(\.continuation)
        }
        due.forEach { $0.resume() }
    }
}

/// 再生側の偽物．呼ばれた操作を順に記録する．
@MainActor
final class FakeHoldBoostPlayer: HoldBoostPlayer {
    enum Call: Equatable {
        case toggle
        case begin(Double)
        case end(restoresPause: Bool)
    }

    var isReadyForHoldBoost = true
    var isPlayingForHoldBoost = true
    var baseRateForHoldBoost = 1.0
    private(set) var calls: [Call] = []

    func togglePlayPause() {
        calls.append(.toggle)
        isPlayingForHoldBoost.toggle()
    }

    func beginTemporaryRate(_ rate: Double) {
        calls.append(.begin(rate))
    }

    func endTemporaryRate(restoresPause: Bool) {
        calls.append(.end(restoresPause: restoresPause))
    }
}

@Suite(.serialized)
@MainActor
struct HoldBoostControllerTests {
    private let suite = "HoldBoostControllerTests-\(UUID().uuidString)"

    private struct Fixture {
        let controller: HoldBoostController
        let player: FakeHoldBoostPlayer
        let clock: TestClock
        let settings: HoldBoostSettings
        let announcements: AnnouncementLog
    }

    @MainActor
    final class AnnouncementLog {
        var messages: [String] = []
    }

    private func makeFixture() throws -> Fixture {
        let defaults = try #require(UserDefaults(suiteName: suite))
        let settings = HoldBoostSettings(defaults: defaults)
        let clock = TestClock()
        let log = AnnouncementLog()
        let controller = HoldBoostController(settings: settings, clock: clock) { log.messages.append($0) }
        let player = FakeHoldBoostPlayer()
        controller.player = player
        return Fixture(controller: controller, player: player, clock: clock, settings: settings, announcements: log)
    }

    private func cleanUp() {
        UserDefaults().removePersistentDomain(forName: suite)
    }

    /// タイマーの Task が sleep に入るのを待ってから時間を進め，起きた Task が走り終わるのを待つ．
    private func advance(_ clock: TestClock, by duration: Duration) async {
        await settle()
        clock.advance(by: duration)
        await settle()
    }

    private func settle() async {
        let yieldCount = 20
        for _ in 0..<yieldCount { await Task.yield() }
    }

    @Test func tapTogglesPlayback() async throws {
        defer { cleanUp() }
        let fixture = try makeFixture()
        fixture.controller.handleKeyDown(isRepeat: false)
        await advance(fixture.clock, by: .milliseconds(100))
        fixture.controller.handleKeyUp()
        #expect(fixture.player.calls == [.toggle])
        #expect(fixture.controller.activeBoostRate == nil)

        // 取り消したタイマーが後から発火しない．
        await advance(fixture.clock, by: .seconds(1))
        #expect(fixture.player.calls == [.toggle])
        #expect(fixture.controller.state == .idle)
    }

    @Test func longPressBoostsUntilRelease() async throws {
        defer { cleanUp() }
        let fixture = try makeFixture()
        fixture.player.baseRateForHoldBoost = 1.25
        fixture.controller.handleKeyDown(isRepeat: false)
        await advance(fixture.clock, by: .milliseconds(299))
        #expect(fixture.player.calls.isEmpty)

        await advance(fixture.clock, by: .milliseconds(1))
        #expect(fixture.player.calls == [.begin(2.0)])
        #expect(fixture.controller.activeBoostRate == 2.0)
        #expect(fixture.announcements.messages == ["2倍速で再生しています"])

        // キーリピートでは何も変わらない．
        fixture.controller.handleKeyDown(isRepeat: true)
        #expect(fixture.player.calls == [.begin(2.0)])

        fixture.controller.handleKeyUp()
        #expect(fixture.player.calls == [.begin(2.0), .end(restoresPause: false)])
        #expect(fixture.controller.activeBoostRate == nil)
        #expect(fixture.announcements.messages.last == "元の速度に戻りました")
    }

    /// 「2x ▶▶」の表示（HoldBoostIndicatorOverlay）は倍率だけを読む．@Observable に移しても，
    /// 長押しの始まりと終わりで表示へ通知されること（#109）．
    @Test func boostRateChangesNotifyTheIndicator() async throws {
        defer { cleanUp() }
        let fixture = try makeFixture()
        fixture.player.baseRateForHoldBoost = 1.0

        let started = ChangeFlag()
        withObservationTracking { _ = fixture.controller.activeBoostRate } onChange: { started.markChanged() }
        fixture.controller.handleKeyDown(isRepeat: false)
        await advance(fixture.clock, by: .milliseconds(300))
        #expect(fixture.controller.activeBoostRate == 2.0)
        #expect(started.isChanged, "長押しで速くなったら，表示へ通知される")

        let ended = ChangeFlag()
        withObservationTracking { _ = fixture.controller.activeBoostRate } onChange: { ended.markChanged() }
        fixture.controller.handleKeyUp()
        #expect(fixture.controller.activeBoostRate == nil)
        #expect(ended.isChanged, "離したら，表示へ通知される")
    }

    private final class ChangeFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var changed = false
        var isChanged: Bool { lock.withLock { changed } }
        func markChanged() { lock.withLock { changed = true } }
    }

    @Test func longPressWhilePausedReturnsToPause() async throws {
        defer { cleanUp() }
        let fixture = try makeFixture()
        fixture.player.isPlayingForHoldBoost = false
        fixture.controller.handleKeyDown(isRepeat: false)
        await advance(fixture.clock, by: .milliseconds(300))
        fixture.controller.handleKeyUp()
        #expect(fixture.player.calls == [.begin(2.0), .end(restoresPause: true)])
    }

    @Test func thresholdComesFromSettings() async throws {
        defer { cleanUp() }
        let fixture = try makeFixture()
        fixture.settings.thresholdMilliseconds = 500
        fixture.controller.handleKeyDown(isRepeat: false)
        await advance(fixture.clock, by: .milliseconds(300))
        #expect(fixture.player.calls.isEmpty)
        await advance(fixture.clock, by: .milliseconds(200))
        #expect(fixture.player.calls == [.begin(2.0)])
    }

    /// 選んでいる速度に掛け合わせず，どの速度からでも 2 倍速そのものへ切り替える（1倍→2倍，1.5倍→2倍）．
    @Test(arguments: [0.5, 1.0, 1.25, 1.5, 1.75])
    func longPressAlwaysUsesFixedDoubleSpeed(baseRate: Double) async throws {
        defer { cleanUp() }
        let fixture = try makeFixture()
        fixture.player.baseRateForHoldBoost = baseRate
        fixture.controller.handleKeyDown(isRepeat: false)
        await advance(fixture.clock, by: .milliseconds(300))
        #expect(fixture.player.calls == [.begin(2.0)])
        #expect(fixture.controller.activeBoostRate == 2.0)
        #expect(fixture.announcements.messages == ["2倍速で再生しています"])
        fixture.controller.handleKeyUp()
        #expect(fixture.player.calls == [.begin(2.0), .end(restoresPause: false)])
    }

    @Test func appDeactivationEndsBoostWithoutKeyUp() async throws {
        defer { cleanUp() }
        let fixture = try makeFixture()
        fixture.player.isPlayingForHoldBoost = false
        fixture.controller.handleKeyDown(isRepeat: false)
        await advance(fixture.clock, by: .milliseconds(300))
        // NSApplication.didResignActive などを受けた監視ビューがこれを呼ぶ．
        fixture.controller.interrupt(.focusLost)
        #expect(fixture.player.calls == [.begin(2.0), .end(restoresPause: true)])
        #expect(fixture.controller.activeBoostRate == nil)
        #expect(!fixture.controller.isTrackingPress)

        // 遅れて届いた keyUp では何もしない．
        fixture.controller.handleKeyUp()
        #expect(fixture.player.calls == [.begin(2.0), .end(restoresPause: true)])
    }

    @Test func appDeactivationBeforeThresholdCancelsTimer() async throws {
        defer { cleanUp() }
        let fixture = try makeFixture()
        fixture.controller.handleKeyDown(isRepeat: false)
        await advance(fixture.clock, by: .milliseconds(100))
        fixture.controller.interrupt(.focusLost)
        await advance(fixture.clock, by: .seconds(1))
        fixture.controller.handleKeyUp()
        #expect(fixture.player.calls.isEmpty)
    }

    @Test func notReadyTreatsReleaseAsTap() async throws {
        defer { cleanUp() }
        let fixture = try makeFixture()
        fixture.player.isReadyForHoldBoost = false
        fixture.controller.handleKeyDown(isRepeat: false)
        await advance(fixture.clock, by: .milliseconds(300))
        #expect(fixture.player.calls.isEmpty)
        fixture.controller.handleKeyUp()
        #expect(fixture.player.calls == [.toggle])
    }

    @Test func fastBaseRateKeepsSpeedAndDoesNotToggle() async throws {
        defer { cleanUp() }
        let fixture = try makeFixture()
        fixture.player.baseRateForHoldBoost = 2.0
        fixture.controller.handleKeyDown(isRepeat: false)
        await advance(fixture.clock, by: .milliseconds(300))
        fixture.controller.handleKeyUp()
        #expect(fixture.player.calls.isEmpty)
        #expect(fixture.announcements.messages.isEmpty)
    }

    @Test func externalPauseEndsBoostAndSwallowsRelease() async throws {
        defer { cleanUp() }
        let fixture = try makeFixture()
        fixture.controller.handleKeyDown(isRepeat: false)
        await advance(fixture.clock, by: .milliseconds(300))
        fixture.controller.interrupt(.playbackPausedExternally)
        fixture.controller.handleKeyUp()
        #expect(fixture.player.calls == [.begin(2.0), .end(restoresPause: false)])
    }

    @Test func resetClearsStateWithoutTouchingPlayer() async throws {
        defer { cleanUp() }
        let fixture = try makeFixture()
        fixture.controller.handleKeyDown(isRepeat: false)
        await advance(fixture.clock, by: .milliseconds(300))
        fixture.controller.reset()
        #expect(fixture.controller.activeBoostRate == nil)
        #expect(fixture.controller.state == .idle)
        #expect(fixture.player.calls == [.begin(2.0)])
    }
}
