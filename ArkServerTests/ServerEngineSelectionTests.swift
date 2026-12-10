import Testing
@testable import ArkServer

/// 使う HTTP サーバーの決め方（#119 段階 4: 既定は Hummingbird，設定で Swifter へ戻せる）。
struct ServerEngineSelectionTests {
  @Test @MainActor
  func defaultsToHummingbirdWhenNothingIsSet() {
    #expect(ServerViewModel.engine(forSetting: nil) == .hummingbird)
    #expect(ServerViewModel.engine(forSetting: "") == .hummingbird)
  }

  @Test @MainActor
  func swifterIsUsedOnlyWhenExplicitlyRequested() {
    #expect(ServerViewModel.engine(forSetting: "swifter") == .swifter)
    // 大文字小文字や前後の空白は，書き方の揺れとして受け入れる。
    #expect(ServerViewModel.engine(forSetting: "Swifter") == .swifter)
    #expect(ServerViewModel.engine(forSetting: "  SWIFTER ") == .swifter)
  }

  @Test @MainActor
  func anythingElseMeansHummingbirdSoATypoNeverRollsBackSilently() {
    #expect(ServerViewModel.engine(forSetting: "hummingbird") == .hummingbird)
    #expect(ServerViewModel.engine(forSetting: "swiftr") == .hummingbird)
    #expect(ServerViewModel.engine(forSetting: "1") == .hummingbird)
  }
}
