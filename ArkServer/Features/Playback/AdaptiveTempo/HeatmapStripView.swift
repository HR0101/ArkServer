import SwiftUI

/// シークバーの下に重ねる，視聴の記録の細い帯（#143）。
/// 長押し早送り・スキップした区間を暗い橙，見返し・お気に入りの区間を明るい黄で塗る。記録の無い区間は透明。
struct HeatmapStripView: View {
  let profile: VideoHeatmapProfile

  var body: some View {
    Canvas { context, size in
      let count = profile.boostCounts.count
      guard count > 0, size.width > 0 else { return }
      let binWidth = size.width / CGFloat(count)
      for index in 0..<count {
        let boosts = profile.boostCounts[index]
        let replays = profile.replayCounts.indices.contains(index) ? profile.replayCounts[index] : 0
        let delta = replays - boosts
        guard delta != 0 else { continue }
        // 1〜3 回で濃さが十分に変わるよう，回数を 0〜1 に丸める。
        let strength = min(1, abs(delta) / 3)
        let color: Color = delta > 0
          ? Color.yellow.opacity(0.35 + 0.55 * strength)
          : Color.orange.opacity(0.2 + 0.4 * strength)
        let rect = CGRect(x: CGFloat(index) * binWidth, y: 0, width: max(1, binWidth), height: size.height)
        context.fill(Path(rect), with: .color(color))
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}
