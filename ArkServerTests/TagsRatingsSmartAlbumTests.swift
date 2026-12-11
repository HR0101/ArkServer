import Foundation
import Testing
@testable import ArkServer

/// 動画タグ・5段階星評価・スマートアルバムと `WebSyncStore` 双方向同期（#121）。
struct TagsRatingsSmartAlbumTests {
  @Test func tagNormalizationAndRatingClamping() {
    #expect(SmartAlbumEvaluator.normalizeTag("  #Live  Concert  ") == "Live Concert")
    #expect(SmartAlbumEvaluator.normalizeTag("###") == nil)
    #expect(SmartAlbumEvaluator.normalizeTag("   ") == nil)

    let deduped = SmartAlbumEvaluator.normalizeTags(["#Rock", "rock", "Acoustic  Set", "  "])
    #expect(deduped == ["Rock", "Acoustic Set"])

    #expect(SmartAlbumEvaluator.clampRating(-3) == 0)
    #expect(SmartAlbumEvaluator.clampRating(4) == 4)
    #expect(SmartAlbumEvaluator.clampRating(99) == 5)
  }

  @Test func webSyncStoreMergesTagsRatingsAndSmartAlbumsByLWWAndDecodesLegacyJSON() throws {
    let store = WebSyncStore(rootURL: URL(fileURLWithPath: NSTemporaryDirectory()), persistenceEnabled: false)
    let videoID = UUID()
    let ruleID = UUID()
    let t1 = Date().timeIntervalSince1970 * 1000 - 2_000
    let t2 = t1 + 1_000

    // レガシークライアントの JSON（tags/ratings/smartAlbums フィールド無し）でも破綻しない。
    let legacyDoc = try JSONDecoder().decode(WebSyncStore.SyncDoc.self, from: Data(#"{"schemaVersion":1}"#.utf8))
    #expect(legacyDoc.tags.isEmpty)
    #expect(legacyDoc.ratings.isEmpty)
    #expect(legacyDoc.smartAlbums.isEmpty)

    var firstIncoming = WebSyncStore.SyncDoc()
    firstIncoming.tags[videoID.uuidString] = WebSyncStore.TagEntry(tags: ["#Stage", "4K"], at: t1)
    firstIncoming.ratings[videoID.uuidString] = WebSyncStore.RatingEntry(rating: 3, at: t1)
    firstIncoming.smartAlbums[ruleID.uuidString] = SmartAlbumRule(
      id: ruleID,
      name: "Top Live",
      matchMode: .all,
      conditions: [.tagContains("Stage"), .minRating(4)],
      updatedAt: t1
    )
    _ = store.merge(incoming: firstIncoming)

    // より新しいタイムスタンプで上書き、古いタイムスタンプは無視される。
    var newerIncoming = WebSyncStore.SyncDoc()
    newerIncoming.tags[videoID.uuidString] = WebSyncStore.TagEntry(tags: ["Stage", "Final"], at: t2)
    newerIncoming.ratings[videoID.uuidString] = WebSyncStore.RatingEntry(rating: 5, at: t2)
    _ = store.merge(incoming: newerIncoming)

    var staleIncoming = WebSyncStore.SyncDoc()
    staleIncoming.tags[videoID.uuidString] = WebSyncStore.TagEntry(tags: ["Old"], at: t1 - 5_000)
    staleIncoming.ratings[videoID.uuidString] = WebSyncStore.RatingEntry(rating: 1, at: t1 - 5_000)
    _ = store.merge(incoming: staleIncoming)

    let snap = store.snapshot()
    #expect(snap.tags[videoID.uuidString]?.tags == ["Stage", "Final"])
    #expect(snap.ratings[videoID.uuidString]?.rating == 5)
    #expect(snap.smartAlbums[ruleID.uuidString]?.name == "Top Live")
  }

  @Test @MainActor
  func metadataStoreEvaluatesCompoundSmartAlbumQueriesAndExcludesTrash() {
    let store = WebSyncStore(rootURL: URL(fileURLWithPath: NSTemporaryDirectory()), persistenceEnabled: false)
    let metadata = MediaMetadataStore(store: store)

    let vMatch = VideoItem(
      id: UUID(), originalFilename: "Encore_4K.mp4", internalFilename: "Encore_4K.mp4",
      duration: 180, importDate: Date(), creationDate: nil, fileHash: "1"
    )
    let vLowRating = VideoItem(
      id: UUID(), originalFilename: "Warmup.mp4", internalFilename: "Warmup.mp4",
      duration: 180, importDate: Date(), creationDate: nil, fileHash: "2"
    )
    let vTrashed = VideoItem(
      id: UUID(), originalFilename: "Deleted_Encore.mp4", internalFilename: "Deleted_Encore.mp4",
      duration: 180, importDate: Date(), creationDate: nil, fileHash: "3", isInTrash: true
    )

    metadata.addTag("#Encore", to: vMatch.id)
    metadata.setRating(5, for: vMatch.id)

    metadata.addTag("Encore", to: vLowRating.id)
    metadata.setRating(2, for: vLowRating.id)

    metadata.addTag("Encore", to: vTrashed.id)
    metadata.setRating(5, for: vTrashed.id)

    let rule = SmartAlbumRule(
      name: "Best Encores",
      matchMode: .all,
      conditions: [.tagContains("encore"), .minRating(4), .isFavorite(true), .mediaType(.video)]
    )
    metadata.upsertSmartAlbum(rule)
    #expect(metadata.smartAlbums.count == 1)

    let results = metadata.matchingVideos(
      for: rule,
      in: [vMatch, vLowRating, vTrashed],
      favoriteIDs: [vMatch.id, vTrashed.id]
    )
    #expect(results.map(\.id) == [vMatch.id])

    metadata.deleteSmartAlbum(id: rule.id)
    #expect(metadata.smartAlbums.isEmpty)
  }
}
