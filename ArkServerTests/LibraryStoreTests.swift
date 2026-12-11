import Foundation
import Testing
@testable import ArkServer

/// 読み込みと保存の窓口（`LibraryStore`）を差し替えられること（#120 の段階 1）．
/// ディスクに触れない偽の窓口で，`LibraryViewModel` が窓口だけを通して読み書きすることを確かめる．
struct LibraryStoreTests {
  // MARK: - 補助

  /// ディスクに触れない，メモリ上の窓口．呼ばれた内容を記録する．
  private final class InMemoryLibraryStore: LibraryStore, @unchecked Sendable {
    private let lock = NSLock()
    private var result: LibraryLoadResult
    private var saved: [DataContainer] = []
    private var failure: LibrarySaveFailure?
    private var loadCount = 0

    init(loading result: LibraryLoadResult, failingWith failure: LibrarySaveFailure? = nil) {
      self.result = result
      self.failure = failure
    }

    func load() -> LibraryLoadResult {
      lock.lock(); defer { lock.unlock() }
      loadCount += 1
      return result
    }

    func save(_ container: DataContainer) -> LibrarySaveFailure? {
      lock.lock(); defer { lock.unlock() }
      saved.append(container)
      return failure
    }

    var savedContainers: [DataContainer] { lock.lock(); defer { lock.unlock() }; return saved }
    var loads: Int { lock.lock(); defer { lock.unlock() }; return loadCount }
  }

  private func makeDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("LibraryStoreTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func makeVideo(_ name: String) -> VideoItem {
    VideoItem(
      id: UUID(), originalFilename: name, internalFilename: name, duration: 10,
      importDate: Date(), creationDate: nil, fileHash: "", externalFilePath: nil
    )
  }

  @MainActor
  private func makeViewModel(parent: URL, store: any LibraryStore) -> LibraryViewModel {
    let environment = LibraryStorageEnvironment(
      moviesDirectory: { parent.appendingPathComponent("Movies") },
      downloadsDirectory: { parent.appendingPathComponent("Downloads") },
      createDirectory: { url in try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    )
    return LibraryViewModel(storageEnvironment: environment, libraryStore: store)
  }

  /// 読み込みの完了などを待つ（非同期で走るため）．
  @MainActor
  private func wait(timeout: TimeInterval = 30, until condition: @MainActor () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline {
      try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
  }

  private func libraryFile(_ parent: URL) -> URL {
    parent.appendingPathComponent("Movies").appendingPathComponent("MacVideoServerData").appendingPathComponent("library.json")
  }

  // MARK: - 読み込み

  @Test @MainActor func viewModelLoadsThroughTheStore() async throws {
    let parent = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: parent) }
    let video = makeVideo("from-store.mp4")
    let store = InMemoryLibraryStore(loading: .loaded(DataContainer(
      videos: [video], albums: [], duplicateCheckStates: nil, schemaVersion: LibraryViewModel.librarySchemaVersion
    )))

    let viewModel = makeViewModel(parent: parent, store: store)
    #expect(await wait { viewModel.isLibraryLoaded })

    #expect(viewModel.videos.map(\.originalFilename) == ["from-store.mp4"], "窓口が返した内容が，そのまま画面の状態になる")
    #expect(store.loads == 1)
    #expect(!FileManager.default.fileExists(atPath: libraryFile(parent).path), "偽の窓口のときは，library.json を作らない")
  }

  @Test @MainActor func failedLoadKeepsTheViewModelFromSaving() async throws {
    let parent = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: parent) }
    let failure = LibraryLoadFailure(kind: .unreadable, filePath: "/x/library.json", reason: "テスト用")
    let store = InMemoryLibraryStore(loading: .failed(failure))

    let viewModel = makeViewModel(parent: parent, store: store)
    #expect(await wait { viewModel.libraryLoadFailure != nil })

    viewModel.saveData()
    viewModel.flushPendingSave()
    #expect(store.savedContainers.isEmpty, "読み込みに失敗したときは，空のライブラリで上書きしない")
  }

  @Test @MainActor func readOnlyLibraryIsNeverSaved() async throws {
    let parent = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: parent) }
    let newer = LibraryViewModel.librarySchemaVersion + 1
    let store = InMemoryLibraryStore(loading: .loadedReadOnly(
      DataContainer(videos: [makeVideo("newer.mp4")], albums: [], duplicateCheckStates: nil, schemaVersion: newer),
      schemaVersion: newer
    ))

    let viewModel = makeViewModel(parent: parent, store: store)
    #expect(await wait { viewModel.isLibraryLoaded })

    viewModel.saveData()
    viewModel.flushPendingSave()
    #expect(store.savedContainers.isEmpty, "新しい形式のライブラリは，読み取り専用で，書き戻さない")
  }

  // MARK: - 保存

  @Test @MainActor func flushPendingSaveWritesThroughTheStore() async throws {
    let parent = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: parent) }
    let store = InMemoryLibraryStore(loading: .loaded(DataContainer(
      videos: [makeVideo("kept.mp4")], albums: [], duplicateCheckStates: nil, schemaVersion: LibraryViewModel.librarySchemaVersion
    )))
    let viewModel = makeViewModel(parent: parent, store: store)
    #expect(await wait { viewModel.isLibraryLoaded })

    viewModel.flushPendingSave()

    let saved = try #require(store.savedContainers.last)
    #expect(saved.videos.map(\.originalFilename) == ["kept.mp4"])
    #expect(saved.schemaVersion == LibraryViewModel.librarySchemaVersion)
    #expect(!FileManager.default.fileExists(atPath: libraryFile(parent).path))
  }

  @Test @MainActor func debouncedSaveWritesThroughTheStore() async throws {
    let parent = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: parent) }
    let store = InMemoryLibraryStore(loading: .empty)
    let viewModel = makeViewModel(parent: parent, store: store)
    #expect(await wait { viewModel.isLibraryLoaded })
    let before = store.savedContainers.count

    viewModel.saveData()
    #expect(await wait { store.savedContainers.count > before }, "遅延して保存される（デバウンス）ときも，窓口を通る")
  }

  @Test @MainActor func saveFailureFromTheStoreShowsTheWarning() async throws {
    let parent = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: parent) }
    let failure = LibrarySaveFailure(filePath: "/x/library.json", reason: "テスト用の保存失敗")
    let store = InMemoryLibraryStore(loading: .empty, failingWith: failure)
    let viewModel = makeViewModel(parent: parent, store: store)
    #expect(await wait { viewModel.isLibraryLoaded })

    viewModel.saveData()
    #expect(await wait { viewModel.librarySaveFailure == failure }, "窓口が返した保存の失敗が，画面の警告になる")
  }

  // MARK: - JSON の窓口（今の保存方式）

  @Test func jsonStoreRoundTripsAndMatchesTheStaticHelpers() throws {
    let root = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("library.json")
    let store = JSONLibraryStore(dataFileURL: file, appRootURL: root)

    guard case .empty = store.load() else {
      Issue.record("ファイルが無いときだけ .empty になるはず")
      return
    }

    let video = makeVideo("round-trip.mp4")
    let container = DataContainer(videos: [video], albums: [], duplicateCheckStates: nil, schemaVersion: LibraryViewModel.librarySchemaVersion)
    #expect(store.save(container) == nil)

    guard case .loaded(let loaded) = store.load() else {
      Issue.record("保存した内容が読み戻せるはず")
      return
    }
    #expect(loaded.videos.map(\.originalFilename) == ["round-trip.mp4"])
    // 静的な関数（従来の経路）と，窓口が同じ結果を返すこと。
    guard case .loaded(let viaStatic) = LibraryViewModel.loadLibrary(dataFileURL: file, appRootURL: root) else {
      Issue.record("静的な関数でも読めるはず")
      return
    }
    #expect(viaStatic.videos.map(\.id) == loaded.videos.map(\.id))
  }

  @Test func jsonStoreReportsASaveFailure() throws {
    let root = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let missingFolder = root.appendingPathComponent("no-such-folder").appendingPathComponent("library.json")
    let store = JSONLibraryStore(dataFileURL: missingFolder, appRootURL: root)
    let container = DataContainer(videos: [], albums: [], duplicateCheckStates: nil, schemaVersion: LibraryViewModel.librarySchemaVersion)

    #expect(store.save(container) != nil, "書き込めないときは，握りつぶさず理由を返す")
  }
}
