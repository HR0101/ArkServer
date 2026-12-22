import SwiftUI

/// 手元の端末で字幕をタップして始めた A-B ループ（#147）を知らせる札。押すとループをやめる。
struct ABLoopBadge: View {
    let range: ClosedRange<Double>
    let onClear: () -> Void

    var body: some View {
        Button(action: onClear) {
            HStack(spacing: 6) {
                Image(systemName: "repeat")
                Text("A-B ループ \(Self.clock(range.lowerBound))〜\(Self.clock(range.upperBound))")
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(PlayerChrome.iconMuted)
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(PlayerChrome.icon)
            .padding(.horizontal, 14)
            .frame(height: 32)
            .playerPanel(cornerRadius: 16)
        }
        .buttonStyle(.plain)
        .help("A-B ループをやめる")
        .accessibilityLabel("A-B ループ中。押すとやめます")
    }

    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let rest = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, rest)
            : String(format: "%d:%02d", minutes, rest)
    }
}

/// 同じ部屋の人が手元から送ったリアクション（#153）を，動画の右下に数秒だけ浮かべる。
/// タップやドラッグは奪わない（動画の操作はそのまま効く）。
struct LiveReactionOverlay: View {
    /// @Observable なので，body で読んだリアクションの一覧だけが追跡される。
    let companion: CompanionSession

    /// 下の操作帯（シークバーなど）に隠れない高さ。
    private static let bottomClearance: CGFloat = 112
    /// 一度に浮かべる数の上限。
    private static let maxVisible = 6

    var body: some View {
        // 受け取ってからの秒数で消すので，時計に合わせて描き直す。
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let notes = companion.reactions.recent(now: context.date.timeIntervalSince1970).suffix(Self.maxVisible)
            VStack(alignment: .trailing, spacing: 8) {
                ForEach(notes) { note in
                    HStack(spacing: 8) {
                        Text(note.emoji)
                            .font(.system(size: 26))
                        if !note.message.isEmpty || !note.author.isEmpty {
                            VStack(alignment: .leading, spacing: 2) {
                                if !note.author.isEmpty {
                                    Text(note.author)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(PlayerChrome.iconMuted)
                                }
                                if !note.message.isEmpty {
                                    Text(note.message)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(PlayerChrome.icon)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .playerPanel(cornerRadius: 14)
                    .frame(maxWidth: 360, alignment: .trailing)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("リアクション: \(note.emoji) \(note.author) \(note.message)")
                }
            }
            .animation(.easeOut(duration: 0.25), value: notes.map(\.id))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding(.trailing, 24)
            .padding(.bottom, Self.bottomClearance)
        }
        .allowsHitTesting(false)
    }
}
