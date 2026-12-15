import Combine
import Foundation
import Observation

/// 別ウィンドウでの動画再生リクエスト（#124）。
/// `WindowGroup(for:)` に渡すため `Codable` / `Hashable` / `Sendable` を満たす。
nonisolated struct DetachedPlaybackRequest: Codable, Hashable, Identifiable, Sendable {
  static let windowSceneID = "detached-video-player"

  let id: UUID
  let videoID: UUID
  let title: String
  let filePath: String
  let duration: Double
  let initialStartTime: Double?
}

/// 開いている独立再生ウィンドウの一覧を管理するレジストリ。
/// `@Observable`（#109）．
@MainActor
@Observable
final class DetachedPlaybackRegistry {
  static let shared = DetachedPlaybackRegistry()

  private(set) var activeWindows: [UUID: DetachedPlaybackRequest] = [:]

  init() {}

  var activeCount: Int { activeWindows.count }

  func register(_ request: DetachedPlaybackRequest) {
    activeWindows[request.id] = request
  }

  func unregister(windowID: UUID) {
    activeWindows.removeValue(forKey: windowID)
  }

  func activeWindows(forVideoID videoID: UUID) -> [DetachedPlaybackRequest] {
    activeWindows.values.filter { $0.videoID == videoID }
  }
}
