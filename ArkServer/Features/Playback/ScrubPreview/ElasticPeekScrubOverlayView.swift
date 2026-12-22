// ArkServer/Features/Playback/ScrubPreview/ElasticPeekScrubOverlayView.swift

import SwiftUI

/// 長押しドラッグ中に表示される扇状フィルムストリッププレビュー UI (#139)。
struct ElasticPeekScrubOverlayView: View {
    let frames: [PeekStripFrame]
    let thumbnails: [Int: CGImage]
    let speedMultiplier: Double
    let anchorSeconds: Double
    let previewSeconds: Double
    /// フィルムストリップを引っぱっている量（pt）。離すと 0 へ弾んで戻る。
    let elasticOffset: Double
    let onCommit: () -> Void
    let onSnapBack: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Label(String(format: "%.2fx のぞき見", speedMultiplier), systemImage: "gauge.with.dots.needle.67percent")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())

                Text("\(formatTime(anchorSeconds)) → \(formatTime(previewSeconds))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())
            }

            ZStack {
                ForEach(frames) { frame in
                    stripCard(for: frame)
                        .rotationEffect(.degrees(frame.fanAngleDegrees))
                        .offset(
                            x: frame.horizontalOffsetRatio * 140,
                            y: abs(frame.horizontalOffsetRatio) * 14
                        )
                        .scaleEffect(frame.horizontalOffsetRatio == 0 ? 1.08 : 0.92)
                        .zIndex(frame.horizontalOffsetRatio == 0 ? 10 : 5 - abs(frame.horizontalOffsetRatio))
                }
            }
            .offset(x: elasticOffset)
            .animation(.spring(response: 0.28, dampingFraction: 0.72), value: frames)

            Text("⌥ を離すと元の位置へ戻ります")
                .font(.caption2)
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button("ここへ移動 (Space)", action: onCommit)
                    .buttonStyle(AppActionButtonStyle(isPrimary: true))
                Button("元の位置へ戻す", action: onSnapBack)
                    .buttonStyle(AppActionButtonStyle())
            }
            .controlSize(.small)
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .shadow(radius: 12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("エラスティック・ピークスクラブ")
    }

    @ViewBuilder
    private func stripCard(for frame: PeekStripFrame) -> some View {
        ZStack(alignment: .bottomLeading) {
            if let cgImage = thumbnails[frame.id] {
                Image(decorative: cgImage, scale: 1.0)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 128, height: 72)
                    .clipped()
            } else {
                Rectangle()
                    .fill(.quaternary)
                    .frame(width: 128, height: 72)
                    .overlay {
                        Image(systemName: "film")
                            .foregroundStyle(.secondary)
                    }
            }

            Text(formatTime(frame.seconds))
                .font(.caption2.monospacedDigit())
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 4))
                .foregroundStyle(.white)
                .padding(4)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(
                    frame.horizontalOffsetRatio == 0 ? Color.accentColor : Color.white.opacity(0.25),
                    lineWidth: frame.horizontalOffsetRatio == 0 ? 2 : 1
                )
        )
    }

    private func formatTime(_ seconds: Double) -> String {
        let clamped = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", clamped / 60, clamped % 60)
    }
}
