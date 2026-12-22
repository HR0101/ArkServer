import Foundation
import IOKit.pwr_mgt
import Testing
@testable import ArkServer

/// サーバーの稼働中のスリープ防止（電源につながっている間だけ）．
@MainActor
@Suite(.serialized)
struct ServerSleepGuardTests {
  /// 電源の代わり．つなぎ替えと，見張りの開始・終了を記録する．
  @MainActor
  private final class FakePower {
    var onAC: Bool
    var onChange: (@MainActor () -> Void)?
    var observing = 0

    init(onAC: Bool) { self.onAC = onAC }

    func makeGuard() -> ServerSleepGuard {
      ServerSleepGuard(
        isOnACPower: { self.onAC },
        observePowerSource: { onChange in
          self.onChange = onChange
          self.observing += 1
          return PowerSourceObservation { self.observing -= 1 }
        }
      )
    }

    func switchTo(onAC: Bool) {
      self.onAC = onAC
      onChange?()
    }
  }

  /// このプロセスが，いま macOS に出しているスリープ防止の種類（理由が一致するものだけ）．
  private func assertionTypes(reason: String) -> [String] {
    var raw: Unmanaged<CFDictionary>?
    guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess,
          let all = raw?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
    let mine = all[NSNumber(value: ProcessInfo.processInfo.processIdentifier)] ?? []
    return mine.filter { $0[kIOPMAssertionNameKey] as? String == reason }
      .compactMap { $0[kIOPMAssertionTypeKey] as? String }
  }

  @Test("電源につながっていれば，稼働中だけ止める")
  func blocksOnlyWhileRunningOnAC() {
    let power = FakePower(onAC: true)
    let sleepGuard = power.makeGuard()
    #expect(!sleepGuard.isBlockingSleep)

    sleepGuard.setServerRunning(true)
    sleepGuard.setServerRunning(true)
    #expect(sleepGuard.isBlockingSleep)
    #expect(power.observing == 1)

    sleepGuard.setServerRunning(false)
    #expect(!sleepGuard.isBlockingSleep)
    #expect(power.observing == 0)
  }

  @Test("稼働中に電源を抜き差しすると，止めるかどうかが切り替わる")
  func followsPowerSourceChanges() {
    let power = FakePower(onAC: false)
    let sleepGuard = power.makeGuard()
    sleepGuard.setServerRunning(true)
    #expect(!sleepGuard.isBlockingSleep)

    power.switchTo(onAC: true)
    #expect(sleepGuard.isBlockingSleep)
    power.switchTo(onAC: false)
    #expect(!sleepGuard.isBlockingSleep)
  }

  @Test("停止したあとに遅れて届いた通知では，止め直さない")
  func ignoresLateNotificationAfterStop() {
    let power = FakePower(onAC: true)
    let sleepGuard = power.makeGuard()
    sleepGuard.setServerRunning(true)
    sleepGuard.setServerRunning(false)
    power.switchTo(onAC: true)
    #expect(!sleepGuard.isBlockingSleep)
  }

  @Test("macOS には，システムのスリープ防止だけを出し，画面のスリープは止めない")
  func leavesDisplaySleepAlone() {
    let sleepGuard = FakePower(onAC: true).makeGuard()
    sleepGuard.setServerRunning(true)
    let types = assertionTypes(reason: "サーバーが稼働中です")
    #expect(!types.isEmpty)
    #expect(types.allSatisfy { $0.contains("System") && !$0.contains("Display") })
    sleepGuard.setServerRunning(false)
    #expect(assertionTypes(reason: "サーバーが稼働中です").isEmpty)
  }

  @Test("本物の電源の切り替わりを見張れる")
  func registersForRealPowerNotifications() {
    #expect(PowerSource.observeChanges {} != nil)
  }

  @Test("サーバーの開始・停止に，スリープ防止が追従する")
  func followsServerViewModel() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ServerSleepGuardTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = LibraryViewModel(storageEnvironment: LibraryStorageEnvironment(
      moviesDirectory: { root.appendingPathComponent("Movies", isDirectory: true) },
      downloadsDirectory: { root.appendingPathComponent("Downloads", isDirectory: true) },
      createDirectory: { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
    ))
    let app = AppViewModel(dataManager: library, playbackCoordinator: PlaybackCoordinator(), appSettings: AppSettings())
    let server = app.webServerManager

    server.serverStartTime = Date()
    #expect(server.sleepGuard.isBlockingSleep == PowerSource.isOnACPower())
    server.serverStartTime = nil
    #expect(!server.sleepGuard.isBlockingSleep)
  }
}
