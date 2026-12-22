import Foundation

/// 系譜のレシピに出てくる元動画を，いまのライブラリの項目と結びつける（#136）。
nonisolated enum MediaLineageSources {
  /// レシピの元動画ごとに，ライブラリに残っている実体（ファイルの場所と長さ）を集める。
  /// ライブラリから消えた元動画や，ゴミ箱の中の元動画，実ファイルが見つからない元動画は含めない
  /// （FCPXML では名前だけの素材になる）。
  static func timelineSources(
    for recipe: MediaRecipe,
    videos: [VideoItem],
    fileURL: (VideoItem) -> URL?
  ) -> [UUID: TimelineSourceMedia] {
    let wanted = Set(recipe.segments.map(\.sourceVideoID))
    var result: [UUID: TimelineSourceMedia] = [:]
    for item in videos where wanted.contains(item.id) && !item.isInTrash {
      guard let url = fileURL(item) else { continue }
      result[item.id] = TimelineSourceMedia(fileURL: url, durationSeconds: item.duration)
    }
    return result
  }
}
