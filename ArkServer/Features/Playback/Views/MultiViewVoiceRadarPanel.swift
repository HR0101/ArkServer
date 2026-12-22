import SwiftUI

/// 同時再生の声紋レーダー（#151）。タイルごとに，人の声の大きさを色分けしたレーンで共通の時間軸に並べる。
///
/// 再生位置の線は別の小さな View（`VoiceRadarPlayhead`）が描く。再生位置は絶えず変わるので，
/// レーン全体を描き直さずに済むようにしている。
struct MultiViewVoiceRadarPanel: View {
    let viewModel: MultiVideoPlayerViewModel

    /// レーンを何列に区切って描くか。
    private static let columns = 240
    private static let laneHeight: CGFloat = 16

    /// タイルごとのレーンの色（番号順）。
    static let laneColors: [Color] = [
        .orange, .teal, .pink, .yellow, .mint, .purple, .cyan, .red, .green,
    ]

    static func laneColor(for index: Int) -> Color {
        laneColors[index % laneColors.count]
    }

    var body: some View {
        let featured = Set(viewModel.directorLayout?.featuredIndices ?? [])
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Label("声紋レーダー", systemImage: "waveform.and.person.filled")
                    .font(.appCaptionStrong)
                if viewModel.isAnalyzingVoice {
                    ProgressView()
                        .controlSize(.mini)
                    Text("声を解析中…")
                        .font(.appMicro)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            ForEach(viewModel.tileAudio) { tile in
                let index = tile.id
                HStack(spacing: 6) {
                    Text("\(index + 1)")
                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                        .foregroundStyle(featured.contains(index) ? Color.black : Color.white)
                        .frame(width: 18, height: 16)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(featured.contains(index) ? Self.laneColor(for: index) : .white.opacity(0.15))
                        )
                        .help(featured.contains(index) ? "オートディレクターが大きく映している動画" : tile.title)
                    VoiceRadarLane(
                        levels: viewModel.voiceLaneLevels(playerIndex: index, columns: Self.columns),
                        color: Self.laneColor(for: index)
                    )
                    .frame(height: Self.laneHeight)
                    .overlay {
                        VoiceRadarPlayhead(viewModel: viewModel)
                    }
                    .accessibilityElement()
                    .accessibilityLabel("\(index + 1)番の声の大きさ")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .playerPanel(cornerRadius: 14)
        .environment(\.colorScheme, .dark)
    }
}

/// レーン 1 本。高さ `0...1` の列を棒で描く。まだ解析していない列（nil）は薄い点線で示す。
private struct VoiceRadarLane: View {
    let levels: [Float?]
    let color: Color

    var body: some View {
        Canvas { context, size in
            let background = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 3)
            context.fill(background, with: .color(.white.opacity(0.06)))
            guard !levels.isEmpty else { return }
            let columnWidth = size.width / CGFloat(levels.count)
            var analyzed = Path()
            var pending = Path()
            for (column, level) in levels.enumerated() {
                let x = CGFloat(column) * columnWidth
                if let level {
                    let height = max(1, CGFloat(level) * size.height)
                    analyzed.addRect(CGRect(x: x, y: (size.height - height) / 2, width: max(columnWidth - 0.5, 0.5), height: height))
                } else {
                    pending.addRect(CGRect(x: x, y: size.height / 2 - 0.5, width: max(columnWidth * 0.5, 0.5), height: 1))
                }
            }
            context.fill(analyzed, with: .color(color))
            context.fill(pending, with: .color(.white.opacity(0.2)))
        }
    }
}

/// 再生位置の線。
private struct VoiceRadarPlayhead: View {
    let viewModel: MultiVideoPlayerViewModel

    var body: some View {
        GeometryReader { proxy in
            let fraction = viewModel.commonDuration > 0
                ? min(max(viewModel.commonCurrentTime / viewModel.commonDuration, 0), 1)
                : 0
            Rectangle()
                .fill(.white)
                .frame(width: 1.5)
                .offset(x: proxy.size.width * fraction)
        }
        .allowsHitTesting(false)
    }
}
