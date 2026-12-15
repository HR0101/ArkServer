import Foundation
import Observation
import Testing
@testable import ArkServer

/// アプリ全体の状態（#109: @Observable）．
/// 画面の選択や表示の切り替えが通知されること，遅延生成する子 ViewModel を描画中に初めて読んでも
/// 追跡している値を書き換えない（描き直しが止まらなくならない）ことを確かめる．
@MainActor
@Suite(.serialized)
struct AppViewModelObservationTests {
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

  private func makeRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("AppViewModelObservationTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  @Test("画面の選択とシートの表示の切り替えが通知される")
  func navigationNotifies() throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let app = makeAppViewModel(root)

    let selection = ChangeFlag()
    withObservationTracking { _ = app.selection } onChange: { selection.markChanged() }
    app.selection = .albums
    #expect(selection.isChanged)

    let sheet = ChangeFlag()
    withObservationTracking { _ = app.isShowingAccessLog } onChange: { sheet.markChanged() }
    app.isShowingAccessLog = true
    #expect(sheet.isChanged)
  }

  @Test("遅延生成する子 ViewModel を初めて読んでも，追跡している値を書き換えない")
  func lazyChildCreationDoesNotNotify() throws {
    let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let app = makeAppViewModel(root)

    // 画面（body）が，差分動画を探す画面・シーン抽出・ミュージックビデオを初めて読むときと同じ形。
    let flag = ChangeFlag()
    withObservationTracking {
      _ = app.variantFinder
      _ = app.sceneExtraction
      _ = app.musicVideo
    } onChange: {
      flag.markChanged()
    }
    #expect(app.isVariantFinderLoaded && app.isSceneExtractionLoaded && app.isMusicVideoLoaded)

    app.selection = .home   // 読んでいない値を変えても
    #expect(!flag.isChanged, "子 ViewModel の遅延生成は，描き直しのきっかけにならない")
  }
}
