import Foundation
import Observation
import Testing
@testable import ArkServer

/// 差分動画を探す画面の ViewModel（#109）。
/// `@Observable` に移したあとも，しきい値の `didSet` による組み直し，探し方の切り替え，
/// 走査の終了と，画面への変更の通知が働くことを確かめる。実際のライブラリには触れず，一時フォルダだけを使う。
@MainActor
struct VariantVideoViewModelTests {
  /// 走査が終わるのを待つ上限（秒）。
  private let waitLimitSeconds = 10.0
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

  private func makeRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("VariantVideoViewModelTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  private func makeLibrary(_ root: URL) -> LibraryViewModel {
    LibraryViewModel(storageEnvironment: LibraryStorageEnvironment(
      moviesDirectory: { root.appendingPathComponent("Movies", isDirectory: true) },
      downloadsDirectory: { root.appendingPathComponent("Downloads", isDirectory: true) },
      createDirectory: { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
    ))
  }

  private func waitForScan(_ viewModel: VariantVideoViewModel) async throws {
    let deadline = Date().addingTimeInterval(waitLimitSeconds)
    while Date() < deadline, viewModel.isScanning {
      try await Task.sleep(for: .milliseconds(pollIntervalMilliseconds))
    }
  }

  /// 読んだ項目のどれかが変わったら，flag に印を付ける（画面の body と同じ形の登録）。
  private func track(_ read: @escaping () -> Void) -> ChangeFlag {
    let flag = ChangeFlag()
    withObservationTracking(read) { flag.markChanged() }
    return flag
  }

  @Test("初期状態は，走査前で，グループも空．探し方は通常差分")
  func startsEmpty() {
    let viewModel = VariantVideoViewModel()

    #expect(!viewModel.isScanning)
    #expect(viewModel.scanPhase == .idle)
    #expect(viewModel.groups.isEmpty)
    #expect(viewModel.totalGroupedCount == 0)
    #expect(viewModel.progress == 0)
    #expect(viewModel.searchMode == .normal)
  }

  @Test("近さとタイトルの効きのしきい値を動かすと，組み直され（didSet が働く），画面へ通知される")
  func thresholdChangesRebuildGroupsAndNotify() {
    let viewModel = VariantVideoViewModel()

    let distanceFlag = track { _ = viewModel.groups }
    viewModel.maxAverageDistance = 6
    #expect(distanceFlag.isChanged, "組み直しで groups が書き直される")
    #expect(viewModel.maxAverageDistance == 6)

    let titleFlag = track { _ = viewModel.groups }
    viewModel.titleInfluence = 2
    #expect(titleFlag.isChanged)

    let partialFlag = track { _ = viewModel.groups }
    viewModel.minimumPartialDurationDifference = 8
    #expect(partialFlag.isChanged, "走査していなければ組み直す")
  }

  @Test("まだ一度も探していなければ，尺の許容差を変えても走査は始まらない")
  func durationToleranceDoesNotScanWithoutInput() {
    let viewModel = VariantVideoViewModel()
    viewModel.durationTolerance = 0.5
    #expect(viewModel.durationTolerance == 0.5)
    #expect(!viewModel.isScanning)
  }

  @Test("動画が無い一覧を探すとすぐ終わり，同じ顔ぶれをもう一度渡しても探し直さない")
  func emptyScanFinishesAndIsRemembered() async throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let library = makeLibrary(root)
    let viewModel = VariantVideoViewModel()

    viewModel.scan(items: [], dataManager: library)
    try await waitForScan(viewModel)
    #expect(!viewModel.isScanning)
    #expect(viewModel.groups.isEmpty)

    viewModel.scan(items: [], dataManager: library)
    #expect(!viewModel.isScanning, "探し終えた顔ぶれは，結果をそのまま見せる")
  }

  @Test("探し方を切り替えると画面へ通知され，前に渡した一覧で探し直す")
  func switchingSearchModeNotifiesAndRescans() async throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let viewModel = VariantVideoViewModel()
    viewModel.scan(items: [], dataManager: makeLibrary(root))
    try await waitForScan(viewModel)

    let flag = track { _ = viewModel.searchMode }
    viewModel.setSearchMode(.partial)
    #expect(flag.isChanged)
    #expect(viewModel.searchMode == .partial)
    try await waitForScan(viewModel)
    #expect(!viewModel.isScanning)
    #expect(viewModel.groups.isEmpty)
  }

  @Test("開くときに探し方を指定すると，その探し方に切り替わる")
  func initialSearchModeIsApplied() async throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let viewModel = VariantVideoViewModel()

    viewModel.scan(items: [], dataManager: makeLibrary(root), initialSearchMode: .partial)
    #expect(viewModel.searchMode == .partial)
    try await waitForScan(viewModel)
    #expect(!viewModel.isScanning)
  }
}
