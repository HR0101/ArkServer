// ArkServer/Features/CreativeAI/AutoRemixPreferenceLearner.swift

import Foundation

/// ユーザーのローカル視聴シグナル種別 (#135)。
nonisolated enum WatchBehaviorSignalKind: String, Codable, Equatable, Sendable {
  /// 戻って見直した区間。
  case repeatedSegment
  /// 先へ飛ばした区間。
  case skipped
  /// 「場面を保存」でストックした区間。
  case favorited
}

/// 視聴行動ログ 1 件。どの動画のどの区間の出来事かを持つ。
nonisolated struct WatchBehaviorEvent: Codable, Equatable, Sendable {
  let videoID: UUID
  let startSeconds: Double
  let endSeconds: Double
  let kind: WatchBehaviorSignalKind
  let weight: Double
  let recordedAt: Date

  init(
    videoID: UUID,
    startSeconds: Double,
    endSeconds: Double,
    kind: WatchBehaviorSignalKind,
    weight: Double = 1,
    recordedAt: Date = Date()
  ) {
    self.videoID = videoID
    self.startSeconds = min(startSeconds, endSeconds)
    self.endSeconds = max(startSeconds, endSeconds)
    self.kind = kind
    self.weight = weight
    self.recordedAt = recordedAt
  }
}

/// 再生中のシーク（移動）から，視聴シグナルを読み取る (#135)。
nonisolated enum WatchBehaviorSignalDetector {
  /// これ以上戻ったら「見直した」とみなす（秒）。数秒の微調整は数えない。
  static let minimumRewindSeconds = 2.0
  /// これより大きく戻ったときは，見直しではなく別の場所へ移っただけとみなす（秒）。
  static let maximumRewindSeconds = 60.0
  /// これ以上進んだら「飛ばした」とみなす（秒）。
  static let minimumSkipSeconds = 5.0

  /// `from` 秒から `to` 秒へ移ったときのシグナル。どちらにも当たらなければ nil。
  static func event(
    videoID: UUID,
    seekFrom from: Double,
    to: Double,
    duration: Double,
    at date: Date = Date()
  ) -> WatchBehaviorEvent? {
    guard from.isFinite, to.isFinite else { return nil }
    let upper = duration.isFinite && duration > 0 ? duration : max(from, to)
    let start = min(max(0, min(from, to)), upper)
    let end = min(max(0, max(from, to)), upper)
    guard end > start else { return nil }
    let delta = to - from
    if delta <= -minimumRewindSeconds, -delta <= maximumRewindSeconds {
      return WatchBehaviorEvent(videoID: videoID, startSeconds: start, endSeconds: end, kind: .repeatedSegment, recordedAt: date)
    }
    if delta >= minimumSkipSeconds {
      return WatchBehaviorEvent(videoID: videoID, startSeconds: start, endSeconds: end, kind: .skipped, recordedAt: date)
    }
    return nil
  }
}

/// 視聴行動をもとに，好みの場面を時間内に収まるようつなぐリミックスを編成する (#135)。
///
/// 動画ごとのシグナルだけを，その動画の候補区間に効かせる（別の動画の同じ秒数には効かせない）。
nonisolated struct AutoRemixPreferenceLearner: Equatable, Sendable {
  /// シグナルの区間の前後この秒数までを，候補区間と重なるとみなす。
  static let neighborhoodSeconds = 2.0
  /// お気に入りの動画の区間に足す点。
  static let favoriteVideoBoost = 0.3
  /// シグナルから候補区間を作るときの長さの範囲（秒）。
  static let signalClipSecondsRange: ClosedRange<Double> = 4...20

  private(set) var events: [WatchBehaviorEvent]

  init(events: [WatchBehaviorEvent] = []) {
    self.events = events
  }

  mutating func record(_ event: WatchBehaviorEvent) {
    events.append(event)
  }

  /// 区間の好みの度合い。見直し・保存で上がり，飛ばしで下がる。同じ動画のシグナルだけを数える。
  func preferenceBoost(for clip: VirtualClipDraft) -> Double {
    var boost = 0.0
    for event in events where event.videoID == clip.sourceVideoID {
      guard event.endSeconds >= clip.startSeconds - Self.neighborhoodSeconds,
            event.startSeconds <= clip.endSeconds + Self.neighborhoodSeconds else { continue }
      switch event.kind {
      case .repeatedSegment: boost += 0.45 * event.weight
      case .favorited: boost += 0.65 * event.weight
      case .skipped: boost -= 0.75 * event.weight
      }
    }
    return boost
  }

  /// 候補区間を好みの順に選び，合計が `targetTotalDurationSeconds` 秒以内に収まるリミックスを作る。
  ///
  /// - 点が 0 以下（飛ばしてばかりの区間）は使わない。
  /// - 同じ動画で大きく重なる区間は，点の高いほうだけを使う。
  /// - 並びは，いちばん点の高い区間を持つ動画から順に，動画の中では位置の順。
  func composeAutoRemix(
    candidates: [VirtualClipDraft],
    favoriteVideoIDs: Set<UUID> = [],
    targetTotalDurationSeconds: Double = 180
  ) -> [VirtualClipDraft] {
    let ranked = candidates
      .filter { $0.durationSeconds > 0 }
      .map { clip -> (clip: VirtualClipDraft, rank: Double) in
        let favorite = favoriteVideoIDs.contains(clip.sourceVideoID) ? Self.favoriteVideoBoost : 0
        return (clip, clip.score + preferenceBoost(for: clip) + favorite)
      }
      .filter { $0.rank > 0 }
      .sorted { $0.rank > $1.rank }

    var picked: [VirtualClipDraft] = []
    var total = 0.0
    for entry in ranked {
      guard total + entry.clip.durationSeconds <= targetTotalDurationSeconds || picked.isEmpty else { continue }
      guard !picked.contains(where: { $0.substantiallyOverlaps(entry.clip) }) else { continue }
      picked.append(entry.clip)
      total += entry.clip.durationSeconds
    }

    var videoOrder: [UUID] = []
    for clip in picked where !videoOrder.contains(clip.sourceVideoID) {
      videoOrder.append(clip.sourceVideoID)
    }
    return videoOrder.flatMap { videoID in
      picked.filter { $0.sourceVideoID == videoID }.sorted { $0.startSeconds < $1.startSeconds }
    }
  }

  /// 見直した・保存した区間そのものを，候補区間にする（シーン抽出をしていない動画でもリミックスに入れるため）。
  /// 長さは `signalClipSecondsRange` に収める（短ければ前後に広げ，長ければ中央を切り出す）。
  /// - Parameter durationForVideo: 動画の長さ。対象外の動画は nil を返す（その動画の区間は作らない）。
  func signalClips(durationForVideo: (UUID) -> Double?) -> [VirtualClipDraft] {
    events.compactMap { event -> VirtualClipDraft? in
      guard event.kind != .skipped, let duration = durationForVideo(event.videoID),
            duration.isFinite, duration > 0 else { return nil }
      let center = (event.startSeconds + event.endSeconds) / 2
      let wanted = min(max(event.endSeconds - event.startSeconds, Self.signalClipSecondsRange.lowerBound),
        Self.signalClipSecondsRange.upperBound)
      let length = min(duration, wanted)
      let start = min(max(0, center - length / 2), duration - length)
      return VirtualClipDraft(
        sourceVideoID: event.videoID,
        startSeconds: start,
        endSeconds: start + length,
        label: event.kind == .favorited ? "保存した場面" : "見直した場面",
        score: 0.2
      )
    }
  }
}

/// 視聴シグナルの保存先 (#135)。アプリを終えても学習した内容を残す。
/// 端末ごとの好みなので，ほかの端末とは同期しない。
enum WatchBehaviorStore {
  nonisolated static let defaultsKey = "playback.watchBehavior.v1"
  /// 保存する件数の上限。超えたら古いものから捨てる。
  static let maximumEventCount = 3000

  static func load(defaults: UserDefaults = .standard) -> [WatchBehaviorEvent] {
    guard let data = defaults.data(forKey: defaultsKey) else { return [] }
    return (try? JSONDecoder().decode([WatchBehaviorEvent].self, from: data)) ?? []
  }

  static func record(_ event: WatchBehaviorEvent, defaults: UserDefaults = .standard) {
    var events = load(defaults: defaults)
    events.append(event)
    if events.count > maximumEventCount {
      events.removeFirst(events.count - maximumEventCount)
    }
    guard let data = try? JSONEncoder().encode(events) else { return }
    defaults.set(data, forKey: defaultsKey)
  }
}
