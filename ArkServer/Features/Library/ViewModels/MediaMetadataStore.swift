import Combine
import Foundation
import Observation

/// 動画のタグ・5段階星評価・スマートアルバム定義を `WebSyncStore`（`websync.json`）経由で
/// 双方向同期・管理するストア（#121）。
///
/// `AppViewModel` が `WatchStateStore` と同じ保管庫で 1 つだけ作り，環境値で画面へ配る。
/// グリッドの右クリックメニュー（星・タグ），サイドバーの「スマートアルバム」，その一覧画面が使う。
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

  /// ライブラリで使われているタグすべて（大文字小文字を区別せず重複を除き，名前順）。
  /// タグの入力欄で候補として出す。
  var allTags: [String] {
    SmartAlbumEvaluator.normalizeTags(tagsByVideoID.values.flatMap { $0 })
      .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
  }

  func setTags(_ rawTags: [String], for videoID: UUID) {
    applyTags([videoID: rawTags])
  }

  func addTag(_ rawTag: String, to videoID: UUID) {
    addTag(rawTag, to: [videoID])
  }

  func removeTag(_ rawTag: String, from videoID: UUID) {
    removeTag(rawTag, from: [videoID])
  }

  /// 選択した複数の項目へ，同じタグを足す（すでに付いている項目はそのまま）。
  func addTag(_ rawTag: String, to videoIDs: [UUID]) {
    guard let normalized = SmartAlbumEvaluator.normalizeTag(rawTag) else { return }
    var changes: [UUID: [String]] = [:]
    for id in videoIDs {
      changes[id] = tags(for: id) + [normalized]
    }
    applyTags(changes)
  }

  /// 選択した複数の項目から，同じタグを外す（大文字小文字は区別しない）。
  func removeTag(_ rawTag: String, from videoIDs: [UUID]) {
    guard let target = SmartAlbumEvaluator.normalizeTag(rawTag) else { return }
    var changes: [UUID: [String]] = [:]
    for id in videoIDs {
      let current = tags(for: id)
      let filtered = current.filter { $0.localizedCaseInsensitiveCompare(target) != .orderedSame }
      if filtered.count != current.count { changes[id] = filtered }
    }
    applyTags(changes)
  }

  /// タグの書き換えを 1 回の保存にまとめて流す。
  private func applyTags(_ changes: [UUID: [String]]) {
    guard !changes.isEmpty else { return }
    let at = Date().timeIntervalSince1970 * 1000
    var normalizedChanges: [UUID: [String]] = [:]
    for (id, raw) in changes {
      normalizedChanges[id] = SmartAlbumEvaluator.normalizeTags(raw)
    }
    let entries = normalizedChanges
    store.updateLocally { doc in
      for (id, tags) in entries {
        doc.tags[id.uuidString] = WebSyncStore.TagEntry(tags: tags, at: at)
      }
    }
    var updated = tagsByVideoID
    for (id, tags) in normalizedChanges {
      updated[id] = tags.isEmpty ? nil : tags
    }
    tagsByVideoID = updated
  }

  // MARK: - 5段階星評価（0〜5）

  func rating(for videoID: UUID) -> Int {
    ratingsByVideoID[videoID] ?? 0
  }

  func setRating(_ rating: Int, for videoID: UUID) {
    setRating(rating, for: [videoID])
  }

  /// 選択した複数の項目へ同じ星の数を付ける。0 は「評価なし」。
  func setRating(_ rating: Int, for videoIDs: [UUID]) {
    guard !videoIDs.isEmpty else { return }
    let clamped = SmartAlbumEvaluator.clampRating(rating)
    let keys = videoIDs.map(\.uuidString)
    let at = Date().timeIntervalSince1970 * 1000
    store.updateLocally { doc in
      for key in keys {
        doc.ratings[key] = WebSyncStore.RatingEntry(rating: clamped, at: at)
      }
    }
    var updated = ratingsByVideoID
    for id in videoIDs {
      updated[id] = clamped == 0 ? nil : clamped
    }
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

  func smartAlbum(id: UUID) -> SmartAlbumRule? {
    smartAlbums.first { $0.id == id }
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
      guard let id = UUID(uuidString: key), !entry.tags.isEmpty else { continue }
      nextTags[id] = entry.tags
    }
    tagsByVideoID = nextTags

    var nextRatings: [UUID: Int] = [:]
    for (key, entry) in doc.ratings {
      let rating = SmartAlbumEvaluator.clampRating(entry.rating)
      guard let id = UUID(uuidString: key), rating > 0 else { continue }
      nextRatings[id] = rating
    }
    ratingsByVideoID = nextRatings

    smartAlbums = doc.smartAlbums.values
      .filter { !$0.isDeleted }
      .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }
}
