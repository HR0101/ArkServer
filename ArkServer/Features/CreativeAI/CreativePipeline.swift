// ArkServer/Features/CreativeAI/CreativePipeline.swift

import Foundation

/// 元の動画を切り出さずに，区間だけで表したクリップ (#129)。
/// シーン抽出で採用した区間を MV の素材に渡すときや，おまかせリミックス (#135) の候補に使う。
nonisolated struct VirtualClipDraft: Codable, Equatable, Identifiable, Sendable {
  let id: UUID
  let sourceVideoID: UUID
  let startSeconds: Double
  let endSeconds: Double
  let label: String
  let score: Double

  init(
    id: UUID = UUID(),
    sourceVideoID: UUID,
    startSeconds: Double,
    endSeconds: Double,
    label: String,
    score: Double
  ) {
    self.id = id
    self.sourceVideoID = sourceVideoID
    self.startSeconds = startSeconds
    self.endSeconds = endSeconds
    self.label = label
    self.score = score
  }

  var durationSeconds: Double { max(0, endSeconds - startSeconds) }

  var range: ClosedRange<Double> { startSeconds...max(startSeconds, endSeconds) }

  /// 同じ動画の `other` と，短いほうの長さの半分以上が重なっているか。
  func substantiallyOverlaps(_ other: VirtualClipDraft) -> Bool {
    guard sourceVideoID == other.sourceVideoID else { return false }
    let overlap = min(endSeconds, other.endSeconds) - max(startSeconds, other.startSeconds)
    let shorter = min(durationSeconds, other.durationSeconds)
    return shorter > 0 && overlap >= shorter * 0.5
  }
}

/// シーン抽出 → 仮想クリップ → MV 素材への受け渡しの純粋ロジック (#129)。
///
/// シーン抽出は動画をファイルの場所で扱い，MV はライブラリの動画 ID で扱うので，その橋渡しもここで行う。
nonisolated enum CreativePipeline {
  /// MV の素材として使える最短の区間（秒）。これより短い区間はカットを取れないので送らない。
  static let minimumClipSeconds = 1.0

  /// シーン抽出の候補のうち，採用したものを仮想クリップにする。
  /// 動画の長さの範囲に収め，短すぎる区間や壊れた値は捨てる。並びは動画内の位置順。
  static func drafts(
    fromAccepted candidates: [CandidateSegment],
    videoID: UUID,
    videoDuration: Double
  ) -> [VirtualClipDraft] {
    candidates.compactMap { candidate -> VirtualClipDraft? in
      guard candidate.userLabel == .accepted,
            candidate.startTime.isFinite, candidate.endTime.isFinite else { return nil }
      let upper = videoDuration.isFinite && videoDuration > 0 ? videoDuration : candidate.endTime
      let start = max(0, candidate.startTime)
      let end = min(upper, candidate.endTime)
      guard end - start >= minimumClipSeconds else { return nil }
      return VirtualClipDraft(
        sourceVideoID: videoID,
        startSeconds: start,
        endSeconds: end,
        label: candidate.reason.first ?? "採用シーン",
        score: candidate.score
      )
    }
    .sorted { $0.startSeconds < $1.startSeconds }
  }

  /// 受け取り済みのクリップへ新しいクリップを足す。同じ動画で大きく重なる区間は，後から来たほうで置き換える。
  static func merging(_ existing: [VirtualClipDraft], with incoming: [VirtualClipDraft]) -> [VirtualClipDraft] {
    var result = existing.filter { old in !incoming.contains { $0.substantiallyOverlaps(old) } }
    for clip in incoming where !result.contains(where: { $0.substantiallyOverlaps(clip) }) {
      result.append(clip)
    }
    return result
  }

  /// クリップを動画ごとの区間の一覧にまとめる（MV の素材 `ClipPoolSource.segments` に渡す形）。
  static func segmentsByVideo(_ clips: [VirtualClipDraft]) -> [UUID: [ClosedRange<Double>]] {
    var result: [UUID: [ClosedRange<Double>]] = [:]
    for clip in clips where clip.durationSeconds > 0 {
      result[clip.sourceVideoID, default: []].append(clip.range)
    }
    return result.mapValues { $0.sorted { $0.lowerBound < $1.lowerBound } }
  }

  /// シーン抽出で開いている動画（ファイルの場所）に当たる，ライブラリの動画を探す。
  /// - Parameters:
  ///   - sourceKey: `AcceptedSceneStore.sourceKey(_:)` で作った，動画ファイルの場所のキー。
  ///   - preferred: 先に確かめる動画（解析画面を開いたときの動画）。キーが一致すればそれを使う。
  ///   - videos: ライブラリの動画。
  ///   - keyForVideo: 動画の実ファイルのキー。ファイルが無ければ nil。
  static func libraryVideo(
    matching sourceKey: String,
    preferred: VideoItem?,
    in videos: [VideoItem],
    keyForVideo: (VideoItem) -> String?
  ) -> VideoItem? {
    if let preferred, keyForVideo(preferred) == sourceKey { return preferred }
    return videos.first { item in
      item.mediaType == .video && !item.isInTrash && keyForVideo(item) == sourceKey
    }
  }
}
