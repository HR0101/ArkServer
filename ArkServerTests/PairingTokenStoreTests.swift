import Foundation
import XCTest
@testable import ArkServer

/// 画面の QR に入れる，使い捨ての合言葉．
final class PairingTokenStoreTests: XCTestCase {
  private func makeStore() -> PairingTokenStore {
    let counter = LockedBox(0)
    return PairingTokenStore(makeToken: {
      counter.value += 1
      return "token-\(counter.value)"
    })
  }

  func testTokenIsUsableOnlyOnce() {
    let store = makeStore()
    let start = Date(timeIntervalSince1970: 1_000)
    let token = store.current(now: start)

    XCTAssertTrue(store.consume(token, now: start))
    XCTAssertFalse(store.consume(token, now: start), "2 回目は通さない")
    XCTAssertNotEqual(store.current(now: start), token, "使われたら，画面の QR は新しい合言葉に替わる")
  }

  func testTokenStaysTheSameUntilRefreshThenOldOneStillWorksUntilExpiry() {
    let store = makeStore()
    let start = Date(timeIntervalSince1970: 1_000)
    let first = store.current(now: start)
    XCTAssertEqual(store.current(now: start.addingTimeInterval(60)), first, "4 分までは同じ QR")

    let refreshed = start.addingTimeInterval(PairingTokenStore.refreshAfter)
    let second = store.current(now: refreshed)
    XCTAssertNotEqual(second, first)
    XCTAssertTrue(store.consume(first, now: refreshed.addingTimeInterval(30)), "読み取り中に替わっても，5 分までは前の QR で入れる")
  }

  func testTokenExpires() {
    let store = makeStore()
    let start = Date(timeIntervalSince1970: 1_000)
    let token = store.current(now: start)
    XCTAssertFalse(store.consume(token, now: start.addingTimeInterval(PairingTokenStore.lifetime)))
  }

  func testRevokeAllInvalidatesEverything() {
    let store = makeStore()
    let start = Date(timeIntervalSince1970: 1_000)
    let token = store.current(now: start)
    store.revokeAll()
    XCTAssertFalse(store.consume(token, now: start))
    XCTAssertFalse(store.consume("", now: start))
  }

  func testRandomTokensAreLongAndURLSafe() {
    let a = PairingTokenStore.randomToken()
    let b = PairingTokenStore.randomToken()
    XCTAssertNotEqual(a, b)
    XCTAssertGreaterThanOrEqual(a.count, 43, "256 ビット")
    XCTAssertTrue(a.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
  }

  func testAppLinkCarriesServerNameAndTokenOnlyWhenPINIsRequired() throws {
    let url = "http://192.168.1.2:8080"
    let withPIN = try XCTUnwrap(PairingTokenStore.appLink(
      serverURL: url, serviceName: "書斎の Mac", authEnabled: true, pin: "123456"
    ) { "abc" })
    let parts = try XCTUnwrap(URLComponents(string: withPIN))
    XCTAssertEqual(parts.scheme, "arkplayer")
    XCTAssertEqual(parts.host, "pair")
    let items = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    XCTAssertEqual(items, ["url": url, "name": "書斎の Mac", "t": "abc"])
    XCTAssertFalse(withPIN.contains("123456"), "PIN そのものは QR に入れない")

    let noAuth = try XCTUnwrap(PairingTokenStore.appLink(
      serverURL: url, serviceName: nil, authEnabled: false, pin: "123456"
    ) { XCTFail("認証がオフなら合言葉を作らない"); return "" })
    XCTAssertEqual(URLComponents(string: noAuth)?.queryItems, [URLQueryItem(name: "url", value: url)])
  }
}
