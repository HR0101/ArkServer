import AppKit
import Testing
@testable import ArkServer

/// テーマの色が，外観（黒基調／明るい側）に追従して，以前と同じ値を返すこと（#93）。
/// 以前は設定を読んで色を決めていたため，切り替えにはビューの作り直しが要った。
struct NeomorphicThemeTests {
  private struct Expected {
    let name: String
    let color: NSColor
    let dark: [Double]
    let light: [Double]
  }

  /// 以前の定義（isDarkBase ? 黒基調 : 明るい側）の値。[赤, 緑, 青, 不透明度]
  private static func gray(_ white: Double, _ alpha: Double = 1) -> [Double] { [white, white, white, alpha] }

  private static let table: [Expected] = [
    Expected(name: "canvas", color: NeomorphicTheme.canvasNS, dark: gray(0.093), light: gray(0.965)),
    Expected(name: "sidebar", color: NeomorphicTheme.sidebarNS, dark: gray(0.133), light: gray(0.925)),
    Expected(name: "rail", color: NeomorphicTheme.railNS, dark: gray(0.204), light: gray(0.895)),
    Expected(name: "card", color: NeomorphicTheme.cardNS, dark: gray(0.139), light: gray(1)),
    Expected(name: "control", color: NeomorphicTheme.controlNS, dark: gray(1, 0.085), light: gray(0, 0.055)),
    Expected(name: "controlSelected", color: NeomorphicTheme.controlSelectedNS, dark: gray(1, 0.17), light: gray(1)),
    Expected(name: "cardBorder", color: NeomorphicTheme.cardBorderNS, dark: gray(1, 0.08), light: gray(0, 0.07)),
    Expected(name: "surface", color: NeomorphicTheme.surfaceNS, dark: gray(1, 0.06), light: gray(0, 0.04)),
    Expected(name: "ink", color: NeomorphicTheme.inkNS, dark: gray(0.93), light: gray(0.10)),
    Expected(name: "muted", color: NeomorphicTheme.mutedNS, dark: gray(0.62), light: gray(0.42)),
    Expected(name: "accent", color: NeomorphicTheme.accentNS, dark: [0.33, 0.60, 1.0, 1], light: [0.0, 0.40, 0.92, 1]),
    Expected(name: "separator", color: NeomorphicTheme.separatorNS, dark: gray(1, 0.08), light: gray(0, 0.08)),
    Expected(name: "selection", color: NeomorphicTheme.selectionNS, dark: gray(1, 0.09), light: gray(0, 0.08)),
    Expected(name: "hover", color: NeomorphicTheme.hoverNS, dark: gray(1, 0.05), light: gray(0, 0.045)),
    Expected(name: "shadow", color: NeomorphicTheme.shadowNS, dark: gray(0, 0.5), light: gray(0, 0.12))
  ]

  /// 指定した外観で解決した色を，sRGB の [赤, 緑, 青, 不透明度] で返す。
  private func resolved(_ color: NSColor, _ name: NSAppearance.Name) -> [Double] {
    var result: [Double] = []
    NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
      let value = color.usingColorSpace(.sRGB)!
      result = [value.redComponent, value.greenComponent, value.blueComponent, value.alphaComponent].map(Double.init)
    }
    return result
  }

  private func isClose(_ a: [Double], _ b: [Double]) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 0.0001 }
  }

  @Test func everyTokenKeepsItsPreviousValueInBothAppearances() {
    for item in Self.table {
      #expect(isClose(resolved(item.color, .darkAqua), item.dark), "\(item.name) の黒基調の値が変わっています")
      #expect(isClose(resolved(item.color, .aqua), item.light), "\(item.name) の明るい側の値が変わっています")
    }
  }

  @Test func theSameColorFollowsTheAppearanceItIsResolvedIn() {
    // 同じ色の値が，外観によって切り替わる（設定を読んでいるだけなら，どちらで解決しても同じになる）
    for item in Self.table {
      #expect(!isClose(resolved(item.color, .darkAqua), resolved(item.color, .aqua)), "\(item.name) が外観に追従していません")
    }
  }

  @Test func theWindowColorsFollowTheWindowAppearance() {
    // ウィンドウの背景色は NSColor のまま渡す。ウィンドウの外観が変われば，色も変わる
    #expect(isClose(resolved(NeomorphicTheme.railNS, .darkAqua), Self.gray(0.204)))
    #expect(isClose(resolved(NeomorphicTheme.canvasNS, .aqua), Self.gray(0.965)))
  }
}
