import SwiftUI

/// 再生画面の左上に，いま効いている状態(速度・リピート・シャッフル・消音・同期再生)を控えめに出す。
///
/// 札は押せない(クリックを映像へ通す)。出し入れは短いフェードだけで，視差効果を減らす設定なら切り替えのみ。
struct PlaybackStatusBadgesView: View {
  let badges: [PlaybackStatusBadge]
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// 札どうしの間隔。
  private let spacing: CGFloat = 6
  /// 出し入れのフェード時間(秒)。
  private let fadeDuration: Double = 0.15

  var body: some View {
    VStack(alignment: .leading, spacing: spacing) {
      ForEach(badges) { badge in
        PlaybackStatusBadgeCapsule(badge: badge)
          .transition(.opacity)
      }
    }
    .animation(reduceMotion ? nil : .easeInOut(duration: fadeDuration), value: badges)
    .allowsHitTesting(false)
  }
}

/// 札 1 枚。
struct PlaybackStatusBadgeCapsule: View {
  let badge: PlaybackStatusBadge

  var body: some View {
    Label(badge.text, systemImage: badge.symbolName)
      .labelStyle(.titleAndIcon)
      .font(.system(size: 12, weight: .medium).monospacedDigit())
      .foregroundStyle(PlayerChrome.icon)
      .padding(.horizontal, 10)
      .frame(height: 26)
      .playerPanel(cornerRadius: 13)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(badge.accessibilityText)
  }
}

/// 通常再生用。設定の変化に追従するため，設定オブジェクトを直接監視する小さなビューに分ける
/// (再生画面全体を，速度の変更のたびに描き直さないため)。
struct SinglePlaybackStatusBadges: View {
  /// @Observable（#109）．body で読んだ設定だけが追跡される．
  let settings: PlaybackSettings
  let isMuted: Bool

  var body: some View {
    PlaybackStatusBadgesView(
      badges: PlaybackStatusBadges.forSingle(
        rate: settings.rate,
        repeatMode: settings.repeatMode,
        isShuffleEnabled: settings.isShuffleEnabled,
        isMuted: isMuted
      )
    )
  }
}
