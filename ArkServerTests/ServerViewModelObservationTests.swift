import Foundation
import Observation
import Testing
@testable import ArkServer

/// サーバーの状態（#109: @Observable）．
/// `AppViewModel` が Combine で写していた「稼働中か」「URL」が，見張りに置き換えたあとも追従することを確かめる．
@MainActor
@Suite(.serialized)
struct ServerViewModelObservationTests {
  private final class ChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var changed = false
    var isChanged: Bool { lock.withLock { changed } }
    func markChanged() { lock.withLock { changed = true } }
  }

  private func makeAppViewModel(_ root: URL) -> AppViewModel {
    let library = LibraryViewModel(storageEnvironment: LibraryStorageEnvironment(
      moviesDirectory: { root.appendingPathComponent("Movies", isDirectory: true) },
      downloadsDirectory: { root.appendingPathComponent("Downloads", isDirectory: true) },
      createDirectory: { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
    ))
    return AppViewModel(dataManager: library, playbackCoordinator: PlaybackCoordinator(), appSettings: AppSettings())
  }

  private func waitUntil(_ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(2)
    while Date() < deadline {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
  }

  @Test("サーバーの開始・停止と URL に，アプリ全体の「稼働中か」「URL」が追従する")
  func appViewModelFollowsServerState() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ServerViewModelObservationTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let app = makeAppViewModel(root)
    let server = app.webServerManager
    defer { server.serverStartTime = nil }

    server.serverURL = "http://192.168.0.2:8080"
    server.serverStartTime = Date()
    #expect(await waitUntil { app.isServerRunning && app.currentServerURL == "http://192.168.0.2:8080" })

    server.serverStartTime = nil
    server.serverURL = nil
    #expect(await waitUntil { !app.isServerRunning && app.currentServerURL == nil })
  }

  @Test("稼働中の表示（状態の文言）を読む画面には通知され，アクセスログだけを読む画面には通知されない")
  func onlyReadValuesNotify() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ServerViewModelObservationTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let server = makeAppViewModel(root).webServerManager

    let status = ChangeFlag()
    withObservationTracking { _ = server.statusMessage } onChange: { status.markChanged() }
    let logs = ChangeFlag()
    withObservationTracking { _ = server.accessLogs } onChange: { logs.markChanged() }

    server.statusMessage = "稼働中"
    #expect(status.isChanged)
    #expect(!logs.isChanged)
  }
}
