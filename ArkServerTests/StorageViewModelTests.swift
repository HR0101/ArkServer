import Foundation
import Testing
@testable import ArkServer

/// ストレージ管理画面の ViewModel(#107)。使用量の集計，リンク切れの整理，重複の検出と，その結果の表示を確かめる。
/// 実際のライブラリには触れず，一時フォルダに作ったライブラリだけを使う。
@MainActor
struct StorageViewModelTests {
  private func makeLibrary() -> (library: LibraryViewModel, root: URL) {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("StorageViewModelTests-\(UUID().uuidString)", isDirectory: true)
    let library = LibraryViewModel(storageEnvironment: LibraryStorageEnvironment(
      moviesDirectory: { root.appendingPathComponent("Movies", isDirectory: true) },
      downloadsDirectory: { root.appendingPathComponent("Downloads", isDirectory: true) },
      createDirectory: { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
    ))
    try? FileManager.default.createDirectory(at: library.downloadStorageURL, withIntermediateDirectories: true)
    return (library, root)
  }

  /// 保存先に実ファイルを置いた動画を作る(ライブラリへの登録は呼び出し側)。content が nil なら，ファイルは置かない(リンク切れ)。
  private func makeVideo(_ name: String, content: Data?, in library: LibraryViewModel) throws -> VideoItem {
    if let content {
      try content.write(to: library.videoStorageURL.appendingPathComponent(name))
    }
    return VideoItem(
      id: UUID(),
      originalFilename: name,
      internalFilename: name,
      duration: 10,
      importDate: Date(),
      creationDate: nil,
      fileHash: ""
    )
  }

  private func bytes(_ count: Int, fill: UInt8 = 0x41) -> Data { Data(repeating: fill, count: count) }

  /// 条件が満たされるまで待つ(非同期の集計・整理の完了を待つため)。
  private func waitUntil(timeout: Duration = .seconds(10), _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
  }

  // MARK: - 使用量

  @Test func usageSumsEachFolderAndLeavesOutSymbolicLinks() async throws {
    let (library, root) = makeLibrary()
    defer { try? FileManager.default.removeItem(at: root) }
    try bytes(100).write(to: library.videoStorageURL.appendingPathComponent("a.mp4"))
    try bytes(200).write(to: library.videoStorageURL.appendingPathComponent("b.mp4"))
    try bytes(50).write(to: library.proxyStorageURL.appendingPathComponent("a_540p.mp4"))
    try bytes(25).write(to: library.downloadStorageURL.appendingPathComponent("d.mp4"))
    // 別の場所の大きなファイルへのリンクは，容量に数えない(二重に数えない)
    let outside = root.appendingPathComponent("outside.bin")
    try bytes(1000).write(to: outside)
    try FileManager.default.createSymbolicLink(
      at: library.videoStorageURL.appendingPathComponent("link.mp4"), withDestinationURL: outside
    )

    let viewModel = StorageViewModel(libraryViewModel: library)
    #expect(viewModel.usage == .zero)
    viewModel.refreshUsage()
    #expect(await waitUntil { viewModel.usage != .zero })

    #expect(viewModel.usage.videosSize == 300)
    #expect(viewModel.usage.proxiesSize == 50)
    #expect(viewModel.usage.downloadsSize == 25)
    // アプリ全体は，動画と変換済みの分を含む(ライブラリの JSON なども入るので，それ以上)
    #expect(viewModel.usage.appTotalSize >= 350)
  }

  @Test func usageOfAnEmptyLibraryHasNoMediaOrProxies() async throws {
    let (library, root) = makeLibrary()
    defer { try? FileManager.default.removeItem(at: root) }
    let viewModel = StorageViewModel(libraryViewModel: library)
    viewModel.refreshUsage()
    // 何も無くても，集計が終わって例外なく戻る(0 のまま)
    try await Task.sleep(for: .milliseconds(300))
    #expect(viewModel.usage.videosSize == 0)
    #expect(viewModel.usage.proxiesSize == 0)
    #expect(viewModel.usage.downloadsSize == 0)
  }

  // MARK: - リンク切れの整理

  @Test func cleanupRemovesOnlyMediaWhoseFileIsGone() async throws {
    let (library, root) = makeLibrary()
    defer { try? FileManager.default.removeItem(at: root) }
    let present = try makeVideo("present.mp4", content: bytes(10), in: library)
    let missing = try makeVideo("missing.mp4", content: nil, in: library)
    library.videos = [present, missing]
    library.albums = [Album(id: UUID(), name: "アルバム", videoIDs: [present.id, missing.id], type: .video)]

    let viewModel = StorageViewModel(libraryViewModel: library)
    viewModel.cleanupMissingFiles()

    #expect(library.videos.map(\.id) == [present.id])
    #expect(library.albums[0].videoIDs == [present.id])
    #expect(viewModel.optimizationMessage == "ファイルが見つからないメディアを 1 件削除しました．")
    #expect(viewModel.isOptimizing)
    // 表示は 3 秒後に消え，使用量を取り直す
    #expect(await waitUntil { !viewModel.isOptimizing })
    // 実ファイルがあるものには触れていない
    #expect(FileManager.default.fileExists(atPath: library.videoStorageURL.appendingPathComponent("present.mp4").path))
  }

  @Test func cleanupWithNothingMissingRemovesNothing() throws {
    let (library, root) = makeLibrary()
    defer { try? FileManager.default.removeItem(at: root) }
    let present = try makeVideo("present.mp4", content: bytes(10), in: library)
    library.videos = [present]
    library.albums = [Album(id: UUID(), name: "アルバム", videoIDs: [present.id], type: .video)]

    let viewModel = StorageViewModel(libraryViewModel: library)
    viewModel.cleanupMissingFiles()

    #expect(library.videos.count == 1)
    #expect(viewModel.optimizationMessage == "ファイルが見つからないメディアを 0 件削除しました．")
  }

  // MARK: - 重複の検出

  @Test func duplicatesInTheSameAlbumGoToTheTrashAndTheResultIsShown() async throws {
    let (library, root) = makeLibrary()
    defer { try? FileManager.default.removeItem(at: root) }
    let first = try makeVideo("first.mp4", content: bytes(64), in: library)
    let copy = try makeVideo("copy.mp4", content: bytes(64), in: library)
    let different = try makeVideo("different.mp4", content: bytes(64, fill: 0x42), in: library)
    library.videos = [first, copy, different]
    library.albums = [Album(id: UUID(), name: "アルバム", videoIDs: [first.id, copy.id, different.id], type: .video)]

    let viewModel = StorageViewModel(libraryViewModel: library)
    viewModel.removeDuplicates()
    #expect(viewModel.isOptimizing)
    #expect(await waitUntil { viewModel.isShowingResultAlert })

    #expect(!viewModel.isOptimizing)
    #expect(viewModel.resultMessage == "1 件の重複メディアを検知し，ゴミ箱へ移動しました．")
    let trashed = library.videos.filter(\.isInTrash).map(\.id)
    #expect(trashed == [copy.id])
    // 先に並んでいるものと，内容が違うものは残す
    #expect(library.videos.first { $0.id == first.id }?.isInTrash == false)
    #expect(library.videos.first { $0.id == different.id }?.isInTrash == false)
  }

  @Test func identicalFilesInDifferentAlbumsAreNotTreatedAsDuplicates() async throws {
    let (library, root) = makeLibrary()
    defer { try? FileManager.default.removeItem(at: root) }
    let one = try makeVideo("one.mp4", content: bytes(64), in: library)
    let two = try makeVideo("two.mp4", content: bytes(64), in: library)
    library.videos = [one, two]
    // 別のアルバムに分けて入れたものは，同じ内容でも消さない(意図して分けている)
    library.albums = [
      Album(id: UUID(), name: "アルバム A", videoIDs: [one.id], type: .video),
      Album(id: UUID(), name: "アルバム B", videoIDs: [two.id], type: .video)
    ]

    let viewModel = StorageViewModel(libraryViewModel: library)
    viewModel.removeDuplicates()
    #expect(await waitUntil { viewModel.isShowingResultAlert })

    #expect(viewModel.resultMessage == "0 件の重複メディアを検知し，ゴミ箱へ移動しました．")
    #expect(library.videos.allSatisfy { !$0.isInTrash })
  }

  @Test func aSecondDuplicateRunWhileOneIsRunningIsIgnored() async throws {
    let (library, root) = makeLibrary()
    defer { try? FileManager.default.removeItem(at: root) }
    let one = try makeVideo("one.mp4", content: bytes(64), in: library)
    library.videos = [one]
    library.albums = [Album(id: UUID(), name: "アルバム", videoIDs: [one.id], type: .video)]

    library.isDuplicateCheckRunning = true
    let result = await library.removeDuplicateMedia(in: nil)
    #expect(result.checkedCount == 0)
    #expect(result.duplicateCount == 0)
    #expect(library.videos.allSatisfy { !$0.isInTrash })
    library.isDuplicateCheckRunning = false
  }

  // MARK: - 表示

  @Test func formatBytesUsesMegabytesAndGigabytes() {
    let (library, root) = makeLibrary()
    defer { try? FileManager.default.removeItem(at: root) }
    let viewModel = StorageViewModel(libraryViewModel: library)
    #expect(viewModel.formatBytes(5_000_000).contains("MB"))
    #expect(viewModel.formatBytes(1_500_000_000).contains("GB"))
    #expect(!viewModel.formatBytes(1_500_000_000).contains("MB"))
  }
}
