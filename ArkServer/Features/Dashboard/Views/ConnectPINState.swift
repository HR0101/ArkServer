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
}
