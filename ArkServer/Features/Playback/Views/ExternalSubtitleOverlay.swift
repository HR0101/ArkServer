import SwiftUI

/// 外部の字幕ファイルの字幕を，動画の下寄りに重ねて出す。
/// タップやドラッグは奪わない（動画の操作はそのまま効く）。
struct ExternalSubtitleOverlay: View {
    /// @Observable なので，body で読んだ項目（字幕の一覧）だけが追跡される（#109）。
    let subtitles: ExternalSubtitleController
    /// いまの再生位置（秒）。
    let time: Double

    /// 下の操作帯（シークバーなど）に隠れない高さ。
    private static let bottomClearance: CGFloat = 112
    /// 画面幅に対する最大幅の割合。
    private static let maxWidthRatio: CGFloat = 0.8

    var body: some View {
        GeometryReader { proxy in
            if let text = subtitles.text(at: time) {
                Text(text)
                    .font(.system(size: Self.fontSize(forHeight: proxy.size.height), weight: .semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .shadow(color: .black.opacity(0.9), radius: 2, x: 0, y: 1)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .frame(maxWidth: proxy.size.width * Self.maxWidthRatio)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, Self.bottomClearance)
                    .accessibilityLabel("字幕: \(text)")
            }
        }
        .allowsHitTesting(false)
    }

    /// 動画領域の高さに合わせた文字の大きさ（小さい窓でも読め，大きい画面でも大きすぎない）。
    static func fontSize(forHeight height: CGFloat) -> CGFloat {
        min(max(height * 0.035, 14), 34)
    }
}
