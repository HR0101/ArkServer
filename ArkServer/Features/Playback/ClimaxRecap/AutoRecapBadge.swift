import SwiftUI

/// 「前回までのあらすじ」を流している間に左上へ出す札 (#145)。
/// 勝手に前の場面が流れ始めたように見えないよう，何をしているかと飛ばし方を示す。
struct AutoRecapBadge: View {
    let segmentNumber: Int
    let segmentCount: Int
    let onSkip: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "film.stack")
            Text("前回までのあらすじ")
            Text("\(min(segmentNumber, segmentCount)) / \(segmentCount)")
                .monospacedDigit()
                .foregroundStyle(PlayerChrome.iconMuted)
            Button(action: onSkip) {
                Label("スキップして続きから", systemImage: "forward.end")
            }
            .buttonStyle(.plain)
            .foregroundStyle(PlayerChrome.icon)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Color.white.opacity(0.14), in: Capsule())
            .keyboardShortcut(.return, modifiers: [])
            .help("あらすじを飛ばして続きから再生（Return）")
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(PlayerChrome.icon)
        .padding(.horizontal, 14)
        .frame(height: 34)
        .playerPanel(cornerRadius: 17)
        .transition(.opacity)
    }
}
