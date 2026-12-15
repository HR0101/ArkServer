import Combine
import Foundation
import Observation

/// 動画のタグ・5段階星評価・スマートアルバム定義を `WebSyncStore`（`websync.json`）経由で
/// 双方向同期・管理するストア（#121）。
@MainActor
@Observable
final class MediaMetadataStore {
  private(set) var tagsByVideoID: [UUID: [String]] = [:]
  private(set) var ratingsByVideoID: [UUID: Int] = [:]
  private(set) var smartAlbums: [SmartAlbumRule] = []

  @ObservationIgnored private let store: WebSyncStore
  @ObservationIgnored private var externalChangeObserver: NSObjectProtocol?

  init(store: WebSyncStore) {
    self.store = store
    reload()
    externalChangeObserver = NotificationCenter.default.addObserver(
      forName: WebSyncStore.didChangeExternallyNotification,
      object: nil,
      queue: nil
    ) { [weak self] _ in
      Task { @MainActor [weak self] in self?.reload() }
    }
  }

  deinit {
    if let externalChangeObserver {
      NotificationCenter.default.removeObserver(externalChangeObserver)
    }
  }

  // MARK: - タグ

  func tags(for videoID: UUID) -> [String] {
    tagsByVideoID[videoID] ?? []
  }

  func setTags(_ rawTags: [String], for videoID: UUID) {
    let normalized = SmartAlbumEvaluator.normalizeTags(rawTags)
    let key = videoID.uuidString
    let at = Date().timeIntervalSince1970 * 1000
    store.updateLocally { doc in
      doc.tags[key] = WebSyncStore.TagEntry(tags: normalized, at: at)
    }
    var updated = tagsByVideoID
    updated[videoID] = normalized
    tagsByVideoID = updated
  }

  func addTag(_ rawTag: String, to videoID: UUID) {
    guard let normalized = SmartAlbumEvaluator.normalizeTag(rawTag) else { return }
    var current = tags(for: videoID)
    current.append(normalized)
    setTags(current, for: videoID)
  }

  func removeTag(_ rawTag: String, from videoID: UUID) {
    guard let target = SmartAlbumEvaluator.normalizeTag(rawTag) else { return }
    let filtered = tags(for: videoID).filter {
      $0.localizedCaseInsensitiveCompare(target) != .orderedSame
    }
    setTags(filtered, for: videoID)
  }

  // MARK: - 5段階星評価（0〜5）

  func rating(for videoID: UUID) -> Int {
    ratingsByVideoID[videoID] ?? 0
  }

  func setRating(_ rating: Int, for videoID: UUID) {
    let clamped = SmartAlbumEvaluator.clampRating(rating)
    let key = videoID.uuidString
    let at = Date().timeIntervalSince1970 * 1000
    store.updateLocally { doc in
      doc.ratings[key] = WebSyncStore.RatingEntry(rating: clamped, at: at)
    }
    var updated = ratingsByVideoID
    updated[videoID] = clamped
    ratingsByVideoID = updated
  }

  // MARK: - スマートアルバム

  func upsertSmartAlbum(_ rule: SmartAlbumRule) {
    var stamped = rule
    stamped.updatedAt = Date().timeIntervalSince1970 * 1000
    stamped.isDeleted = false
    let key = stamped.id.uuidString
    store.updateLocally { doc in
      doc.smartAlbums[key] = stamped
    }
    var next = smartAlbums.filter { $0.id != stamped.id }
    next.append(stamped)
    smartAlbums = next.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  func deleteSmartAlbum(id: UUID) {
    guard var existing = smartAlbums.first(where: { $0.id == id }) else { return }
    existing.isDeleted = true
    existing.updatedAt = Date().timeIntervalSince1970 * 1000
    let tombstone = existing
    let key = id.uuidString
    store.updateLocally { doc in
      doc.smartAlbums[key] = tombstone
    }
    smartAlbums.removeAll { $0.id == id }
  }

  func matchingVideos(
    for rule: SmartAlbumRule,
    in videos: [VideoItem],
    favoriteIDs: Set<UUID>
  ) -> [VideoItem] {
    SmartAlbumEvaluator.filter(
      videos: videos,
      rule: rule,
      tagsByVideoID: tagsByVideoID,
      ratingsByVideoID: ratingsByVideoID,
      favoriteIDs: favoriteIDs
    )
  }

  // MARK: - Reload

  private func reload() {
    let doc = store.snapshot()

    var nextTags: [UUID: [String]] = [:]
    for (key, entry) in doc.tags {
      guard let id = UUID(uuidString: key) else { continue }
      nextTags[id] = entry.tags
    }
    tagsByVideoID = nextTags

    var nextRatings: [UUID: Int] = [:]
    for (key, entry) in doc.ratings {
      guard let id = UUID(uuidString: key) else { continue }
      nextRatings[id] = SmartAlbumEvaluator.clampRating(entry.rating)
    }
    ratingsByVideoID = nextRatings

    smartAlbums = doc.smartAlbums.values
      .filter { !$0.isDeleted }
      .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }
}
