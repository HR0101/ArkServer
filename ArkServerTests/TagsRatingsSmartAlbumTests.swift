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

  // MARK: - 画面から使う操作（#121 の UI 接続）

  private func makeVideo(_ name: String, duration: Double = 120) -> VideoItem {
    VideoItem(
      id: UUID(), originalFilename: name, internalFilename: name,
      duration: duration, importDate: Date(), creationDate: nil, fileHash: name
    )
  }

  @Test @MainActor
  func batchTagAndRatingEditsReachTheSyncStore() {
    let store = WebSyncStore(rootURL: URL(fileURLWithPath: NSTemporaryDirectory()), persistenceEnabled: false)
    let metadata = MediaMetadataStore(store: store)
    let a = UUID(), b = UUID()

    metadata.addTag("#Live", to: [a, b])
    metadata.addTag("live", to: [a])   // 大文字小文字違いは重ならない
    metadata.addTag("Encore", to: [b])
    metadata.setRating(4, for: [a, b])

    #expect(metadata.tags(for: a) == ["Live"])
    #expect(metadata.tags(for: b) == ["Live", "Encore"])
    #expect(metadata.allTags == ["Encore", "Live"])
    #expect(metadata.rating(for: a) == 4)

    metadata.removeTag("LIVE", from: [a, b])
    metadata.setRating(0, for: [b])
    #expect(metadata.tags(for: a).isEmpty)
    #expect(metadata.tags(for: b) == ["Encore"])
    #expect(metadata.rating(for: b) == 0)

    // 他の端末へ渡る保管庫（WebSyncStore）にも同じ内容が入っている。
    let snap = store.snapshot()
    #expect(snap.tags[a.uuidString]?.tags == [])
    #expect(snap.tags[b.uuidString]?.tags == ["Encore"])
    #expect(snap.ratings[a.uuidString]?.rating == 4)
    #expect(snap.ratings[b.uuidString]?.rating == 0)

    // 作り直しても（アプリの再起動に相当）同じ内容が読める。
    let reloaded = MediaMetadataStore(store: store)
    #expect(reloaded.tags(for: b) == ["Encore"])
    #expect(reloaded.rating(for: a) == 4)
    #expect(reloaded.rating(for: b) == 0)
  }

  @Test @MainActor
  func smartAlbumSavedFromDraftListsMatchingItems() throws {
    let store = WebSyncStore(rootURL: URL(fileURLWithPath: NSTemporaryDirectory()), persistenceEnabled: false)
    let metadata = MediaMetadataStore(store: store)
    let best = makeVideo("best.mp4")
    let short = makeVideo("short.mp4", duration: 30)
    let plain = makeVideo("plain.mp4")
    metadata.setRating(5, for: [best.id, short.id])
    metadata.addTag("ライブ", to: [best.id, short.id, plain.id])

    var draft = SmartAlbumDraft()
    #expect(draft.validationMessage == "名前を入力してください")
    draft.name = "  ベスト  "
    draft.conditions = [.minRating(4), .tagContains(" #ライブ "), .minDurationSeconds(60)]
    #expect(draft.validationMessage == nil)

    let id = UUID()
    metadata.upsertSmartAlbum(draft.makeRule(id: id))
    let saved = try #require(metadata.smartAlbum(id: id))
    #expect(saved.name == "ベスト")
    #expect(saved.conditions == [.minRating(4), .tagContains("ライブ"), .minDurationSeconds(60)])
    #expect(store.snapshot().smartAlbums[id.uuidString]?.name == "ベスト")

    let items = metadata.matchingVideos(for: saved, in: [best, short, plain], favoriteIDs: [])
    #expect(items.map(\.id) == [best.id])

    // 編集で開き直すと同じ内容に戻る。
    #expect(SmartAlbumDraft(rule: saved).makeRule(id: id).conditions == saved.conditions)
  }

  @Test func draftRejectsEmptyOrBlankConditions() {
    var draft = SmartAlbumDraft()
    draft.name = "x"
    draft.conditions = []
    #expect(draft.validationMessage == "条件を1つ以上追加してください")
    draft.conditions = [.tagContains("  # ")]
    #expect(draft.validationMessage == "空欄の条件があります")
    draft.conditions = [.filenameContains("   ")]
    #expect(draft.validationMessage == "空欄の条件があります")
  }

  @Test func conditionKindsAndSummaries() {
    for kind in SmartAlbumConditionKind.allCases {
      #expect(kind.defaultCondition.kind == kind)
    }
    #expect(SmartAlbumCondition.minRating(9).summary == "★5以上")
    #expect(SmartAlbumCondition.maxDurationSeconds(60).summary == "1分以下")
    #expect(SmartAlbumCondition.minDurationSeconds(90).summary == "1分30秒以上")
    #expect(SmartAlbumCondition.minDurationSeconds(30).summary == "30秒以上")
    #expect(SmartAlbumCondition.isFavorite(false).summary == "お気に入り以外")
    let rule = SmartAlbumRule(name: "r", matchMode: .any, conditions: [.minRating(4), .mediaType(.photo)])
    #expect(rule.summary == "★4以上 または 画像")
    #expect(RatingFormatting.stars(3) == "★★★☆☆")
    #expect(RatingFormatting.stars(-1) == "☆☆☆☆☆")
    #expect(SidebarAlbumSection.smart.displayTitle == "スマートアルバム")
  }
}
