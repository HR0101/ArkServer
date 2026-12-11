import Combine
import Foundation
import Observation
import SwiftUI
import Testing
@testable import ArkServer

/// 進捗の状態クラスを `@Observable` に移した（#109）あとも，値が変わると，読んでいる側へ通知が届くこと．
@MainActor
struct LibraryOperationStatusObservationTests {
  /// `read` で読んだ項目が，`change` で変わったときに，通知が 1 回届くかを調べる．
  private func notifies<T>(_ object: T, reading read: (T) -> Void, change: (T) -> Void) -> Bool {
    var fired = false
    withObservationTracking({ read(object) }, onChange: { fired = true })
    change(object)
    return fired
  }

  @Test func everyDuplicateCheckPropertyNotifiesWhenChanged() {
    let status = DuplicateCheckStatus()
    #expect(notifies(status, reading: { _ = $0.isAutoChecking }, change: { $0.isAutoChecking = true }))
    #expect(notifies(status, reading: { _ = $0.currentAlbumName }, change: { $0.currentAlbumName = "旅行" }))
    #expect(notifies(status, reading: { _ = $0.progress }, change: { $0.progress = 0.5 }))
    #expect(notifies(status, reading: { _ = $0.statusMessage }, change: { $0.statusMessage = "確認中" }))
    #expect(notifies(status, reading: { _ = $0.checkedAlbums }, change: { $0.checkedAlbums = [Album(id: UUID(), name: "a", videoIDs: [], type: .video)] }))
    #expect(notifies(status, reading: { _ = $0.uncheckedAlbums }, change: { $0.uncheckedAlbums = [Album(id: UUID(), name: "b", videoIDs: [], type: .video)] }))
  }

  @Test func everyLinkedFolderScanPropertyNotifiesWhenChanged() {
    let status = LinkedFolderScanStatus()
    #expect(notifies(status, reading: { _ = $0.isScanning }, change: { $0.isScanning = true }))
    #expect(notifies(status, reading: { _ = $0.processedCount }, change: { $0.processedCount = 3 }))
    #expect(notifies(status, reading: { _ = $0.totalCount }, change: { $0.totalCount = 9 }))
    #expect(notifies(status, reading: { _ = $0.currentFolderName }, change: { $0.currentFolderName = "写真" }))
    #expect(notifies(status, reading: { _ = $0.processedItemsInCurrentFolder }, change: { $0.processedItemsInCurrentFolder = 4 }))
    #expect(notifies(status, reading: { _ = $0.statusMessage }, change: { $0.statusMessage = "完了" }))
  }

  @Test func changingAnUnreadPropertyDoesNotNotify() {
    // 読んでいない項目が変わっても，通知が来ない（無駄な再描画が減る，という @Observable の利点）．
    let status = DuplicateCheckStatus()
    #expect(!notifies(status, reading: { _ = $0.progress }, change: { $0.statusMessage = "別の項目" }))
  }

  /// 画面（SwiftUI）が，`@Observable` の変化で描き直されること．画面に出さずに，描画用のレンダラーで確かめる．
  private struct Probe: View {
    let status: DuplicateCheckStatus
    var body: some View { Text(status.statusMessage).frame(width: 200, height: 30) }
  }

  @Test func swiftUIViewInvalidatesWhenTheObservedPropertyChanges() async throws {
    let status = DuplicateCheckStatus()
    let renderer = ImageRenderer(content: Probe(status: status))
    _ = renderer.cgImage   // 1 回描いて，読んだ項目を追跡させる

    var invalidated = false
    let cancellable = renderer.objectWillChange.sink { invalidated = true }
    status.statusMessage = "更新された"

    let deadline = Date().addingTimeInterval(5)
    while !invalidated && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
    withExtendedLifetime(cancellable) {}
    #expect(invalidated, "追跡している項目が変わると，画面が描き直しの対象になる")
  }
}
