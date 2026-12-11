import Foundation
import Observation

/// ストレージ管理画面の状態と操作を提供するViewModelです．
@MainActor
@Observable
final class StorageViewModel {
  private(set) var usage: StorageUsage = .zero
  private(set) var isOptimizing = false
  private(set) var optimizationMessage = ""
  var isShowingResultAlert = false
  private(set) var resultMessage = ""

  // 画面の表示には関係しないので，観測の対象から外す（外さないと，Task の付け替えのたびに再描画の判定が走る）．
  @ObservationIgnored private let libraryViewModel: LibraryViewModel
  @ObservationIgnored private var refreshTask: Task<Void, Never>?
  @ObservationIgnored private var optimizationTask: Task<Void, Never>?

  init(libraryViewModel: LibraryViewModel) {
    self.libraryViewModel = libraryViewModel
  }

  func refreshUsage() {
    refreshTask?.cancel()
    refreshTask = Task { [weak self] in
      guard let self else { return }
      let sizes = await libraryViewModel.getStorageUsage()
      guard !Task.isCancelled else { return }
      usage = StorageUsage(
        videosSize: sizes.videosSize,
        proxiesSize: sizes.proxiesSize,
        downloadsSize: sizes.downloadsSize,
        appTotalSize: sizes.appTotalSize
      )
    }
  }

  func cleanupMissingFiles() {
    let count = libraryViewModel.cleanupMissingFiles()
    optimizationMessage = "ファイルが見つからないメディアを \(count) 件削除しました．"
    isOptimizing = true

    optimizationTask?.cancel()
    optimizationTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(3))
      guard !Task.isCancelled else { return }
      self?.isOptimizing = false
      self?.refreshUsage()
    }
  }

  func removeDuplicates() {
    optimizationTask?.cancel()
    isOptimizing = true
    optimizationMessage = "重複しているメディアを解析し，ゴミ箱へ移動しています..."

    optimizationTask = Task { [weak self] in
      guard let self else { return }
      let removedCount = await libraryViewModel.removeDuplicateVideos()
      guard !Task.isCancelled else { return }

      isOptimizing = false
      resultMessage = "\(removedCount) 件の重複メディアを検知し，ゴミ箱へ移動しました．"
      isShowingResultAlert = true
      refreshUsage()
    }
  }

  func openDataFolder() {
    libraryViewModel.openAppRootFolderInFinder()
  }

  func openTemporaryFolder() {
    libraryViewModel.openTempFolderInFinder()
  }

  func formatBytes(_ bytes: Int64) -> String {
    let formatter = ByteCountFormatter()
    formatter.allowedUnits = [.useGB, .useMB]
    formatter.countStyle = .file
    return formatter.string(fromByteCount: bytes)
  }
}
