import Testing
@testable import ArkServer

/// 「接続」の画面の QR の読み取り先（iPhoneアプリ / ブラウザ）の切り替え。
struct ConnectQRTargetTests {
  @Test func offersIPhoneAppFirstThenBrowser() {
    #expect(ConnectQRTarget.allCases == [.iPhoneApp, .browser])
    #expect(ConnectQRTarget.allCases.map(\.optionTitle) == ["iPhoneアプリ", "ブラウザ"])
  }

  @Test func rowTitleAndAccessibilityLabelTellTheTwoApart() {
    #expect(ConnectQRTarget.iPhoneApp.rowTitle != ConnectQRTarget.browser.rowTitle)
    #expect(ConnectQRTarget.iPhoneApp.qrAccessibilityLabel.contains("iPhoneアプリ"))
    #expect(ConnectQRTarget.browser.qrAccessibilityLabel.contains("ブラウザ"))
  }

  @Test func browserDetailUsesTheBrowserQRDetail() {
    let states: [ConnectPINState] = [.required("482913"), .disabled, .notIssued]
    for state in states {
      #expect(ConnectQRTarget.browser.detail(pinState: state) == state.browserQRDetail)
    }
  }

  @Test func iPhoneAppDetailMentionsSkippingThePINOnlyWhenRequired() {
    #expect(ConnectQRTarget.iPhoneApp.detail(pinState: .required("482913")).contains("PINなし"))
    #expect(!ConnectQRTarget.iPhoneApp.detail(pinState: .disabled).contains("PIN"))
    #expect(!ConnectQRTarget.iPhoneApp.detail(pinState: .required("482913")).contains("482913"))
  }

  /// `@AppStorage` に文字列で覚えるので，名前を変えると選んだ方が既定に戻る。
  @Test func storedRawValuesStayStable() {
    #expect(ConnectQRTarget(rawValue: "iPhoneApp") == .iPhoneApp)
    #expect(ConnectQRTarget(rawValue: "browser") == .browser)
  }
}
