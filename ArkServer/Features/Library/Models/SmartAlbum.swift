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

// MARK: - 編集画面用の条件の種類と表示

/// 条件の種類。編集画面で「何で絞るか」を選ぶために使う。
nonisolated enum SmartAlbumConditionKind: String, CaseIterable, Identifiable, Hashable, Sendable {
  case tagContains
  case minRating
  case maxRating
  case minDuration
  case maxDuration
  case isFavorite
  case mediaType
  case filenameContains

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .tagContains: return "タグ"
    case .minRating: return "星の数（以上）"
    case .maxRating: return "星の数（以下）"
    case .minDuration: return "長さ（以上）"
    case .maxDuration: return "長さ（以下）"
    case .isFavorite: return "お気に入り"
    case .mediaType: return "種類"
    case .filenameContains: return "ファイル名"
    }
  }

  /// 種類を切り替えたときの初期値。
  var defaultCondition: SmartAlbumCondition {
    switch self {
    case .tagContains: return .tagContains("")
    case .minRating: return .minRating(3)
    case .maxRating: return .maxRating(5)
    case .minDuration: return .minDurationSeconds(60)
    case .maxDuration: return .maxDurationSeconds(600)
    case .isFavorite: return .isFavorite(true)
    case .mediaType: return .mediaType(.video)
    case .filenameContains: return .filenameContains("")
    }
  }
}

extension SmartAlbumCondition {
  nonisolated var kind: SmartAlbumConditionKind {
    switch self {
    case .tagContains: return .tagContains
    case .minRating: return .minRating
    case .maxRating: return .maxRating
    case .minDurationSeconds: return .minDuration
    case .maxDurationSeconds: return .maxDuration
    case .isFavorite: return .isFavorite
    case .mediaType: return .mediaType
    case .filenameContains: return .filenameContains
    }
  }

  /// 文字が空など，判定しても何にも一致しない条件か。保存の前に知らせるために使う。
  nonisolated var isIncomplete: Bool {
    switch self {
    case .tagContains(let text):
      return SmartAlbumEvaluator.normalizeTag(text) == nil
    case .filenameContains(let text):
      return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    default:
      return false
    }
  }

  /// 一覧の見出しの下に出す，条件の短い説明。
  nonisolated var summary: String {
    switch self {
    case .tagContains(let text):
      return "タグ「\(SmartAlbumEvaluator.normalizeTag(text) ?? text)」"
    case .minRating(let stars):
      return "★\(SmartAlbumEvaluator.clampRating(stars))以上"
    case .maxRating(let stars):
      return "★\(SmartAlbumEvaluator.clampRating(stars))以下"
    case .minDurationSeconds(let seconds):
      return "\(SmartAlbumCondition.minutesText(seconds))以上"
    case .maxDurationSeconds(let seconds):
      return "\(SmartAlbumCondition.minutesText(seconds))以下"
    case .isFavorite(let on):
      return on ? "お気に入り" : "お気に入り以外"
    case .mediaType(let type):
      return type == .video ? "動画" : "画像"
    case .filenameContains(let text):
      return "ファイル名に「\(text.trimmingCharacters(in: .whitespacesAndNewlines))」"
    }
  }

  /// 秒を「90秒」「5分」「1分30秒」の形にする。
  nonisolated static func minutesText(_ seconds: Double) -> String {
    let total = max(0, Int(seconds.rounded()))
    let minutes = total / 60
    let rest = total % 60
    if minutes == 0 { return "\(rest)秒" }
    return rest == 0 ? "\(minutes)分" : "\(minutes)分\(rest)秒"
  }
}

extension SmartAlbumRule {
  /// 条件をまとめた1行の説明（「★4以上 かつ タグ「ライブ」」など）。
  nonisolated var summary: String {
    guard !conditions.isEmpty else { return "条件がありません" }
    let joiner = matchMode == .all ? " かつ " : " または "
    return conditions.map(\.summary).joined(separator: joiner)
  }
}

/// 星評価の表示（「★★★☆☆」）。
nonisolated enum RatingFormatting: Sendable {
  static func stars(_ rating: Int) -> String {
    let clamped = SmartAlbumEvaluator.clampRating(rating)
    return String(repeating: "★", count: clamped) + String(repeating: "☆", count: 5 - clamped)
  }
}

/// スマートアルバムの編集中の内容。保存してよいかの判定と，保存する形への変換を受け持つ。
nonisolated struct SmartAlbumDraft: Equatable, Sendable {
  var name: String
  var matchMode: SmartAlbumMatchMode
  var conditions: [SmartAlbumCondition]

  /// 新しく作るときの初期値（よく使う「★4以上」を 1 つ入れておく）。
  init() {
    name = ""
    matchMode = .all
    conditions = [.minRating(4)]
  }

  init(rule: SmartAlbumRule) {
    name = rule.name
    matchMode = rule.matchMode
    conditions = rule.conditions
  }

  /// 保存できない理由。nil なら保存できる。
  var validationMessage: String? {
    if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return "名前を入力してください"
    }
    if conditions.isEmpty {
      return "条件を1つ以上追加してください"
    }
    if conditions.contains(where: \.isIncomplete) {
      return "空欄の条件があります"
    }
    return nil
  }

  /// 保存する形。名前の前後の空白を落とし，タグの条件は付けるときと同じ形にそろえる。
  func makeRule(id: UUID) -> SmartAlbumRule {
    let cleaned: [SmartAlbumCondition] = conditions.map { condition in
      switch condition {
      case .tagContains(let text):
        return .tagContains(SmartAlbumEvaluator.normalizeTag(text) ?? text)
      case .filenameContains(let text):
        return .filenameContains(text.trimmingCharacters(in: .whitespacesAndNewlines))
      case .minRating(let stars):
        return .minRating(SmartAlbumEvaluator.clampRating(stars))
      case .maxRating(let stars):
        return .maxRating(SmartAlbumEvaluator.clampRating(stars))
      case .minDurationSeconds(let seconds):
        return .minDurationSeconds(max(0, seconds))
      case .maxDurationSeconds(let seconds):
        return .maxDurationSeconds(max(0, seconds))
      default:
        return condition
      }
    }
    return SmartAlbumRule(
      id: id,
      name: name.trimmingCharacters(in: .whitespacesAndNewlines),
      matchMode: matchMode,
      conditions: cleaned
    )
  }
}
