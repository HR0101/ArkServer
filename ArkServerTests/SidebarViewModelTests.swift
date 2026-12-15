import Foundation
import Observation
import Testing
@testable import ArkServer

/// サイドバーのアルバム階層と件数の ViewModel（#109）。
/// `@Observable` に移したあとも，ツリー・要約が作られ，画面が変更の通知を受け取れることを確かめる。
@MainActor
struct SidebarViewModelTests {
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

  private func makeItem(_ name: String, type: MediaType = .video, trashed: Bool = false) -> VideoItem {
    VideoItem(
      id: UUID(), originalFilename: name, internalFilename: name, duration: 10,
      importDate: Date(timeIntervalSince1970: 1_700_000_000), creationDate: nil, fileHash: "hash-\(name)",
      mediaType: type, isInTrash: trashed
    )
  }

  @Test("初期状態は，空のツリーと空の要約")
  func startsEmpty() {
    let viewModel = SidebarViewModel()
    #expect(viewModel.videoAlbumNodes.isEmpty)
    #expect(viewModel.photoAlbumNodes.isEmpty)
    #expect(viewModel.trashedMediaIDs.isEmpty)
    #expect(viewModel.albumCount == 0)
  }

  @Test("refresh で，動画と画像のツリー，ゴミ箱の ID，アルバムとフォルダの要約が作られる")
  func refreshBuildsTreesAndSummaries() throws {
    let kept = makeItem("a.mp4")
    let trashed = makeItem("b.mp4", trashed: true)
    let photo = makeItem("c.jpg", type: .photo)
    let travel = Album(id: UUID(), name: "旅行/夏", videoIDs: [kept.id, trashed.id], type: .video)
    let pictures = Album(id: UUID(), name: "写真", videoIDs: [photo.id], type: .photo)
    let allVideos = Album(id: UUID(), name: LibraryViewModel.allVideosAlbumName, videoIDs: [kept.id, trashed.id], type: .video)

    let viewModel = SidebarViewModel()
    viewModel.refresh(videos: [kept, trashed, photo], albums: [allVideos, travel, pictures])

    #expect(viewModel.videoAlbumNodes.map(\.name) == ["旅行"], "システムアルバムは載せず，\"/\" でフォルダにする")
    #expect(viewModel.photoAlbumNodes.map(\.name) == ["写真"])
    #expect(viewModel.trashedMediaIDs == [trashed.id])
    #expect(viewModel.albumCount == 2)
    #expect(viewModel.albumSummaries[travel.id]?.videoCount == 1, "ゴミ箱のメディアは数えない")

    let folderKey = SidebarViewModel.folderKey(path: "旅行", isPhoto: false)
    #expect(viewModel.folderSummaries[folderKey]?.videoCount == 1)

    let folder = try #require(viewModel.videoAlbumNodes.first)
    #expect(viewModel.albumIDs(in: folder) == [travel.id])
    #expect(viewModel.folderPath(containing: travel.id, in: viewModel.videoAlbumNodes) == ["旅行"])
  }

  @Test("refresh すると，画面が読んでいる項目の変更が通知される")
  func refreshNotifiesObservers() {
    let viewModel = SidebarViewModel()
    let flag = ChangeFlag()

    // 画面（body）がツリーと要約を読んだときと同じ形で，変更の通知を登録する。
    withObservationTracking {
      _ = viewModel.videoAlbumNodes
      _ = viewModel.albumSummaries
    } onChange: {
      flag.markChanged()
    }

    let item = makeItem("a.mp4")
    viewModel.refresh(videos: [item], albums: [Album(id: UUID(), name: "新しいアルバム", videoIDs: [item.id], type: .video)])

    #expect(flag.isChanged)
    #expect(viewModel.videoAlbumNodes.map(\.name) == ["新しいアルバム"])
  }
}
