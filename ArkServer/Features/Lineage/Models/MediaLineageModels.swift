import Foundation

/// 生成・派生メディアの種別（#136）。
nonisolated enum MediaLineageKind: String, Codable, CaseIterable, Hashable, Sendable {
  case sceneClip
  case musicVideo
  case proxy
  case manualEdit

  /// 画面に出す種別名。
  var displayName: String {
    switch self {
    case .sceneClip: return "シーンの切り出し"
    case .musicVideo: return "ミュージックビデオ"
    case .proxy: return "プロキシ"
    case .manualEdit: return "手動編集"
    }
  }
}

/// 生成タイムライン上の 1 区間を表す非破壊レシピ要素。
nonisolated struct MediaSourceSegment: Codable, Equatable, Hashable, Sendable {
  let sourceVideoID: UUID
  let sourceFilename: String
  let sourceStartSeconds: Double
  let durationSeconds: Double
  let timelineStartSeconds: Double

  var timelineEndSeconds: Double {
    timelineStartSeconds + max(0, durationSeconds)
  }
}

/// 切り出しクリップや MV 書き出しを再編集・再生成できる非破壊レシピ。
nonisolated struct MediaRecipe: Codable, Equatable, Sendable {
  let kind: MediaLineageKind
  let title: String
  let frameRate: Double
  let width: Int
  let height: Int
  let audioSourcePath: String?
  let segments: [MediaSourceSegment]
  let parameters: [String: String]
  let createdAt: Date

  static func from(
    cutPlan: CutPlan,
    title: String,
    sourceFilenames: [UUID: String],
    render: MusicVideoRenderSettings,
    audioSourcePath: String? = nil,
    parameters: [String: String] = [:],
    createdAt: Date = Date()
  ) -> MediaRecipe {
    let segments = cutPlan.cuts.map { cut in
      MediaSourceSegment(
        sourceVideoID: cut.videoID,
        sourceFilename: sourceFilenames[cut.videoID] ?? "\(cut.videoID.uuidString).mp4",
        sourceStartSeconds: cut.sourceStart,
        durationSeconds: cut.duration,
        timelineStartSeconds: cut.timelineStart
      )
    }
    return MediaRecipe(
      kind: .musicVideo,
      title: title,
      frameRate: Double(max(1, render.framesPerSecond)),
      width: render.width,
      height: render.height,
      audioSourcePath: audioSourcePath,
      segments: segments,
      parameters: parameters,
      createdAt: createdAt
    )
  }
}

/// 派生メディア（`outputVideoID`）と元素材・レシピの系譜レコード（#136）。
nonisolated struct MediaLineageRecord: Codable, Equatable, Identifiable, Sendable {
  let id: UUID
  let outputVideoID: UUID
  let outputFilename: String
  let parentVideoIDs: [UUID]
  let recipe: MediaRecipe
  let createdAt: Date

  init(
    id: UUID = UUID(),
    outputVideoID: UUID,
    outputFilename: String,
    parentVideoIDs: [UUID]? = nil,
    recipe: MediaRecipe,
    createdAt: Date = Date()
  ) {
    self.id = id
    self.outputVideoID = outputVideoID
    self.outputFilename = outputFilename
    if let parentVideoIDs {
      self.parentVideoIDs = parentVideoIDs
    } else {
      var seen = Set<UUID>()
      self.parentVideoIDs = recipe.segments.map(\.sourceVideoID).filter { seen.insert($0).inserted }
    }
    self.recipe = recipe
    self.createdAt = createdAt
  }
}
