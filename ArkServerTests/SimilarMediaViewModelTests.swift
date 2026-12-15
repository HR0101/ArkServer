import CoreGraphics
import Foundation
import ImageIO
import Observation
import Testing
import UniformTypeIdentifiers
@testable import ArkServer

/// 似ているものを探す画面の ViewModel（#109）。
/// `@Observable` に移したあとも，走査・グループ化・選択の操作，`didSet` による組み直し，
/// 画面への変更の通知が働くことを確かめる。実際のライブラリには触れず，一時フォルダだけを使う。
@MainActor
struct SimilarMediaViewModelTests {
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
      .appendingPathComponent("SimilarMediaViewModelTests-\(UUID().uuidString)", isDirectory: true)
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

  /// 左右で明るさが変わる画像（dHash が全部同じ値にならないように，横方向に濃淡をつける）を書き出す。
  private func writeGradientPNG(to url: URL) throws {
    let width = 64, height = 64
    let context = try #require(CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
    ))
    for x in 0..<width {
      let level = CGFloat((x * 37) % width) / CGFloat(width)
      context.setFillColor(gray: level, alpha: 1)
      context.fill(CGRect(x: x, y: 0, width: 1, height: height))
    }
    let image = try #require(context.makeImage())
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
  }

  private func makePhoto(at url: URL) -> VideoItem {
    VideoItem(
      id: UUID(), originalFilename: url.lastPathComponent, internalFilename: "", duration: 0,
      importDate: Date(timeIntervalSince1970: 1_700_000_000), creationDate: nil, fileHash: "hash-\(url.lastPathComponent)",
      mediaType: .photo, externalFilePath: url.path
    )
  }

  private func waitForScan(_ viewModel: SimilarMediaViewModel) async throws {
    let deadline = Date().addingTimeInterval(waitLimitSeconds)
    while Date() < deadline, viewModel.isScanning {
      try await Task.sleep(for: .milliseconds(pollIntervalMilliseconds))
    }
  }

  @Test("初期状態は，走査前で，グループも選択も空")
  func startsEmpty() {
    let viewModel = SimilarMediaViewModel()

    #expect(!viewModel.isScanning)
    #expect(viewModel.groups.isEmpty)
    #expect(viewModel.selectedIDs.isEmpty)
    #expect(viewModel.selectedItems.isEmpty)
    #expect(viewModel.progress == 0)
    #expect(viewModel.maxDistance == 5)
  }

  @Test("何も無いライブラリを走査すると，すぐ終わり，件数は 0 のまま")
  func scanOfEmptyItemsFinishes() async throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let viewModel = SimilarMediaViewModel()

    viewModel.scan(items: [], dataManager: makeLibrary(root))
    try await waitForScan(viewModel)

    #expect(!viewModel.isScanning)
    #expect(viewModel.totalCount == 0)
    #expect(viewModel.groups.isEmpty)
    #expect(viewModel.unreadableCount == 0)
  }

  @Test("同じ写真 2 枚は 1 つのグループになり，残す 1 件を選び直せ，選択を切り替えられる")
  func identicalPhotosFormAGroupAndSelectionWorks() async throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let firstURL = root.appendingPathComponent("a.png")
    let secondURL = root.appendingPathComponent("b.png")
    try writeGradientPNG(to: firstURL)
    try writeGradientPNG(to: secondURL)
    let first = makePhoto(at: firstURL)
    let second = makePhoto(at: secondURL)

    let viewModel = SimilarMediaViewModel()
    viewModel.configure { _ in 1_000 }
    viewModel.scan(items: [first, second], dataManager: makeLibrary(root))
    try await waitForScan(viewModel)

    #expect(!viewModel.isScanning)
    #expect(viewModel.groups.count == 1)
    let group = try #require(viewModel.groups.first)
    #expect(Set(group.items.map(\.id)) == [first.id, second.id])
    #expect(viewModel.details(for: first) != nil, "画面が読む詳細（detailsByID）も入る")

    // 残す 1 件を選び直すと，もう一方が削除対象になる（groups の中を書き換えても画面へ届く）。
    let flag = ChangeFlag()
    withObservationTracking {
      _ = viewModel.groups
      _ = viewModel.selectedIDs
    } onChange: {
      flag.markChanged()
    }
    viewModel.setKeep(second.id, inGroupAt: 0)
    #expect(flag.isChanged)
    #expect(viewModel.groups[0].keepIDs.contains(second.id))
    #expect(!viewModel.selectedIDs.contains(second.id))

    viewModel.toggle(second.id, inGroupAt: 0)
    #expect(viewModel.selectedIDs.contains(second.id))
    viewModel.toggle(second.id, inGroupAt: 0)
    #expect(!viewModel.selectedIDs.contains(second.id))
  }

  @Test("近さのしきい値を動かすと，組み直され（didSet が働く），画面へ通知される")
  func maxDistanceChangeRebuildsGroupsAndNotifies() async throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let firstURL = root.appendingPathComponent("a.png")
    let secondURL = root.appendingPathComponent("b.png")
    try writeGradientPNG(to: firstURL)
    try writeGradientPNG(to: secondURL)

    let viewModel = SimilarMediaViewModel()
    viewModel.configure { _ in 1_000 }
    viewModel.scan(items: [makePhoto(at: firstURL), makePhoto(at: secondURL)], dataManager: makeLibrary(root))
    try await waitForScan(viewModel)
    #expect(viewModel.groups.count == 1)

    let flag = ChangeFlag()
    withObservationTracking {
      _ = viewModel.groups
      _ = viewModel.maxDistance
    } onChange: {
      flag.markChanged()
    }

    viewModel.maxDistance = 0

    #expect(flag.isChanged)
    #expect(viewModel.maxDistance == 0)
    #expect(viewModel.groups.count == 1, "まったく同じ画像なので，しきい値 0 でも同じグループのまま")
  }
}
