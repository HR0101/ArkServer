import AVFoundation
import Testing
@testable import ArkServer

/// プレイヤーの再生状態の見張り（#110 の再生モードの段階 3）．
@MainActor
struct PlaybackActivityMonitorTests {
  @Test("1 つでも一時停止していなければ再生中．読み込み待ちも再生中に含める")
  func aggregation() {
    #expect(!PlaybackActivityMonitor.isActive([]))
    #expect(!PlaybackActivityMonitor.isActive([.paused, .paused]))
    #expect(PlaybackActivityMonitor.isActive([.paused, .playing]))
    #expect(PlaybackActivityMonitor.isActive([.waitingToPlayAtSpecifiedRate]))
  }

  @Test("最初に今の状態を流し，再生・一時停止で変わったときに流す")
  func streamsChangesOfARealPlayer() async throws {
    let player = AVPlayer()
    let received = Received()
    let task = Task { @MainActor in
      for await value in PlaybackActivityMonitor.activity(of: [player]) { received.values.append(value) }
    }
    defer { task.cancel() }

    #expect(await waitUntil { received.values == [false] }, "作っただけのプレイヤーは一時停止")

    // 項目が無くても play() で「再生しようとしている」状態になる。
    player.play()
    #expect(await waitUntil { received.values == [false, true] })

    player.pause()
    #expect(await waitUntil { received.values == [false, true, false] })
  }

  @MainActor
  private final class Received {
    var values: [Bool] = []
  }

  /// 条件が満たされるまで，長くても 2 秒待つ。
  private func waitUntil(_ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(2)
    while Date() < deadline {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
  }
}
