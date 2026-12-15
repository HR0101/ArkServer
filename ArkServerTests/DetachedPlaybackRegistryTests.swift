import Foundation
import Observation
import Testing
@testable import ArkServer

/// 開いている独立再生ウィンドウの一覧（#109: @Observable）．
@MainActor
struct DetachedPlaybackRegistryTests {
  private final class ChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var changed = false
    var isChanged: Bool { lock.withLock { changed } }
    func markChanged() { lock.withLock { changed = true } }
  }

  @Test("開く・閉じるで，一覧を読んでいる側へ通知される")
  func registryChangesNotifyReaders() {
    let registry = DetachedPlaybackRegistry()
    let request = DetachedPlaybackRequest(id: UUID(), videoID: UUID(), title: "W", filePath: "/tmp/x.mp4", duration: 10, initialStartTime: nil)

    let opened = ChangeFlag()
    withObservationTracking { _ = registry.activeCount } onChange: { opened.markChanged() }
    registry.register(request)
    #expect(opened.isChanged)
    #expect(registry.activeCount == 1)

    let closed = ChangeFlag()
    withObservationTracking { _ = registry.activeWindows(forVideoID: request.videoID) } onChange: { closed.markChanged() }
    registry.unregister(windowID: request.id)
    #expect(closed.isChanged)
    #expect(registry.activeCount == 0)
  }
}
