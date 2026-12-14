import Foundation
import Observation
import Testing
@testable import ArkServer

/// 下描き整理画面の ViewModel（#109）。
/// `@Observable` に移したあとも，`didSet` による選択の同期と，画面への変更の通知が働くことを確かめる。
/// 実際のライブラリには触れず，一時フォルダに作ったライブラリだけを使う。
@MainActor
struct SketchCleanupViewModelTests {
  /// 走査が終わるのを待つ上限（秒）。
  private let waitLimitSeconds = 5.0
  /// 走査の終了を確かめる間隔（ミリ秒）。
  private let pollIntervalMilliseconds = 20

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

  private func makeLibrary() -> LibraryViewModel {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("SketchCleanupViewModelTests-\(UUID().uuidString)", isDirectory: true)
    return LibraryViewModel(storageEnvironment: LibraryStorageEnvironment(
      moviesDirectory: { root.appendingPathComponent("Movies", isDirectory: true) },
      downloadsDirectory: { root.appendingPathComponent("Downloads", isDirectory: true) },
      createDirectory: { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
    ))
  }

  @Test("初期状態は，走査前で，候補も選択も空")
  func startsEmpty() {
    let viewModel = SketchCleanupViewModel()

    #expect(!viewModel.isScanning)
    #expect(viewModel.candidates.isEmpty)
    #expect(viewModel.visibleCandidates.isEmpty)
    #expect(viewModel.selectedIDs.isEmpty)
    #expect(viewModel.progress == 0)
    #expect(viewModel.kindFilter == .all)
  }

  @Test("選択の切り替えと解除ができる")
  func togglesSelection() {
    let viewModel = SketchCleanupViewModel()
    let id = UUID()

    viewModel.toggle(id)
    #expect(viewModel.selectedIDs == [id])

    viewModel.toggle(id)
    #expect(viewModel.selectedIDs.isEmpty)

    viewModel.toggle(id)
    viewModel.deselectAll()
    #expect(viewModel.selectedIDs.isEmpty)
  }

  @Test("きびしさを動かすと，見えている候補に合わせて選択が同期される（didSet が働く）")
  func thresholdChangeSyncsSelection() {
    let viewModel = SketchCleanupViewModel()
    viewModel.toggle(UUID())
    #expect(viewModel.selectedIDs.count == 1)

    // 候補が 1 つも無いので，見えている候補は空。同期されると選択も空になる。
    viewModel.threshold = 0.8

    #expect(viewModel.threshold == 0.8)
    #expect(viewModel.selectedIDs.isEmpty)
  }

  @Test("種類の絞り込みを変えると，選択が同期される（didSet が働く）")
  func kindFilterChangeSyncsSelection() {
    let viewModel = SketchCleanupViewModel()
    viewModel.toggle(UUID())

    viewModel.kindFilter = .lineArt

    #expect(viewModel.kindFilter == .lineArt)
    #expect(viewModel.selectedIDs.isEmpty)
  }

  @Test("選択を読んでいる画面には，変更が通知される")
  func notifiesObserversWhenSelectionChanges() {
    let viewModel = SketchCleanupViewModel()
    let flag = ChangeFlag()

    // 画面（body）が選択数を読んだときと同じ形で，変更の通知を登録する。
    withObservationTracking {
      _ = viewModel.selectedIDs.count
    } onChange: {
      flag.markChanged()
    }

    viewModel.toggle(UUID())

    #expect(flag.isChanged)
  }

  @Test("きびしさを読んでいる画面には，変更が通知される")
  func notifiesObserversWhenThresholdChanges() {
    let viewModel = SketchCleanupViewModel()
    let flag = ChangeFlag()

    withObservationTracking {
      _ = viewModel.threshold
    } onChange: {
      flag.markChanged()
    }

    viewModel.threshold = 0.7

    #expect(flag.isChanged)
  }

  @Test("写真が無いライブラリを走査すると，すぐ終わり，件数は 0 のまま")
  func scanOfEmptyItemsFinishes() async throws {
    let viewModel = SketchCleanupViewModel()

    viewModel.scan(items: [], dataManager: makeLibrary())

    let deadline = Date().addingTimeInterval(waitLimitSeconds)
    while Date() < deadline, viewModel.isScanning {
      try await Task.sleep(for: .milliseconds(pollIntervalMilliseconds))
    }

    #expect(!viewModel.isScanning)
    #expect(viewModel.totalCount == 0)
    #expect(viewModel.scannedCount == 0)
    #expect(viewModel.candidates.isEmpty)
    #expect(viewModel.unreadableCount == 0)
  }
}
