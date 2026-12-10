import Foundation

/// 再生画面に出す「いま効いている状態」の札 1 枚分。
///
/// 操作の帯は数秒で隠れるので，速度やリピートがオンのままでも画面からは分からない。
/// 通常の状態(1 倍速・リピートなし・順番どおり)では何も出さず，普段と違うときだけ出す。
nonisolated struct PlaybackStatusBadge: Identifiable, Equatable {
  /// 状態の種類。表示の並び順も，この宣言の順に揃える。
  enum Kind: Int, Equatable {
    case synchronized
    case rate
    case repeatMode
    case shuffle
    case muted
  }

  let kind: Kind
  /// SF Symbols の名前。
  let symbolName: String
  /// 画面に出す短い文字。
  let text: String
  /// 読み上げる文。
  let accessibilityText: String

  var id: Kind { kind }
}

/// 状態から，出す札の一覧を組み立てる。画面に依存しないので，単体でテストできる。
nonisolated enum PlaybackStatusBadges {

  /// 通常の速度。この値と同じなら速度の札は出さない。
  static let normalRate: Double = 1.0

  /// 速度の比較で許す誤差(浮動小数の丸め)。
  private static let rateTolerance: Double = 0.001

  /// 通常再生の札。
  static func forSingle(
    rate: Double,
    repeatMode: PlaybackRepeatMode,
    isShuffleEnabled: Bool,
    isMuted: Bool
  ) -> [PlaybackStatusBadge] {
    var badges: [PlaybackStatusBadge] = []
    if let badge = rateBadge(rate) { badges.append(badge) }
    switch repeatMode {
    case .off:
      break
    case .one:
      badges.append(PlaybackStatusBadge(
        kind: .repeatMode, symbolName: "repeat.1", text: "1本リピート",
        accessibilityText: "1本をリピート中"
      ))
    case .all:
      badges.append(PlaybackStatusBadge(
        kind: .repeatMode, symbolName: "repeat", text: "全体リピート",
        accessibilityText: "リストをリピート中"
      ))
    }
    if isShuffleEnabled {
      badges.append(PlaybackStatusBadge(
        kind: .shuffle, symbolName: "shuffle", text: "シャッフル",
        accessibilityText: "シャッフル再生中"
      ))
    }
    if isMuted { badges.append(mutedBadge) }
    return badges
  }

  /// 複数の動画を同時に再生している画面の札。「同期再生」は常に出す(1 本だけのときは出さない)。
  static func forSynchronized(
    videoCount: Int,
    rate: Double,
    isMuted: Bool
  ) -> [PlaybackStatusBadge] {
    var badges: [PlaybackStatusBadge] = []
    if videoCount > 1 {
      badges.append(PlaybackStatusBadge(
        kind: .synchronized, symbolName: "rectangle.split.2x2", text: "同期再生 \(videoCount)本",
        accessibilityText: "\(videoCount)本を同期して再生中"
      ))
    }
    if let badge = rateBadge(rate) { badges.append(badge) }
    if isMuted { badges.append(mutedBadge) }
    return badges
  }

  // MARK: - 部品

  private static func rateBadge(_ rate: Double) -> PlaybackStatusBadge? {
    guard abs(rate - normalRate) > rateTolerance else { return nil }
    let label = rateLabel(rate)
    return PlaybackStatusBadge(
      kind: .rate, symbolName: "gauge.with.dots.needle.67percent", text: label,
      accessibilityText: "再生速度 \(label)"
    )
  }

  /// 「1.5×」「0.75×」のような表示。末尾の 0 は落とす。
  /// `PlaybackSettings.label(forRate:)` と同じ書式(あちらは MainActor 専用なので，ここでは持ち直す)。
  static func rateLabel(_ value: Double) -> String {
    var text = String(format: "%.2f", value)
    while text.hasSuffix("0") { text.removeLast() }
    if text.hasSuffix(".") { text.removeLast() }
    return text + "×"
  }

  private static var mutedBadge: PlaybackStatusBadge {
    PlaybackStatusBadge(
      kind: .muted, symbolName: "speaker.slash.fill", text: "消音中",
      accessibilityText: "消音中"
    )
  }
}
