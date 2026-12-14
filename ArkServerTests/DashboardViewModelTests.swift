import Foundation
import Observation
import Testing
@testable import ArkServer

/// ホームの CPU・メモリ監視の ViewModel（#109）。
/// `@Observable` に移したあとも，画面が値の更新を受け取れることを確かめる。
@MainActor
struct DashboardViewModelTests {
  /// 履歴の点の数（初期値と，更新後に保つ上限）。
  private let historyLength = 30
  /// タイマーが 1 回以上動くのを待つ上限（秒）。
  private let waitLimitSeconds = 6.0
  /// 変更の通知を確かめる間隔（ミリ秒）。
  private let pollIntervalMilliseconds = 100
  /// 監視を止めたあと，タイマーの周期（1 秒）より長く待つ時間（ミリ秒）。
  private let stoppedObservationWaitMilliseconds = 1_500

  /// onChange が呼ばれたかどうかを，Sendable な形で持つ箱。
  private final class ChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var changed = false

    var isChanged: Bool {
      lock.lock()
      defer { lock.unlock() }
      return changed
    }

    func markChanged() {
      lock.lock()
      changed = true
      lock.unlock()
    }
  }

  @Test("初期状態は，0 の履歴を 30 点持つ")
  func startsWithFlatHistory() {
    let viewModel = DashboardViewModel()
    defer { viewModel.stopMonitoring() }

    #expect(viewModel.cpuHistory.count == historyLength)
    #expect(viewModel.cpuHistory.allSatisfy { $0.value == 0 })
    #expect(viewModel.cpuUsage == 0)
    #expect(viewModel.memoryUsage == 0)
  }

  @Test("監視が動くと，値が更新され，履歴の点数は 30 のまま保たれる")
  func updatesStatsAndKeepsHistoryLength() async throws {
    let viewModel = DashboardViewModel()
    defer { viewModel.stopMonitoring() }
    let initialLastTime = viewModel.cpuHistory.last?.time ?? 0

    // 1 秒周期のタイマーが 1 回動くと，履歴の最後の時刻が進む。
    let deadline = Date().addingTimeInterval(waitLimitSeconds)
    while Date() < deadline, (viewModel.cpuHistory.last?.time ?? 0) == initialLastTime {
      try await Task.sleep(for: .milliseconds(pollIntervalMilliseconds))
    }

    #expect((viewModel.cpuHistory.last?.time ?? 0) > initialLastTime)
    #expect(viewModel.cpuHistory.count == historyLength)
    // メモリ使用率は，動いている Mac なら必ず 0 より大きい。
    #expect(viewModel.memoryUsage > 0)
  }

  @Test("履歴を読んでいる画面には，更新が通知される")
  func notifiesObserversWhenHistoryChanges() async throws {
    let viewModel = DashboardViewModel()
    defer { viewModel.stopMonitoring() }
    let flag = ChangeFlag()

    // 画面（body）が履歴を読んだときと同じ形で，変更の通知を登録する。
    withObservationTracking {
      _ = viewModel.cpuHistory
      _ = viewModel.memoryUsage
    } onChange: {
      flag.markChanged()
    }

    let deadline = Date().addingTimeInterval(waitLimitSeconds)
    while Date() < deadline, !flag.isChanged {
      try await Task.sleep(for: .milliseconds(pollIntervalMilliseconds))
    }

    #expect(flag.isChanged)
  }

  @Test("監視を止めると，それ以上更新されない")
  func stopsUpdatingAfterStopMonitoring() async throws {
    let viewModel = DashboardViewModel()
    viewModel.stopMonitoring()
    let lastTime = viewModel.cpuHistory.last?.time ?? 0

    // 止めたあとは，タイマーが動く間隔（1 秒）より長く待っても変わらない。
    try await Task.sleep(for: .milliseconds(stoppedObservationWaitMilliseconds))

    #expect((viewModel.cpuHistory.last?.time ?? 0) == lastTime)
  }
}
