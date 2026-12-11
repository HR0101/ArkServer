import CoreGraphics
import Testing
@testable import ArkServer

/// リサイズ可能サイドバーの幅・行幅制約およびセクション整理（#116）。
struct SidebarLayoutMetricsTests {
  @Test func clampedWidthEnforcesBoundsAndHandlesNonFiniteInputs() {
    #expect(SidebarLayoutMetrics.clampedWidth(100) == SidebarLayoutMetrics.minWidth)
    #expect(SidebarLayoutMetrics.clampedWidth(SidebarLayoutMetrics.minWidth) == SidebarLayoutMetrics.minWidth)
    #expect(SidebarLayoutMetrics.clampedWidth(340) == 340)
    #expect(SidebarLayoutMetrics.clampedWidth(900) == SidebarLayoutMetrics.maxWidth)
    #expect(SidebarLayoutMetrics.clampedWidth(.nan) == SidebarLayoutMetrics.defaultWidth)
    #expect(SidebarLayoutMetrics.clampedWidth(.infinity) == SidebarLayoutMetrics.defaultWidth)
    #expect(SidebarLayoutMetrics.clampedWidth(-.infinity) == SidebarLayoutMetrics.defaultWidth)
  }

  @Test func resizedWidthAppliesTranslationAndClamps() {
    #expect(SidebarLayoutMetrics.resizedWidth(startingAt: 288, translationX: 60) == 348)
    #expect(SidebarLayoutMetrics.resizedWidth(startingAt: 288, translationX: -300) == SidebarLayoutMetrics.minWidth)
    #expect(SidebarLayoutMetrics.resizedWidth(startingAt: 288, translationX: 300) == SidebarLayoutMetrics.maxWidth)
    #expect(SidebarLayoutMetrics.resizedWidth(startingAt: 320, translationX: .nan) == 320)
  }

  @Test func rowWidthTracksColumnWidthAndMatchesDefault() {
    #expect(SidebarLayoutMetrics.rowWidth(forColumnWidth: SidebarLayoutMetrics.defaultWidth) == 253)
    #expect(SidebarLayoutMetrics.rowWidth(forColumnWidth: SidebarLayoutMetrics.minWidth) == 185)
    #expect(SidebarLayoutMetrics.rowWidth(forColumnWidth: SidebarLayoutMetrics.maxWidth) == 405)
  }

  @Test func sectionMetadataProvidesDistinctTitlesAndSymbols() {
    #expect(SidebarAlbumSection.videos.displayTitle == "動画アルバム")
    #expect(SidebarAlbumSection.photos.displayTitle == "画像アルバム")
    #expect(SidebarAlbumSection.videos.symbolName != SidebarAlbumSection.photos.symbolName)
  }
}
