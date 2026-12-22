// ArkServerTests/CreativeAIPipelineTests.swift

import Foundation
import Testing
@testable import ArkServer

struct CreativeAIPipelineTests {
  @Test func semanticSearchRanksMatchingSceneHighest() {
    let vid = UUID()
    let docA = SemanticSceneDocument(id: UUID(), videoID: vid, timestampSeconds: 42, embedding: [1.0, 0.0, 0.0], tags: ["guitar", "solo"])
    let docB = SemanticSceneDocument(id: UUID(), videoID: vid, timestampSeconds: 90, embedding: [0.0, 1.0, 0.0], tags: ["crowd"])

    var index = SceneSemanticSearchIndex()
    index.upsert(docA)
    index.upsert(docB)

    let hits = index.search(queryEmbedding: [0.98, 0.05, 0.0], keywords: ["solo"])
    #expect(hits.first?.document.id == docA.id)
  }
}

/// シーン抽出 → 仮想クリップ → MV 素材への受け渡し (#129)。
@Suite
@MainActor
struct CreativePipelineTests {
  private func candidate(_ start: Double, _ end: Double, label: CandidateLabel?, score: Double = 0.5) -> CandidateSegment {
    CandidateSegment(
      startTime: start, endTime: end, peakTime: (start + end) / 2, score: score,
      audioScore: 0, visualScore: 0, transitionScore: 0, reason: ["盛り上がり"], userLabel: label
    )
  }

  private func video(_ name: String, duration: Double = 60, trashed: Bool = false) -> VideoItem {
    VideoItem(
      id: UUID(), originalFilename: name, internalFilename: name, duration: duration,
      importDate: Date(timeIntervalSince1970: 0), creationDate: nil, fileHash: "", isInTrash: trashed
    )
  }

  @Test func draftsKeepOnlyAcceptedValidRangesClampedToTheVideo() {
    let id = UUID()
    let drafts = CreativePipeline.drafts(
      fromAccepted: [
        candidate(40, 48, label: .accepted, score: 0.9),
        candidate(5, 12, label: .rejected),
        candidate(-3, 4, label: .accepted),
        candidate(55, 70, label: .accepted),
        candidate(20, 20.5, label: .accepted),
        candidate(30, 36, label: nil),
      ],
      videoID: id,
      videoDuration: 60
    )
    #expect(drafts.map(\.startSeconds) == [0, 40, 55])
    #expect(drafts.map(\.endSeconds) == [4, 48, 60])
    #expect(drafts.allSatisfy { $0.sourceVideoID == id })
    #expect(drafts[1].score == 0.9)
    #expect(drafts[1].label == "盛り上がり")
  }

  @Test func mergingReplacesOverlappingClipsAndKeepsOthers() {
    let a = UUID()
    let b = UUID()
    let existing = [
      VirtualClipDraft(sourceVideoID: a, startSeconds: 10, endSeconds: 20, label: "古い", score: 0.5),
      VirtualClipDraft(sourceVideoID: a, startSeconds: 40, endSeconds: 45, label: "残る", score: 0.5),
    ]
    let incoming = [
      VirtualClipDraft(sourceVideoID: a, startSeconds: 12, endSeconds: 21, label: "新しい", score: 0.7),
      VirtualClipDraft(sourceVideoID: b, startSeconds: 10, endSeconds: 20, label: "別の動画", score: 0.7),
    ]
    let merged = CreativePipeline.merging(existing, with: incoming)
    #expect(Set(merged.map(\.label)) == ["別の動画", "新しい", "残る"])
    #expect(merged.count == 3)
  }

  @Test func segmentsAreGroupedByVideoInOrder() {
    let a = UUID()
    let b = UUID()
    let segments = CreativePipeline.segmentsByVideo([
      VirtualClipDraft(sourceVideoID: a, startSeconds: 30, endSeconds: 35, label: "", score: 0),
      VirtualClipDraft(sourceVideoID: b, startSeconds: 1, endSeconds: 2, label: "", score: 0),
      VirtualClipDraft(sourceVideoID: a, startSeconds: 5, endSeconds: 9, label: "", score: 0),
    ])
    #expect(segments[a] == [5...9, 30...35])
    #expect(segments[b] == [1...2])
  }

  @Test func libraryVideoIsFoundByFileKeyPreferringTheOpenedVideo() {
    let opened = video("opened.mp4")
    let other = video("other.mp4")
    let trashed = video("trashed.mp4", trashed: true)
    let keys = [opened.id: "/a/opened.mp4", other.id: "/a/other.mp4", trashed.id: "/a/trashed.mp4"]
    let videos = [trashed, other, opened]
    let key: (VideoItem) -> String? = { keys[$0.id] }

    let found = CreativePipeline.libraryVideo(matching: "/a/opened.mp4", preferred: opened, in: videos, keyForVideo: key)
    #expect(found == opened)
    // 開いた動画と違うファイルなら、ライブラリから探す。
    let searched = CreativePipeline.libraryVideo(matching: "/a/other.mp4", preferred: opened, in: videos, keyForVideo: key)
    #expect(searched == other)
    #expect(CreativePipeline.libraryVideo(matching: "/a/trashed.mp4", preferred: nil, in: videos, keyForVideo: key) == nil)
    #expect(CreativePipeline.libraryVideo(matching: "/a/none.mp4", preferred: opened, in: videos, keyForVideo: key) == nil)
  }

  @Test func clipPoolUsesOnlyTheGivenSegmentsAsWindows() {
    let builder = ClipPoolBuilder()
    let whole = ClipPoolSource(videoID: UUID(), url: URL(fileURLWithPath: "/dev/null"), duration: 120)
    #expect(builder.windowRanges(for: whole).count == builder.windowRanges(forDuration: 120).count)

    let limited = ClipPoolSource(
      videoID: UUID(), url: URL(fileURLWithPath: "/dev/null"), duration: 60,
      segments: [50...70, 10...16, 14...20, 30...30.2]
    )
    let windows = builder.windowRanges(for: limited)
    #expect(windows.map(\.offset) == [10, 50])
    #expect(windows.map(\.length) == [10, 10])
  }

  @Test func segmentSourcesAnalyzeOnlyInsideTheirSegments() async throws {
    let directory = try temporaryDirectory("clip-pool-segments")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("video.mp4")
    try await makeTestVideo(at: url, duration: 6) { ($0 / 3) % 2 == 0 ? 40 : 220 }
    let id = UUID()
    var builder = ClipPoolBuilder()
    builder.cacheDirectory = directory.appendingPathComponent("cache")

    let profiles = try await builder.build(
      sources: [ClipPoolSource(videoID: id, url: url, duration: 6, segments: [1...3, 4...5.5])], seed: 1)
    #expect(profiles.map(\.offset) == [1, 4])
    #expect(profiles.map(\.duration) == [2, 1.5])

    // 区間の解析は、動画全体の解析とは別のファイルに保存する。
    _ = try await builder.build(sources: [ClipPoolSource(videoID: id, url: url, duration: 6)], seed: 1)
    let cached = try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("cache").path)
    #expect(cached.count == 2)
  }
}

/// 視聴行動の学習とおまかせリミックス (#135)。
@Suite
@MainActor
struct AutoRemixTests {
  private func video(_ name: String, duration: Double = 120) -> VideoItem {
    VideoItem(
      id: UUID(), originalFilename: name, internalFilename: name, duration: duration,
      importDate: Date(timeIntervalSince1970: 0), creationDate: nil, fileHash: ""
    )
  }

  private func acceptedScene(_ start: Double, _ end: Double, score: Double) -> CandidateSegment {
    CandidateSegment(
      startTime: start, endTime: end, peakTime: (start + end) / 2, score: score, audioScore: 0,
      visualScore: 0, transitionScore: 0, reason: ["採用"], userLabel: .accepted
    )
  }

  @Test func detectorReadsRewindsAndSkips() {
    let id = UUID()
    let rewind = WatchBehaviorSignalDetector.event(videoID: id, seekFrom: 30, to: 20, duration: 100)
    #expect(rewind?.kind == .repeatedSegment)
    #expect(rewind?.startSeconds == 20)
    #expect(rewind?.endSeconds == 30)
    #expect(rewind?.videoID == id)

    let skip = WatchBehaviorSignalDetector.event(videoID: id, seekFrom: 30, to: 40, duration: 100)
    #expect(skip?.kind == .skipped)

    // 小さな移動や、大きく戻った(別の場所へ移っただけの)ときは数えない。
    #expect(WatchBehaviorSignalDetector.event(videoID: id, seekFrom: 30, to: 29, duration: 100) == nil)
    #expect(WatchBehaviorSignalDetector.event(videoID: id, seekFrom: 30, to: 33, duration: 100) == nil)
    #expect(WatchBehaviorSignalDetector.event(videoID: id, seekFrom: 90, to: 5, duration: 100) == nil)
  }

  @Test func signalsOnlyAffectClipsOfTheSameVideo() {
    let a = UUID()
    let b = UUID()
    let clipA = VirtualClipDraft(sourceVideoID: a, startSeconds: 10, endSeconds: 20, label: "A", score: 0.5)
    let clipB = VirtualClipDraft(sourceVideoID: b, startSeconds: 10, endSeconds: 20, label: "B", score: 0.5)
    let learner = AutoRemixPreferenceLearner(events: [
      WatchBehaviorEvent(videoID: a, startSeconds: 12, endSeconds: 15, kind: .repeatedSegment),
      WatchBehaviorEvent(videoID: b, startSeconds: 12, endSeconds: 18, kind: .skipped),
    ])
    #expect(learner.preferenceBoost(for: clipA) > 0)
    #expect(learner.preferenceBoost(for: clipB) < 0)

    let remix = learner.composeAutoRemix(candidates: [clipA, clipB], targetTotalDurationSeconds: 60)
    // 飛ばした区間は点が 0 以下になるので使わない。
    #expect(remix == [clipA])
  }

  @Test func remixFitsTheBudgetSkipsOverlapsAndGroupsByVideo() {
    let a = UUID()
    let b = UUID()
    let a1 = VirtualClipDraft(sourceVideoID: a, startSeconds: 50, endSeconds: 60, label: "", score: 0.9)
    let a1Overlap = VirtualClipDraft(sourceVideoID: a, startSeconds: 52, endSeconds: 61, label: "", score: 0.8)
    let a2 = VirtualClipDraft(sourceVideoID: a, startSeconds: 10, endSeconds: 20, label: "", score: 0.4)
    let b1 = VirtualClipDraft(sourceVideoID: b, startSeconds: 0, endSeconds: 10, label: "", score: 0.3)
    let bTooLong = VirtualClipDraft(sourceVideoID: b, startSeconds: 100, endSeconds: 200, label: "", score: 0.35)

    let remix = AutoRemixPreferenceLearner().composeAutoRemix(
      candidates: [b1, a2, a1Overlap, a1, bTooLong], favoriteVideoIDs: [b], targetTotalDurationSeconds: 30)
    // 点の順: a1 0.9、a1Overlap 0.8(a1 と重なるので除く)、bTooLong 0.65(入りきらない)、b1 0.6(お気に入り)、a2 0.4。
    // 並びは、点の高い a1 の動画から、動画の中では位置の順。
    #expect(remix == [a2, a1, b1])
  }

  @Test func signalClipsAreSizedAndClampedToTheVideo() {
    let a = UUID()
    let learner = AutoRemixPreferenceLearner(events: [
      WatchBehaviorEvent(videoID: a, startSeconds: 9, endSeconds: 10, kind: .repeatedSegment),
      WatchBehaviorEvent(videoID: a, startSeconds: 0, endSeconds: 100, kind: .favorited),
      WatchBehaviorEvent(videoID: a, startSeconds: 20, endSeconds: 30, kind: .skipped),
      WatchBehaviorEvent(videoID: UUID(), startSeconds: 0, endSeconds: 5, kind: .favorited),
    ])
    let clips = learner.signalClips { $0 == a ? 60 : nil }
    #expect(clips.count == 2)
    #expect(clips[0].startSeconds == 7.5)
    #expect(clips[0].endSeconds == 11.5)
    #expect(clips[1].startSeconds == 40)
    #expect(clips[1].endSeconds == 60)
  }

  @Test func storeKeepsEventsAcrossLoadsAndCapsTheCount() throws {
    let suite = "AutoRemixTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let videoID = UUID()
    let event = WatchBehaviorEvent(
      videoID: videoID, startSeconds: 1, endSeconds: 4, kind: .favorited, recordedAt: Date(timeIntervalSince1970: 100))
    WatchBehaviorStore.record(event, defaults: defaults)
    #expect(WatchBehaviorStore.load(defaults: defaults) == [event])

    // 上限ちょうどまで入っているところへ 1 件足すと、いちばん古いものが消える。
    let full = (0..<WatchBehaviorStore.maximumEventCount).map {
      WatchBehaviorEvent(videoID: videoID, startSeconds: Double($0), endSeconds: Double($0) + 1, kind: .skipped)
    }
    defaults.set(try JSONEncoder().encode(full), forKey: WatchBehaviorStore.defaultsKey)
    WatchBehaviorStore.record(event, defaults: defaults)
    let stored = WatchBehaviorStore.load(defaults: defaults)
    #expect(stored.count == WatchBehaviorStore.maximumEventCount)
    #expect(stored.first?.startSeconds == 1)
    #expect(stored.last == event)
  }

  @Test func autoRemixSessionUsesAcceptedScenesAndPerVideoSignals() throws {
    let suite = "AutoRemixTests.session.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let liked = video("liked.mp4")
    let other = video("other.mp4")
    let likedURL = URL(fileURLWithPath: "/tmp/remix-liked.mp4")
    let otherURL = URL(fileURLWithPath: "/tmp/remix-other.mp4")
    let urls = [liked.id: likedURL, other.id: otherURL]
    try AcceptedSceneStore.save(url: likedURL, candidates: [acceptedScene(30, 40, score: 0.3)], defaults: defaults)
    try AcceptedSceneStore.save(url: otherURL, candidates: [acceptedScene(10, 20, score: 0.3)], defaults: defaults)

    // 同じ秒数でも、別の動画のシグナルは混ざらない。
    let events = [
      WatchBehaviorEvent(videoID: liked.id, startSeconds: 32, endSeconds: 38, kind: .repeatedSegment),
      WatchBehaviorEvent(videoID: other.id, startSeconds: 5, endSeconds: 25, kind: .skipped),
    ]
    let session = try PlaybackTourSession.autoRemix(
      videos: [liked, other], urlForVideo: { urls[$0.id] }, favoriteIDs: [], events: events,
      seconds: 60, defaults: defaults)

    #expect(session.kind == .autoRemix)
    #expect(session.title == "おまかせリミックス")
    #expect(session.entries.count == 1)
    #expect(session.entries.first?.video.id == liked.id)
    #expect(session.entries.first?.start == 30)
    #expect(session.entries.first?.end == 40)

    #expect(throws: PlaybackTourError.self) {
      try PlaybackTourSession.autoRemix(
        videos: [other], urlForVideo: { _ in nil }, favoriteIDs: [], events: [], defaults: defaults)
    }
  }
}
