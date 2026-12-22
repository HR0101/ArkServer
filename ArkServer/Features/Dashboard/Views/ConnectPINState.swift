import Foundation

// MARK: - 接続 PIN の表示状態
/// 「接続」の画面に出す，接続 PIN の見せ方。認証の設定と PIN の有無から決める。
nonisolated enum ConnectPINState: Equatable {
  /// PIN が必要で，これを入力する
  case required(String)
  /// PIN 認証が無効（同じ Wi-Fi 内の誰でも接続できる）
  case disabled
  /// PIN 認証は有効だが，PIN がまだ発行されていない（空）
  case notIssued

  init(authEnabled: Bool, pin: String) {
    guard authEnabled else {
      self = .disabled
      return
    }
    let trimmed = pin.trimmingCharacters(in: .whitespacesAndNewlines)
    self = trimmed.isEmpty ? .notIssued : .required(trimmed)
  }

  /// 接続の案内文で，「PIN を入力する」手順を含めるか。
  var needsPINEntry: Bool {
    if case .required = self { return true }
    return false
  }

  /// 「スマホのブラウザで開く」QR の行の説明。
  /// QR に入れるのは接続先の URL だけで，PIN は含めない（画面を見られても PIN が漏れないようにする）。
  /// そのため，PIN が必要なときは，開いた先で入力することを案内する。
  var browserQRDetail: String {
    needsPINEntry
      ? "スマホのカメラで読み取ると，ブラウザ版が開きます．開いたらPINを入力します（QRにPINは含みません）"
      : "スマホのカメラで読み取ると，ブラウザ版が開きます．アプリは要りません"
  }
}
