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

  @Test("最初は再生中を流し，止まったままなら猶予のあとで一時停止を流す．その後は変わったときに流す")
  func streamsChangesOfARealPlayer() async throws {
    let player = AVPlayer()
    let received = Received()
    let task = Task { @MainActor in
      for await value in PlaybackActivityMonitor.activity(of: [player], inactiveGrace: .milliseconds(100)) {
        received.values.append(value)
      }
    }
    defer { task.cancel() }

    #expect(await waitUntil { received.values == [true, false] }, "作っただけのプレイヤーは，猶予のあとで一時停止")

    // 項目が無くても play() で「再生しようとしている」状態になる。
    player.play()
    #expect(await waitUntil { received.values == [true, false, true] })

    player.pause()
    #expect(await waitUntil { received.values == [true, false, true, false] })
  }

  @Test("短い一時停止（同時再生の揃え直しなど）は知らせず，猶予を過ぎた一時停止だけ知らせる")
  func briefPausesAreNotReported() async throws {
    let player = AVPlayer()
    let received = Received()
    let task = Task { @MainActor in
      for await value in PlaybackActivityMonitor.activity(of: [player], inactiveGrace: .milliseconds(400)) {
        received.values.append(value)
      }
    }
    defer { task.cancel() }

    // 開いた直後の準備のように，最初は止まっていても，猶予のうちに走り出せば一時停止は知らせない。
    try await Task.sleep(for: .milliseconds(100))
    player.play()
    try await Task.sleep(for: .milliseconds(600))
    #expect(received.values == [true], "開いた直後の準備の停止は知らせない")

    // 揃え直しのように，止めてすぐ走らせる。
    player.pause()
    try await Task.sleep(for: .milliseconds(50))
    player.play()
    try await Task.sleep(for: .milliseconds(600))
    #expect(received.values == [true], "猶予より短い一時停止は知らせない")

    // 本当に止めたときは，猶予のあとで知らせる。
    player.pause()
    try await Task.sleep(for: .milliseconds(100))
    #expect(received.values == [true], "猶予のあいだはまだ知らせない")
    #expect(await waitUntil { received.values == [true, false] })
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
