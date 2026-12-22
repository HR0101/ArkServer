import Foundation

// MARK: - 「接続」の画面の QR の読み取り先
/// 「接続」の画面の QR を，どちらで読み取る用にするか。QR の下の切り替えで選ぶ。
nonisolated enum ConnectQRTarget: String, CaseIterable, Hashable {
  /// iPhoneアプリを開いて接続する（`arkplayer://pair?…`。PIN 認証がオンなら使い捨ての合言葉つき）
  case iPhoneApp
  /// スマホのブラウザでブラウザ版（内蔵の Web UI）を開く（接続先の URL だけ。PIN は入れない）
  case browser

  /// 切り替えのボタンに出す名前。
  var optionTitle: String {
    switch self {
    case .iPhoneApp: return "iPhoneアプリ"
    case .browser: return "ブラウザ"
    }
  }

  /// 行の題名。
  var rowTitle: String {
    switch self {
    case .iPhoneApp: return "iPhoneアプリで読み取る"
    case .browser: return "スマホのブラウザで開く"
    }
  }

  /// 行の説明。PIN を打つ手順の有無は，接続 PIN の状態で変わる。
  func detail(pinState: ConnectPINState) -> String {
    switch self {
    case .iPhoneApp:
      return pinState.needsPINEntry
        ? "カメラで読み取ると，PINなしで接続できます．1回だけ使え，数分で替わります"
        : "カメラで読み取ると，アプリが開いて接続します"
    case .browser:
      return pinState.browserQRDetail
    }
  }

  /// QR コードの読み上げ。
  var qrAccessibilityLabel: String {
    switch self {
    case .iPhoneApp: return "iPhoneアプリで接続するためのQRコード"
    case .browser: return "スマホのブラウザでブラウザ版を開くためのQRコード"
    }
  }
}
