import Foundation

/// スマートアルバムの条件結合方式（#121）。
nonisolated enum SmartAlbumMatchMode: String, Codable, CaseIterable, Hashable, Sendable {
  case all
  case any

  var displayName: String {
    switch self {
    case .all: return "すべて一致（AND）"
    case .any: return "いずれかに一致（OR）"
    }
  }
}

/// スマートアルバムの抽出条件（#121）。
nonisolated enum SmartAlbumCondition: Codable, Equatable, Hashable, Sendable {
  case tagContains(String)
  case minRating(Int)
  case maxRating(Int)
  case minDurationSeconds(Double)
  case maxDurationSeconds(Double)
  case isFavorite(Bool)
  case mediaType(MediaType)
  case filenameContains(String)
}

/// WebSyncStore 経由で同期可能なスマートアルバム定義。
nonisolated struct SmartAlbumRule: Codable, Equatable, Identifiable, Hashable, Sendable {
  let id: UUID
  var name: String
  var matchMode: SmartAlbumMatchMode
  var conditions: [SmartAlbumCondition]
  var updatedAt: Double
  var isDeleted: Bool

  init(
    id: UUID = UUID(),
    name: String,
    matchMode: SmartAlbumMatchMode = .all,
    conditions: [SmartAlbumCondition],
    updatedAt: Double = Date().timeIntervalSince1970 * 1000,
    isDeleted: Bool = false
  ) {
    self.id = id
    self.name = name
    self.matchMode = matchMode
    self.conditions = conditions
    self.updatedAt = updatedAt
    self.isDeleted = isDeleted
  }

  private enum CodingKeys: String, CodingKey {
    case id, name, matchMode, conditions, updatedAt, isDeleted
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(UUID.self, forKey: .id)
    name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
    matchMode = try c.decodeIfPresent(SmartAlbumMatchMode.self, forKey: .matchMode) ?? .all
    conditions = try c.decodeIfPresent([SmartAlbumCondition].self, forKey: .conditions) ?? []
    updatedAt = try c.decodeIfPresent(Double.self, forKey: .updatedAt) ?? 0
    isDeleted = try c.decodeIfPresent(Bool.self, forKey: .isDeleted) ?? false
  }
}

/// タグ正規化・星評価クランプ・スマートアルバム評価を行う純粋関数群（#121）。
nonisolated enum SmartAlbumEvaluator: Sendable {
  static func normalizeTag(_ raw: String) -> String? {
    var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    while trimmed.hasPrefix("#") {
      trimmed.removeFirst()
    }
    trimmed = trimmed
      .split(whereSeparator: { $0.isWhitespace })
      .joined(separator: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  static func normalizeTags(_ rawTags: [String]) -> [String] {
    var seen = Set<String>()
    var result: [String] = []
    for raw in rawTags {
      guard let normalized = normalizeTag(raw) else { continue }
      let key = normalized.lowercased()
      if seen.insert(key).inserted {
        result.append(normalized)
      }
    }
    return result
  }

  static func clampRating(_ rating: Int) -> Int {
    min(max(rating, 0), 5)
  }

  static func matches(
    video: VideoItem,
    rule: SmartAlbumRule,
    tags: [String],
    rating: Int,
    isFavorite: Bool
  ) -> Bool {
    guard !video.isInTrash, !rule.isDeleted, !rule.conditions.isEmpty else {
      return false
    }

    func evaluate(_ condition: SmartAlbumCondition) -> Bool {
      switch condition {
      case .tagContains(let query):
        guard let normalized = normalizeTag(query) else { return false }
        return tags.contains { $0.localizedStandardContains(normalized) }
      case .minRating(let minStars):
        return clampRating(rating) >= clampRating(minStars)
      case .maxRating(let maxStars):
        return clampRating(rating) <= clampRating(maxStars)
      case .minDurationSeconds(let minSec):
        return video.duration >= minSec
      case .maxDurationSeconds(let maxSec):
        return video.duration <= maxSec
      case .isFavorite(let expected):
        return isFavorite == expected
      case .mediaType(let expectedType):
        return video.mediaType == expectedType
      case .filenameContains(let query):
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return video.originalFilename.localizedStandardContains(trimmed)
      }
    }

    switch rule.matchMode {
    case .all:
      return rule.conditions.allSatisfy(evaluate)
    case .any:
      return rule.conditions.contains(where: evaluate)
    }
  }

  static func filter(
    videos: [VideoItem],
    rule: SmartAlbumRule,
    tagsByVideoID: [UUID: [String]],
    ratingsByVideoID: [UUID: Int],
    favoriteIDs: Set<UUID>
  ) -> [VideoItem] {
    videos.filter { video in
      matches(
        video: video,
        rule: rule,
        tags: tagsByVideoID[video.id] ?? [],
        rating: ratingsByVideoID[video.id] ?? 0,
        isFavorite: favoriteIDs.contains(video.id)
      )
    }
  }
}
