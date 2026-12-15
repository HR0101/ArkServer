import Combine
import Foundation
import Observation
import Testing
@testable import ArkServer

/// `@Published` の購読（`$値.sink`）の置き換え（#109）．
/// 見張り始めに 1 回呼ぶこと，書き換わったあとの値で呼ぶこと，何度でも呼ぶこと，捨てたら止まることを確かめる．
@MainActor
@Suite(.serialized)
struct ObservationChangeWatcherTests {
  @MainActor
  @Observable
  fileprivate final class Model {
    var value = 0
    var other = ""
  }

  @MainActor
  private final class Calls {
    var seen: [Int] = []
  }

  private func waitUntil(_ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(2)
    while Date() < deadline {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
  }

  /// 待っている呼び出しを流し切る。
  private func drain() async {
    for _ in 0..<10 { await Task.yield() }
    try? await Task.sleep(for: .milliseconds(50))
  }

  @Test("見張り始めに 1 回，今の値で呼ぶ（@Published の購読と同じ）")
  func callsOnceAtStart() async {
    let model = Model()
    model.value = 7
    let calls = Calls()
    let watcher = ObservationChangeWatcher.watch { _ = model.value } onChange: { calls.seen.append(model.value) }
    defer { watcher.cancel() }

    #expect(await waitUntil { calls.seen == [7] })
  }

  @Test("変わるたびに，書き換わったあとの値で呼ぶ（2 回目以降も見張り直す）")
  func callsAfterEachChangeWithTheNewValue() async {
    let model = Model()
    let calls = Calls()
    let watcher = ObservationChangeWatcher.watch { _ = model.value } onChange: { calls.seen.append(model.value) }
    defer { watcher.cancel() }
    #expect(await waitUntil { calls.seen == [0] })

    model.value = 1
    #expect(await waitUntil { calls.seen == [0, 1] }, "通知は書き換えの直前に届くが，呼ぶのは書き換わったあと")
    model.value = 2
    #expect(await waitUntil { calls.seen == [0, 1, 2] })
  }

  @Test("読んでいない値が変わっても呼ばない")
  func ignoresUnreadProperties() async {
    let model = Model()
    let calls = Calls()
    let watcher = ObservationChangeWatcher.watch { _ = model.value } onChange: { calls.seen.append(model.value) }
    defer { watcher.cancel() }
    #expect(await waitUntil { calls.seen == [0] })

    model.other = "変更"
    await drain()
    #expect(calls.seen == [0])
  }

  @Test("捨てたら，そのあとの変更では呼ばない（待っている呼び出しも走らせない）")
  func stopsWhenCancelled() async {
    let model = Model()
    let calls = Calls()
    var observers = Set<AnyCancellable>()
    ObservationChangeWatcher.watch { _ = model.value } onChange: { calls.seen.append(model.value) }
      .store(in: &observers)
    #expect(await waitUntil { calls.seen == [0] })

    model.value = 1          // 呼び出しが待ちに入る
    observers.removeAll()    // その直後に捨てる
    model.value = 2
    await drain()
    #expect(calls.seen == [0], "捨てたあとは，待っていた分も含めて呼ばない")
  }

  @Test("始める前に捨てれば，最初の 1 回も呼ばない")
  func cancellingBeforeTheFirstCallSkipsIt() async {
    let model = Model()
    let calls = Calls()
    let watcher = ObservationChangeWatcher.watch { _ = model.value } onChange: { calls.seen.append(model.value) }
    watcher.cancel()
    await drain()
    #expect(calls.seen.isEmpty)
  }
}

/// 通常再生の設定（#109: @Observable）．保存と，画面への通知が変わらないことを確かめる．
@MainActor
@Suite(.serialized)
struct PlaybackSettingsObservationTests {
  private final class ChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var changed = false
    var isChanged: Bool { lock.withLock { changed } }
    func markChanged() { lock.withLock { changed = true } }
  }

  /// 実際の UserDefaults を使うので，触ったキーを元に戻す。
  private func withRestoredDefaults(_ body: () -> Void) {
    let keys = ["playback.autoPlayNext", "playback.repeatMode", "playback.shuffle", "playback.rate"]
    let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
    defer {
      for (key, value) in zip(keys, saved) {
        if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
      }
    }
    body()
  }

  @Test("変えた設定は保存され，次に作ったときに読み戻される（didSet が働く）")
  func changesArePersisted() {
    withRestoredDefaults {
      let settings = PlaybackSettings()
      settings.autoPlayNext = false
      settings.repeatMode = .one
      settings.isShuffleEnabled = true
      settings.rate = 1.5

      let reloaded = PlaybackSettings()
      #expect(reloaded.autoPlayNext == false)
      #expect(reloaded.repeatMode == .one)
      #expect(reloaded.isShuffleEnabled == true)
      #expect(reloaded.rate == 1.5)
    }
  }

  @Test("速度を読んでいる画面（状態のバッジ）には，速度の変更が通知される")
  func rateChangesNotify() {
    withRestoredDefaults {
      let settings = PlaybackSettings()
      settings.rate = 1.0
      let flag = ChangeFlag()
      withObservationTracking {
        _ = settings.rate
        _ = settings.repeatMode
        _ = settings.isShuffleEnabled
      } onChange: {
        flag.markChanged()
      }
      settings.stepRate(by: 1)
      #expect(flag.isChanged)
      #expect(settings.rate == 1.25)
    }
  }
}
