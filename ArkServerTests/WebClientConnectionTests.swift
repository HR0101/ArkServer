import Foundation
import JavaScriptCore
import Testing
@testable import ArkServer

/// Web クライアントの再接続まわり（#117）。`client.js` の `connection-core` 区間は DOM に触れない純粋関数なので，
/// JavaScriptCore に読み込んで，待ち時間・原因別の文言・バナーの文言を確かめる。
struct WebClientConnectionTests {
  private static func loadClientScript() throws -> String {
    try WebClientResources.loadText(named: "client", extension: "js")
  }

  /// `connection-core` の区間だけを評価した，DOM の無い JS 環境。
  private static func makeCore() throws -> JSContext {
    let js = try loadClientScript()
    let begin = try #require(js.range(of: "// ===== connection-core:begin"))
    let end = try #require(js.range(of: "// ===== connection-core:end ====="))
    let context = try #require(JSContext())
    var failure: String?
    context.exceptionHandler = { _, exception in failure = exception?.toString() }
    context.evaluateScript(String(js[begin.lowerBound..<end.upperBound]))
    #expect(failure == nil, "区間の評価でエラー: \(failure ?? "")")
    return context
  }

  private func int(_ context: JSContext, _ expression: String) -> Int {
    Int(context.evaluateScript(expression)?.toInt32() ?? -1)
  }

  private func string(_ context: JSContext, _ expression: String) -> String {
    context.evaluateScript(expression)?.toString() ?? ""
  }

  // MARK: 待ち時間

  @Test func backoffGrowsAndIsCapped() throws {
    let core = try Self.makeCore()
    let delays = (0...8).map { int(core, "backoffDelaySeconds(\($0))") }
    #expect(delays == [1, 2, 4, 8, 15, 30, 30, 30, 30])
  }

  @Test func backoffNeverDecreasesAndNeverExceedsThirtySeconds() throws {
    let core = try Self.makeCore()
    let delays = (0...50).map { int(core, "backoffDelaySeconds(\($0))") }
    #expect(delays == delays.sorted())
    #expect(delays.max() == 30)
    #expect(delays.min() == 1)
  }

  @Test func backoffTreatsBrokenInputAsTheFirstAttempt() throws {
    let core = try Self.makeCore()
    for input in ["-1", "NaN", "undefined", "null", "'abc'"] {
      #expect(int(core, "backoffDelaySeconds(\(input))") == 1, "入力 \(input)")
    }
    #expect(int(core, "backoffDelaySeconds(2.9)") == int(core, "backoffDelaySeconds(2)"), "小数は切り捨てて，その回数として扱う")
  }

  // MARK: 原因別の案内

  @Test func aNetworkFailureIsAnOutageThatCanBeWaitedOut() throws {
    let core = try Self.makeCore()
    #expect(string(core, "describeFailure('network', 0).cause") == "network")
    #expect(string(core, "String(describeFailure('network', 0).outage)") == "true")
    let message = string(core, "describeFailure('network', 0).message")
    #expect(message.contains("接続できません"))
    #expect(message.contains("スリープ"), "原因の見当を添える")
  }

  @Test func httpFailuresAreToldApartAndAreNotOutages() throws {
    let core = try Self.makeCore()
    let cases: [(status: Int, cause: String)] = [(403, "forbidden"), (503, "unavailable"), (500, "server"), (502, "server"), (404, "http"), (400, "http")]
    for item in cases {
      #expect(string(core, "describeFailure('http', \(item.status)).cause") == item.cause, "HTTP \(item.status)")
      #expect(string(core, "String(describeFailure('http', \(item.status)).outage)") == "false", "HTTP \(item.status) は待っても直らない")
    }
  }

  @Test func forbiddenAndUnavailableTellWhatToDoNext() throws {
    let core = try Self.makeCore()
    #expect(string(core, "describeFailure('http', 403).message").contains("許可する設定"))
    #expect(string(core, "describeFailure('http', 503).message").contains("ArkServer の画面"))
  }

  @Test func serverErrorsShowTheStatusCode() throws {
    let core = try Self.makeCore()
    #expect(string(core, "describeFailure('http', 500).message").contains("HTTP 500"))
    #expect(string(core, "describeFailure('http', 404).message").contains("HTTP 404"))
  }

  // MARK: バナー

  @Test func bannerShowsTheCountdownRoundedUp() throws {
    let core = try Self.makeCore()
    #expect(string(core, "bannerMessage(5, false)").contains("5 秒後"))
    #expect(string(core, "bannerMessage(0.2, false)").contains("1 秒後"), "0 秒未満の端数は切り上げ")
    #expect(string(core, "bannerMessage(-3, false)").contains("0 秒後"), "負にはならない")
  }

  @Test func bannerShowsReconnectingWhileProbing() throws {
    let core = try Self.makeCore()
    let message = string(core, "bannerMessage(5, true)")
    #expect(message.contains("再接続しています"))
    #expect(!message.contains("秒後"))
  }

  // MARK: 組み込み

  @Test func theBannerAndItsControlsExistInThePage() throws {
    let page = try WebClientResources.loadPage()
    for id in ["conn-banner", "conn-text", "conn-retry"] {
      #expect(page.contains("id=\"\(id)\""), "\(id) が無い")
    }
    #expect(page.contains("id=\"conn-banner\" role=\"status\" aria-live=\"polite\" hidden"), "読み上げの属性と，初期は非表示")
  }

  /// CSP で埋め込みのイベント属性は動かないので，再接続の操作は addEventListener で結ぶ。
  @Test func reconnectionAddsNoInlineEventHandlers() throws {
    let js = try Self.loadClientScript()
    let begin = try #require(js.range(of: "function bindConnection()"))
    let tail = String(js[begin.lowerBound...])
    // 型検査のため，ボタンは elButton で取り出している(#56 の段階 3)。動作は el と同じ。
    #expect(tail.contains("elButton('conn-retry').addEventListener('click'"))
    let page = try WebClientResources.loadPage()
    let banner = try #require(page.range(of: "<div id=\"conn-banner\""))
    let line = String(page[banner.lowerBound...].prefix(while: { $0 != "\n" }))
    #expect(!line.contains("onclick"))
  }

  @Test func everyListFailureStateOffersACauseOrARetry() throws {
    let js = try Self.loadClientScript()
    // 以前の，原因の分からない固定文言が残っていない
    #expect(!js.contains("'<div>読み込みに失敗しました</div>'"))
    #expect(!js.contains("'<div>サーバーに接続できません</div>'"))
    #expect(js.components(separatedBy: "showLoadFailure(").count - 1 >= 7, "定義 1 つと呼び出し 6 つ")
  }
}
