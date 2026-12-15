import Foundation
import Observation
import Testing
@testable import ArkServer

/// アプリのアップデート（#109: @Observable）．設定のスイッチの didSet と，画面への通知が働くことを確かめる．
@MainActor
struct AppUpdaterObservationTests {
  private final class ChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var changed = false
    var isChanged: Bool { lock.withLock { changed } }
    func markChanged() { lock.withLock { changed = true } }
  }

  @Test("自動確認のスイッチを変えると，画面へ通知され，didSet で保存される")
  func automaticCheckSwitchNotifiesAndIsSaved() throws {
    let suite = "AppUpdaterObservationTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    let updater = AppUpdater(defaults: defaults, version: "1.0.0", build: "1", presentsWindows: false)
    let initial = updater.automaticallyChecks

    let flag = ChangeFlag()
    withObservationTracking { _ = updater.automaticallyChecks } onChange: { flag.markChanged() }
    updater.automaticallyChecks = !initial

    #expect(flag.isChanged)
    #expect(defaults.bool(forKey: AppUpdater.automaticKey) == !initial)
  }

  @Test("状態を読む画面（アップデートのボタン）は，スイッチの変更では描き直さない")
  func stateReadersAreNotNotifiedBySwitchChanges() throws {
    let suite = "AppUpdaterObservationTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    let updater = AppUpdater(defaults: defaults, version: "1.0.0", build: "1", presentsWindows: false)

    let flag = ChangeFlag()
    withObservationTracking {
      _ = updater.state
      _ = updater.availableRelease
    } onChange: {
      flag.markChanged()
    }
    updater.automaticallyChecks.toggle()
    #expect(!flag.isChanged)
  }
}
