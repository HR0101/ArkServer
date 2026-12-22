import CoreGraphics
import Foundation

/// サイドバーの幅・行幅のレイアウト定数とリサイズ計算（#116）。
nonisolated enum SidebarLayoutMetrics: Sendable {
  static let minWidth: CGFloat = 220
  static let defaultWidth: CGFloat = 288
  static let maxWidth: CGFloat = 440
  static let contentHorizontalPadding: CGFloat = 10
  static let scrollbarAllowance: CGFloat = 15

  static let widthDefaultsKey = "ui.sidebarWidth"
  static let collapsedSectionsDefaultsKey = "ui.sidebarCollapsedSections"

  /// 非有限値や範囲外を防ぎつつ、`minWidth...maxWidth` の範囲へ丸める。
  static func clampedWidth(_ width: CGFloat) -> CGFloat {
    guard width.isFinite else { return defaultWidth }
    return min(max(width, minWidth), maxWidth)
  }

  /// ドラッグ開始時の幅と水平移動量から、新しいサイドバー幅を計算する。
  static func resizedWidth(startingAt baseWidth: CGFloat, translationX: CGFloat) -> CGFloat {
    let base = clampedWidth(baseWidth)
    guard translationX.isFinite else { return base }
    return clampedWidth(base + translationX)
  }

  /// 列幅からスクロール領域内の行幅を算出する（既定幅 `288pt` のとき `253pt`）。
  static func rowWidth(forColumnWidth columnWidth: CGFloat) -> CGFloat {
    let inset = contentHorizontalPadding * 2 + scrollbarAllowance
    return max(160, clampedWidth(columnWidth) - inset)
  }
}

/// サイドバー内のアルバムツリー区分。用途別の折りたたみ整理に使う。
nonisolated enum SidebarAlbumSection: String, CaseIterable, Codable, Hashable, Sendable {
  case videos
  case photos
  /// タグ・星の数などの条件で中身が決まるアルバム（#121）。
  case smart

  var displayTitle: String {
    switch self {
    case .videos: return "動画アルバム"
    case .photos: return "画像アルバム"
    case .smart: return "スマートアルバム"
    }
  }

  var symbolName: String {
    switch self {
    case .videos: return "film.stack"
    case .photos: return "photo.stack"
    case .smart: return "sparkles.rectangle.stack"
    }
  }
}
