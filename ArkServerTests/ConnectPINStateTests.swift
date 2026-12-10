import Testing
@testable import ArkServer

/// ホームの「サーバーの状態」に出す接続 PIN の見せ方（#115）。
struct ConnectPINStateTests {
  @Test func authEnabledWithAPINShowsThePIN() {
    #expect(ConnectPINState(authEnabled: true, pin: "482913") == .required("482913"))
  }

  @Test func authDisabledShowsNoPINEvenIfOneExists() {
    // PIN 認証が無効なら，PIN は使われないので出さない（出すと，必要だと誤解させる）
    #expect(ConnectPINState(authEnabled: false, pin: "482913") == .disabled)
    #expect(ConnectPINState(authEnabled: false, pin: "") == .disabled)
  }

  @Test func authEnabledWithoutAPINIsNotIssuedYet() {
    #expect(ConnectPINState(authEnabled: true, pin: "") == .notIssued)
    #expect(ConnectPINState(authEnabled: true, pin: "  \n") == .notIssued)
  }

  @Test func surroundingWhitespaceIsTrimmed() {
    #expect(ConnectPINState(authEnabled: true, pin: " 123456\n") == .required("123456"))
  }

  @Test func onlyARequiredPINAsksTheUserToEnterOne() {
    #expect(ConnectPINState.required("123456").needsPINEntry)
    #expect(!ConnectPINState.disabled.needsPINEntry)
    #expect(!ConnectPINState.notIssued.needsPINEntry, "PIN が無いのに「入力します」と案内しない")
  }
}
