import SwiftUI

/// 長押しで速く再生している間だけ，動画の上部中央に「2x ▶▶」を出す．
///
/// コントローラーだけを監視する小さなビューに分け，表示の切り替えで再生画面全体を描き直さないようにする．
struct HoldBoostIndicatorOverlay: View {
    /// @Observable（#109）。body で読んだ倍率だけが追跡される。
    let controller: HoldBoostController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 出し入れのフェード時間（秒）．
    private let fadeDuration: Double = 0.15

    var body: some View {
        ZStack {
            if let rate = controller.activeBoostRate {
                HoldBoostIndicator(rate: rate)
                    .transition(.opacity)
            }
        }
        // 「視差効果を減らす」がオンならフェードせずに切り替える．
        .animation(reduceMotion ? nil : .easeInOut(duration: fadeDuration), value: controller.activeBoostRate)
    }
}

/// 倍率を示すカプセル．
struct HoldBoostIndicator: View {
    let rate: Double

    var body: some View {
        HStack(spacing: 6) {
            Text("\(HoldBoostSettings.rateText(rate))x")
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
            Image(systemName: "forward.fill")
                .font(.system(size: 13, weight: .semibold))
        }
        .foregroundStyle(PlayerChrome.icon)
        .padding(.horizontal, 16)
        .frame(height: 34)
        .playerPanel(cornerRadius: 17)
        // 読み上げは開始と終了のアナウンスで伝えるので，ここは読み上げ対象にしない．
        .accessibilityHidden(true)
    }
}
